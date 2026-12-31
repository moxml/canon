# frozen_string_literal: true

require "socket"

module Canon
  class Server
    # Minimal HTTP/1.1 wire layer for the `canon serve` service
    # (moxml/canon#483). Stdlib only: a TCPSocket, IO.select and
    # read_nonblock/write_nonblock — no webrick, rack or any other gem.
    #
    # One request per connection (`Connection: close`): the service is
    # a request/response JSON API, so closing per response keeps
    # framing and shutdown deterministic.
    module Http
      MAX_HEADER_BYTES = 16_384
      MAX_HEADERS = 100
      READ_CHUNK = 16_384
      LINGER_TIMEOUT = 0.5

      STATUS_TEXT = {
        200 => "OK",
        400 => "Bad Request",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        411 => "Length Required",
        413 => "Payload Too Large",
        415 => "Unsupported Media Type",
        422 => "Unprocessable Entity",
        431 => "Request Header Fields Too Large",
        500 => "Internal Server Error",
        501 => "Not Implemented",
      }.freeze

      # Protocol-level error codes answered by the wire layer.
      ERROR_CODES = %w[
        bad_request invalid_encoding request_timeout length_required
        payload_too_large header_too_large not_implemented
      ].freeze

      # Raised for protocol failures; carries the HTTP status to answer
      # with and the JSON error code the response body names.
      class Error < StandardError
        attr_reader :status, :code, :headers

        def initialize(status, code, message, headers: {})
          @status = status
          @code = code
          @headers = headers
          super(message)
        end
      end

      # A parsed HTTP request: method, origin-form path (query stripped),
      # lowercased header names and the UTF-8 body.
      class Request
        attr_reader :method, :path, :headers, :body

        def initialize(method:, path:, headers:, body:)
          @method = method
          @path = path
          @headers = headers
          @body = body
        end
      end

      # A response ready to serialize. All responses are JSON.
      Response = Struct.new(:status, :headers, :body, keyword_init: true) do
        # Build a JSON response for +object+.
        def self.json(status, object, headers = {})
          body = Canon::JsonParsing.generate(object)
          merged = {
            "Content-Type" => "application/json; charset=utf-8",
            "X-Content-Type-Options" => "nosniff",
          }.merge(headers)
          new(status: status, headers: merged, body: body)
        end
      end

      class << self
        # Parse one HTTP/1.x request from +io+. Raises {Http::Error} for
        # malformed frames, oversized headers or bodies, unsupported
        # framing, invalid UTF-8 and read timeouts.
        def read_request(io, max_size:, timeout:)
          reader = Reader.new(io, timeout: timeout)
          line = reader.read_line(limit: MAX_HEADER_BYTES)
          raise Error.new(400, "bad_request", "Empty request") if line.nil? || line.empty?

          method, target, _version = parse_request_line(line)
          headers = read_headers(reader)
          body = read_body(reader, method, headers, max_size)
          Request.new(
            method: method,
            path: request_path(target),
            headers: headers,
            body: body,
          )
        end

        # Serialize +response+ onto +io+ (HTTP/1.1, Connection: close).
        def write_response(io, response, timeout:)
          body = response.body.to_s
          headers = response.headers.dup
          headers["Content-Type"] ||= "application/json; charset=utf-8"
          headers["Content-Length"] = body.bytesize.to_s
          headers["Connection"] = "close"
          head = "HTTP/1.1 #{response.status} #{status_text(response.status)}\r\n"
          headers.each { |name, value| head << "#{name}: #{value}\r\n" }
          head << "\r\n"
          write_all(io, head, timeout)
          write_all(io, body, timeout) unless body.empty?
          nil
        end

        # Wrap an {Http::Error} into a JSON error response.
        def error_response(error)
          Response.json(
            error.status,
            { "error" => { "code" => error.code, "message" => error.message } },
            error.headers,
          )
        end

        # Discard pending request bytes briefly after the response so a
        # client still writing an oversized body can read the answer
        # (and the kernel does not answer with RST on close).
        def linger(io, timeout: LINGER_TIMEOUT)
          deadline = monotonic + timeout
          loop do
            remaining = deadline - monotonic
            break if remaining <= 0

            break unless io.wait_readable(remaining)

            chunk = io.read_nonblock(READ_CHUNK, exception: false)
            next if chunk == :wait_readable
            break if chunk.nil?
          end
          nil
        rescue IOError, SystemCallError
          nil
        end

        def monotonic
          Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end

        private

        def status_text(status)
          STATUS_TEXT.fetch(status, "Unknown")
        end

        def parse_request_line(line)
          match = /\A([A-Z]+) ([^ ]+) (HTTP\/1\.[01])\z/.match(line)
          raise Error.new(400, "bad_request", "Malformed request line") unless match

          [match[1], match[2], match[3]]
        end

        def request_path(target)
          unless target.start_with?("/")
            raise Error.new(400, "bad_request",
                            "Request target must be an origin-form path")
          end
          path = target.split("?", 2).first.to_s
          if path.empty? || path.match?(/[\x00-\x1f\x7f]/)
            raise Error.new(400, "bad_request",
                            "Request target must be an origin-form path")
          end

          path
        end

        def read_headers(reader)
          headers = {}
          total = 0
          count = 0
          loop do
            line = reader.read_line(limit: MAX_HEADER_BYTES)
            raise Error.new(400, "bad_request", "Unexpected end of headers") if line.nil?

            total += line.bytesize + 2
            if total > MAX_HEADER_BYTES
              raise Error.new(431, "header_too_large",
                              "Request headers exceed #{MAX_HEADER_BYTES} bytes")
            end
            break if line.empty?

            count += 1
            if count > MAX_HEADERS
              raise Error.new(431, "header_too_large",
                              "Too many request headers (limit #{MAX_HEADERS})")
            end

            store_header(headers, line)
          end
          headers
        end

        def store_header(headers, line)
          if line.start_with?(" ", "\t")
            raise Error.new(400, "bad_request",
                            "Obsolete header line folding is not supported")
          end

          name, value = line.split(":", 2)
          unless valid_header_name?(name) && value
            raise Error.new(400, "bad_request", "Malformed header line")
          end

          value = value.strip
          if value.match?(/[\x00-\x08\x0a-\x1f\x7f]/)
            raise Error.new(400, "bad_request",
                            "Header value contains control characters")
          end

          key = name.downcase
          if key == "content-length" && headers.key?(key) && headers[key] != value
            raise Error.new(400, "bad_request", "Conflicting Content-Length headers")
          end

          headers[key] = merge_header(headers[key], value, key)
        end

        def valid_header_name?(name)
          !name.nil? && /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/.match?(name)
        end

        def merge_header(existing, value, key)
          return value if existing.nil? || key == "content-length"

          "#{existing}, #{value}"
        end

        def read_body(reader, method, headers, max_size)
          if headers.key?("transfer-encoding")
            raise Error.new(501, "not_implemented",
                            "Transfer-Encoding is not supported; send Content-Length")
          end

          length_header = headers["content-length"]
          if length_header.nil?
            if %w[POST PUT PATCH].include?(method)
              raise Error.new(411, "length_required",
                              "Content-Length header is required")
            end

            return +""
          end
          unless /\A\d+\z/.match?(length_header)
            raise Error.new(400, "bad_request", "Invalid Content-Length header")
          end

          length = length_header.to_i
          if length > max_size
            raise Error.new(413, "payload_too_large",
                            "Request body exceeds the maximum size of #{max_size} bytes")
          end
          return +"" if length.zero?

          body = reader.read_exact(length)
          body.force_encoding(Encoding::UTF_8)
          unless body.valid_encoding?
            raise Error.new(400, "invalid_encoding",
                            "Request body is not valid UTF-8")
          end

          body
        end

        def write_all(io, data, timeout)
          offset = 0
          while offset < data.bytesize
            unless io.wait_writable(timeout)
              raise Error.new(408, "request_timeout", "Response write timed out")
            end

            written = io.write_nonblock(data.byteslice(offset, data.bytesize - offset),
                                        exception: false)
            next if written == :wait_writable

            offset += written
          end
          nil
        end
      end

      # Buffered socket reader with a whole-request read deadline.
      class Reader
        def initialize(io, timeout:)
          @io = io
          @deadline = Http.monotonic + timeout
          @buffer = +"".b
          @eof = false
        end

        # Read one line (without its CRLF/LF terminator). Returns nil on
        # a clean EOF. Raises 431 when the line exceeds +limit+ bytes.
        def read_line(limit:)
          loop do
            index = @buffer.index("\n")
            if index
              line = @buffer.slice!(0, index + 1)
              return decode_line(line, limit)
            end
            if @buffer.bytesize > limit
              raise Http::Error.new(431, "header_too_large",
                                    "Request line or header exceeds #{limit} bytes")
            end

            return nil unless fill?
          end
        end

        # Read exactly +length+ bytes.
        def read_exact(length)
          until @buffer.bytesize >= length
            unless fill?
              raise Http::Error.new(400, "bad_request", "Incomplete request body")
            end
          end

          @buffer.slice!(0, length)
        end

        private

        def decode_line(raw, limit)
          line = raw.dup.force_encoding(Encoding::UTF_8)
          unless line.valid_encoding?
            raise Http::Error.new(400, "bad_request",
                                  "Request line or header is not valid UTF-8")
          end

          line = line.chomp.chomp("\r")
          if line.bytesize > limit
            raise Http::Error.new(431, "header_too_large",
                                  "Request line or header exceeds #{limit} bytes")
          end

          line
        end

        def fill?
          return false if @eof

          loop do
            remaining = @deadline - Http.monotonic
            if remaining <= 0
              raise Http::Error.new(408, "request_timeout", "Request timed out")
            end

            unless @io.wait_readable(remaining)
              raise Http::Error.new(408, "request_timeout", "Request timed out")
            end

            chunk = read_chunk
            if chunk == :wait_readable
              next
            elsif chunk.nil?
              @eof = true
              return false
            else
              @buffer << chunk
              return true
            end
          end
        end

        def read_chunk
          @io.read_nonblock(Http::READ_CHUNK, exception: false)
        rescue IOError, SystemCallError
          nil
        end
      end
    end
  end
end
