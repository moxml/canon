# frozen_string_literal: true

require "socket"

module Canon
  # The `canon serve` HTTP service (moxml/canon#483): a minimal,
  # stdlib-only JSON API over canon's canonicalize, digest, diff, merge
  # and patch operations.
  #
  # Lifecycle: {#bind} opens the listening socket (port 0 picks an
  # ephemeral port, readable from {#port}); {#start} accepts connections
  # until {#stop} — which is trap-safe, only flipping a flag and poking
  # a wakeup pipe — and then shuts down with a bounded grace period.
  # Each connection is handled on its own thread; one request per
  # connection (`Connection: close`).
  class Server
    autoload :Api, "canon/server/api"
    autoload :Http, "canon/server/http"

    DEFAULT_HOST = "127.0.0.1"
    DEFAULT_PORT = 4567
    DEFAULT_MAX_SIZE = 5_242_880
    DEFAULT_TIMEOUT = 30
    DEFAULT_SHUTDOWN_TIMEOUT = 2.0
    ACCEPT_POLL = 0.2

    attr_reader :host, :port, :max_size, :timeout, :shutdown_timeout

    def initialize(host: DEFAULT_HOST, port: DEFAULT_PORT,
                   max_size: DEFAULT_MAX_SIZE, timeout: DEFAULT_TIMEOUT,
                   shutdown_timeout: DEFAULT_SHUTDOWN_TIMEOUT, api: nil)
      @host = host
      @requested_port = port
      @max_size = max_size
      @timeout = timeout
      @shutdown_timeout = shutdown_timeout
      @api = api || Api.new
      @port = nil
      @listener = nil
      @wakeup_reader = nil
      @wakeup_writer = nil
      @connections = {}
      @mutex = Mutex.new
      @stopping = false
    end

    # Bind the listening socket and return self. Idempotent — {#start}
    # calls it too. {#port} is valid only after bind.
    def bind
      return self if @listener

      @listener = TCPServer.new(@host, @requested_port)
      @port = @listener.addr[1]
      @wakeup_reader, @wakeup_writer = IO.pipe
      self
    rescue SystemCallError, SocketError
      close_listener
      raise
    end

    # Accept connections until {#stop}. Blocks; returns self after the
    # bounded shutdown.
    def start
      bind
      serve_loop
      self
    ensure
      finish
    end

    # Ask the server to stop. Safe from a signal trap: it only sets a
    # flag and writes one byte to the wakeup pipe.
    def stop
      @stopping = true
      wake
      nil
    end

    private

    def serve_loop
      until @stopping
        ready = IO.select([@listener, @wakeup_reader], nil, nil, ACCEPT_POLL)
        next if ready.nil?
        break if ready[0].include?(@wakeup_reader)

        socket = accept_socket
        start_connection(socket) if socket
      end
    rescue IOError, Errno::EBADF
      # Listener closed during shutdown.
      nil
    end

    def accept_socket
      socket = @listener.accept_nonblock(exception: false)
      return nil if socket == :wait_readable

      socket
    rescue Errno::EINTR, Errno::ECONNABORTED, Errno::EPROTO,
           Errno::EMFILE, Errno::ENFILE
      nil
    end

    def start_connection(socket)
      thread = Thread.new(socket) do |sock|
        handle_connection(sock)
      ensure
        @mutex.synchronize { @connections.delete(Thread.current) }
      end
      thread.report_on_exception = false
      @mutex.synchronize do
        @connections[thread] = socket
        @connections.delete(thread) unless thread.alive?
      end
      nil
    end

    def handle_connection(socket)
      response = response_for(socket)
      Http.write_response(socket, response, timeout: @timeout)
      half_close(socket)
      Http.linger(socket, timeout: Http::LINGER_TIMEOUT)
    rescue Http::Error, IOError, SystemCallError
      nil
    ensure
      close_socket(socket)
    end

    def response_for(socket)
      request = Http.read_request(socket, max_size: @max_size,
                                          timeout: @timeout)
      @api.call(request)
    rescue Http::Error => e
      Http.error_response(e)
    end

    def half_close(socket)
      socket.shutdown(Socket::SHUT_WR)
    rescue IOError, SystemCallError
      nil
    end

    def wake
      writer = @wakeup_writer
      return if writer.nil? || writer.closed?

      writer.write_nonblock(".", exception: false)
    rescue IOError, SystemCallError
      nil
    end

    def finish
      close_listener
      close_wakeup
      threads = @mutex.synchronize { @connections.keys }
      join_threads(threads, @shutdown_timeout)
      close_remaining_sockets
      join_threads(threads, 0.5)
      @mutex.synchronize { @connections.clear }
      nil
    end

    def join_threads(threads, budget)
      deadline = monotonic + budget
      threads.each do |thread|
        next unless thread.alive?

        remaining = deadline - monotonic
        break if remaining <= 0

        thread.join(remaining)
      end
    end

    def close_remaining_sockets
      sockets = @mutex.synchronize { @connections.values }
      sockets.each { |socket| close_socket(socket) }
    end

    def close_listener
      listener = @listener
      return if listener.nil?

      listener.close unless listener.closed?
    rescue IOError, SystemCallError
      nil
    end

    def close_wakeup
      [@wakeup_reader, @wakeup_writer].each do |io|
        next if io.nil?

        io.close unless io.closed?
      rescue IOError, SystemCallError
        nil
      end
    end

    def close_socket(socket)
      return if socket.nil? || socket.closed?

      socket.close
    rescue IOError, SystemCallError
      nil
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
