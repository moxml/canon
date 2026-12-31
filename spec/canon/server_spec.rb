# frozen_string_literal: true

require "spec_helper"
require "canon/server"
require "net/http"
require "socket"

RSpec.describe Canon::Server do
  let(:started) { [] }

  after do
    started.each do |server, thread|
      server.stop
      thread.join(5)
    end
  end

  def start_server(**options)
    settings = {
      host: "127.0.0.1",
      port: 0,
      timeout: 5,
      shutdown_timeout: 2.0,
    }.merge(options)
    server = described_class.new(**settings)
    server.bind
    thread = Thread.new { server.start }
    started << [server, thread]
    [server, thread]
  end

  def http_post(port, path, payload, content_type: "application/json")
    Net::HTTP.start("127.0.0.1", port, nil, open_timeout: 5,
                                            read_timeout: 10) do |http|
      request = Net::HTTP::Post.new(path)
      request["Content-Type"] = content_type if content_type
      request.body = if payload.is_a?(String)
                       payload
                     else
                       Canon::JsonParsing.generate(payload)
                     end
      http.request(request)
    end
  end

  def http_get(port, path)
    Net::HTTP.start("127.0.0.1", port, nil, open_timeout: 5,
                                            read_timeout: 10) do |http|
      http.get(path)
    end
  end

  # Write raw bytes on a fresh connection and read the raw response.
  # `close_write: false` keeps the send side open (for timeout tests).
  def raw_request(port, data, read_timeout: 5, close_write: true)
    socket = TCPSocket.new("127.0.0.1", port)
    socket.write(data)
    socket.close_write if close_write
    read_all(socket, read_timeout)
  ensure
    socket&.close
  end

  def read_all(socket, read_timeout)
    response = +"".b
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + read_timeout
    loop do
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      break if remaining <= 0

      break unless socket.wait_readable(remaining)

      chunk = socket.read_nonblock(65_536, exception: false)
      break if chunk.nil?
      next if chunk == :wait_readable

      response << chunk
    end
    response
  end

  def parse_raw(response)
    head, body = response.split("\r\n\r\n", 2)
    lines = head.to_s.split("\r\n")
    status = lines.shift.to_s.match(/\AHTTP\/1\.1 (\d+)/)[1].to_i
    headers = {}
    lines.each do |line|
      name, value = line.split(": ", 2)
      headers[name.to_s.downcase] = value
    end
    [status, headers, body.to_s.force_encoding(Encoding::UTF_8)]
  end

  describe "real HTTP requests" do
    it "serves GET /health on the bound ephemeral port" do
      server, = start_server
      expect(server.port).to be > 0

      response = http_get(server.port, "/health")
      expect(response.code).to eq("200")
      expect(response["Content-Type"])
        .to eq("application/json; charset=utf-8")
      body = Canon::JsonParsing.parse(response.body)
      expect(body).to eq(
        "status" => "ok", "service" => "canon", "version" => Canon::VERSION,
      )
    end

    it "serves POST /v1/canonicalize with a JSON response" do
      server, = start_server
      input = '<root z="1" a="2"/>'
      response = http_post(server.port, "/v1/canonicalize",
                           { "content" => input, "format" => "xml" })
      expect(response.code).to eq("200")
      body = Canon::JsonParsing.parse(response.body)
      expect(body["content"]).to eq(Canon.format(input, :xml))
    end

    it "returns JSON errors with the right status and closes the connection" do
      server, = start_server
      response = http_post(server.port, "/v1/diff",
                           { "left" => "<a/>", "right" => "<a/>" })
      expect(response.code).to eq("400")
      expect(response["Connection"]).to eq("close")
      body = Canon::JsonParsing.parse(response.body)
      expect(body["error"]["code"]).to eq("invalid_request")
      expect(body["error"]["message"]).to include("format")
    end

    it "handles concurrent requests on separate threads" do
      server, = start_server
      docs = (1..6).map { |i| "<root><v>#{i}</v></root>" }
      results = Array.new(docs.length)
      threads = docs.each_with_index.map do |doc, index|
        Thread.new do
          response = http_post(server.port, "/v1/digest",
                               { "content" => doc, "format" => "xml" })
          results[index] = [response.code,
                            Canon::JsonParsing.parse(response.body)]
        end
      end
      threads.each(&:join)

      docs.each_with_index do |doc, index|
        code, body = results[index]
        expect(code).to eq("200")
        expect(body["digest"]).to eq(Canon.digest(doc, :xml))
      end
    end
  end

  describe "HTTP/1.1 framing" do
    before { skip "POSIX socket harness" if Gem.win_platform? }

    it "accepts HTTP/1.0 and strips the query string" do
      server, = start_server
      raw = raw_request(server.port, "GET /health HTTP/1.0\r\n\r\n")
      status, headers, body = parse_raw(raw)
      expect(status).to eq(200)
      expect(headers["content-type"]).to eq("application/json; charset=utf-8")
      expect(Canon::JsonParsing.parse(body)["status"]).to eq("ok")

      raw = raw_request(server.port,
                        "GET /health?verbose=1 HTTP/1.1\r\nHost: localhost\r\n\r\n")
      status, = parse_raw(raw)
      expect(status).to eq(200)
    end

    it "rejects a malformed request line with 400 bad_request" do
      server, = start_server
      raw = raw_request(server.port, "GARBAGE\r\n\r\n")
      status, _headers, body = parse_raw(raw)
      expect(status).to eq(400)
      expect(Canon::JsonParsing.parse(body)["error"]["code"])
        .to eq("bad_request")
    end

    it "requires Content-Length on POST with 411 length_required" do
      server, = start_server
      raw = raw_request(server.port,
                        "POST /v1/digest HTTP/1.1\r\nHost: localhost\r\n\r\n")
      status, _headers, body = parse_raw(raw)
      expect(status).to eq(411)
      expect(Canon::JsonParsing.parse(body)["error"]["code"])
        .to eq("length_required")
    end

    it "rejects Transfer-Encoding with 501 not_implemented" do
      server, = start_server
      raw = raw_request(server.port,
                        "POST /v1/digest HTTP/1.1\r\nHost: localhost\r\n" \
                        "Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n")
      status, _headers, body = parse_raw(raw)
      expect(status).to eq(501)
      expect(Canon::JsonParsing.parse(body)["error"]["code"])
        .to eq("not_implemented")
    end

    it "rejects an invalid or conflicting Content-Length" do
      server, = start_server
      raw = raw_request(server.port,
                        "POST /v1/digest HTTP/1.1\r\nHost: localhost\r\n" \
                        "Content-Length: abc\r\n\r\n")
      status, _headers, body = parse_raw(raw)
      expect(status).to eq(400)
      expect(Canon::JsonParsing.parse(body)["error"]["code"])
        .to eq("bad_request")

      raw = raw_request(server.port,
                        "POST /v1/digest HTTP/1.1\r\nHost: localhost\r\n" \
                        "Content-Length: 2\r\nContent-Length: 3\r\n\r\n{}")
      status, = parse_raw(raw)
      expect(status).to eq(400)
    end

    it "rejects oversized headers with 431 header_too_large" do
      server, = start_server
      padding = "a" * 20_000
      raw = raw_request(server.port,
                        "GET /health HTTP/1.1\r\nHost: localhost\r\n" \
                        "X-Pad: #{padding}\r\n\r\n")
      status, _headers, body = parse_raw(raw)
      expect(status).to eq(431)
      expect(Canon::JsonParsing.parse(body)["error"]["code"])
        .to eq("header_too_large")
    end

    it "rejects a body that is not valid UTF-8 with 400 invalid_encoding" do
      server, = start_server
      body = "\xFF\xFE".b
      raw = raw_request(server.port,
                        "POST /v1/digest HTTP/1.1\r\nHost: localhost\r\n" \
                        "Content-Type: application/json\r\n" \
                        "Content-Length: #{body.bytesize}\r\n\r\n#{body}",
                        close_write: true)
      status, _headers, response_body = parse_raw(raw)
      expect(status).to eq(400)
      expect(Canon::JsonParsing.parse(response_body)["error"]["code"])
        .to eq("invalid_encoding")
    end

    it "rejects an incomplete body with 400 bad_request" do
      server, = start_server
      raw = raw_request(server.port,
                        "POST /v1/digest HTTP/1.1\r\nHost: localhost\r\n" \
                        "Content-Length: 10\r\n\r\nab")
      status, _headers, body = parse_raw(raw)
      expect(status).to eq(400)
      expect(Canon::JsonParsing.parse(body)["error"]["code"])
        .to eq("bad_request")
    end
  end

  describe "limits, timeouts and concurrency controls" do
    it "enforces the request body size limit with 413" do
      payload = Canon::JsonParsing.generate(
        { "content" => "<root>#{'x' * 200}</root>", "format" => "xml" },
      )
      server, = start_server(max_size: payload.bytesize - 1)
      response = http_post(server.port, "/v1/digest", payload)
      expect(response.code).to eq("413")
      expect(Canon::JsonParsing.parse(response.body)["error"]["code"])
        .to eq("payload_too_large")
    end

    it "accepts a body exactly at the size limit" do
      payload = Canon::JsonParsing.generate(
        { "content" => "<root>#{'x' * 200}</root>", "format" => "xml" },
      )
      server, = start_server(max_size: payload.bytesize)
      response = http_post(server.port, "/v1/digest", payload)
      expect(response.code).to eq("200")
    end

    it "answers an oversized body without reading it all" do
      skip "POSIX socket harness" if Gem.win_platform?
      server, = start_server(max_size: 64)
      body = "{#{' ' * 4096}}"
      raw = raw_request(server.port,
                        "POST /v1/digest HTTP/1.1\r\nHost: localhost\r\n" \
                        "Content-Type: application/json\r\n" \
                        "Content-Length: #{body.bytesize}\r\n\r\n#{body}")
      status, _headers, response_body = parse_raw(raw)
      expect(status).to eq(413)
      expect(Canon::JsonParsing.parse(response_body)["error"]["code"])
        .to eq("payload_too_large")
    end

    it "answers a read timeout with 408 request_timeout" do
      skip "POSIX socket harness" if Gem.win_platform?
      server, = start_server(timeout: 0.2)
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raw = raw_request(server.port, "GET /health HTTP/1.1\r\nHost: x",
                        read_timeout: 10, close_write: false)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
      status, _headers, body = parse_raw(raw)
      expect(status).to eq(408)
      expect(Canon::JsonParsing.parse(body)["error"]["code"])
        .to eq("request_timeout")
      expect(elapsed).to be < 8.0
    end

    it "answers a stalled body with 408 request_timeout" do
      skip "POSIX socket harness" if Gem.win_platform?
      server, = start_server(timeout: 0.2)
      raw = raw_request(server.port,
                        "POST /v1/digest HTTP/1.1\r\nHost: x\r\n" \
                        "Content-Type: application/json\r\n" \
                        "Content-Length: 20\r\n\r\n{\"content\"",
                        read_timeout: 10, close_write: false)
      status, _headers, body = parse_raw(raw)
      expect(status).to eq(408)
      expect(Canon::JsonParsing.parse(body)["error"]["code"])
        .to eq("request_timeout")
    end
  end

  describe "shutdown" do
    it "stops the accept loop and refuses new connections" do
      server, thread = start_server
      expect(http_get(server.port, "/health").code).to eq("200")

      server.stop
      expect(thread.join(3)).not_to be_nil
      expect(thread.alive?).to be(false)

      expect do
        TCPSocket.new("127.0.0.1", server.port)
      end.to raise_error(Errno::ECONNREFUSED)
    end

    it "bounds shutdown with an idle connection open" do
      server, thread = start_server(timeout: 30, shutdown_timeout: 0.2)
      idle = TCPSocket.new("127.0.0.1", server.port)
      sleep 0.05

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      server.stop
      expect(thread.join(5)).not_to be_nil
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
      expect(elapsed).to be < 3.5
    ensure
      idle&.close
    end

    it "is safe to stop before starting" do
      server = described_class.new(host: "127.0.0.1", port: 0)
      server.stop
      thread = Thread.new { server.start }
      expect(thread.join(3)).not_to be_nil
      expect(thread.alive?).to be(false)
    end
  end
end
