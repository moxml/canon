# frozen_string_literal: true

require "socket"

# Shared helpers for the explain specs (moxml/canon#485): a real local
# HTTP stub server on an ephemeral loopback port (stdlib TCPServer — no
# external network, no test doubles) and a recording provider object
# implementing the documented #complete(prompt) contract.
module ExplainHttpStub
  # One captured request received by the stub server.
  Request = Struct.new(:http_method, :path, :headers, :body, keyword_init: true)

  # Lines that terminate an HTTP request header block.
  HEADER_TERMINATORS = ["\r\n", "\n"].freeze

  # A single-response HTTP server bound to 127.0.0.1 on an ephemeral port.
  class Server
    attr_reader :requests

    # @param body [String] response body
    # @param status [String] HTTP status line (e.g. "200 OK")
    # @param content_type [String] response Content-Type
    def initialize(body: '{"text":"stub narrative"}', status: "200 OK",
                   content_type: "application/json")
      @body = body
      @status = status
      @content_type = content_type
      @requests = []
      @server = TCPServer.new("127.0.0.1", 0)
      @port = @server.addr[1]
      @thread = Thread.new { serve }
    end

    # @param path [String] request path
    # @return [String] the endpoint URL
    def url(path = "/explain")
      "http://127.0.0.1:#{@port}#{path}"
    end

    # Stop accepting and wait for the serve thread.
    def close
      @server.close unless @server.closed?
      @thread.join(5)
    end

    private

    def serve
      loop do
        socket = @server.accept
        handle(socket)
      rescue IOError, Errno::EBADF, Errno::EINVAL
        break
      end
    end

    def handle(socket)
      @requests << read_request(socket)
      write_response(socket, @status, @content_type, @body)
    ensure
      socket.close unless socket.closed?
    end

    def read_request(socket)
      request_line = socket.gets
      method_name, path, = request_line.to_s.strip.split
      headers = read_headers(socket)
      length = headers.fetch("content-length", "0").to_i
      body = length.positive? ? socket.read(length).to_s : ""
      Request.new(http_method: method_name, path: path, headers: headers,
                  body: body)
    end

    def read_headers(socket)
      headers = {}
      while (line = socket.gets)
        break if HEADER_TERMINATORS.include?(line)

        name, value = line.split(":", 2)
        headers[name.to_s.strip.downcase] = value.to_s.strip
      end
      headers
    end

    def write_response(socket, status, content_type, body)
      payload = body.to_s
      socket.write("HTTP/1.1 #{status}\r\n" \
                   "Content-Type: #{content_type}\r\n" \
                   "Content-Length: #{payload.bytesize}\r\n" \
                   "Connection: close\r\n\r\n" \
                   "#{payload}")
    end
  end

  # A provider implementing the documented #complete(prompt) contract.
  class RecordingProvider
    attr_reader :prompts

    def initialize(response = "provider narrative")
      @response = response
      @prompts = []
    end

    def complete(prompt)
      @prompts << prompt
      @response
    end
  end

  # A provider whose #complete always raises (to exercise error handling).
  class FailingProvider
    def initialize(error)
      @error = error
    end

    def complete(_prompt)
      raise @error
    end
  end

  # Environment variable scoping helper: restores the previous values after
  # the block (a nil override unsets the variable).
  module EnvHelper
    module_function

    def with_env(overrides)
      saved = overrides.each_with_object({}) do |(key, _value), memo|
        memo[key] = ENV.fetch(key, nil)
      end
      overrides.each do |key, value|
        if value.nil?
          ENV.delete(key)
        else
          ENV[key] = value
        end
      end
      yield
    ensure
      saved.each do |key, value|
        if value.nil?
          ENV.delete(key)
        else
          ENV[key] = value
        end
      end
    end
  end
end
