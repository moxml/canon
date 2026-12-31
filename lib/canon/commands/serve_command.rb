# frozen_string_literal: true

module Canon
  module Commands
    # Command for the `canon serve` HTTP service (moxml/canon#483):
    # binds a {Canon::Server} on HOST:PORT, prints the bound address
    # (with `--port 0` the ephemeral port the OS picked) and serves
    # until SIGINT/SIGTERM, shutting down with a bounded grace period.
    class ServeCommand
      def initialize(options = {})
        @options = options
      end

      def run
        host = (@options[:host] || Canon::Server::DEFAULT_HOST).to_s
        port = integer_option(:port, Canon::Server::DEFAULT_PORT, 0..65_535)
        max_size = integer_option(:max_size,
                                  Canon::Server::DEFAULT_MAX_SIZE, 1..)
        timeout = number_option(:timeout, Canon::Server::DEFAULT_TIMEOUT)
        server = Canon::Server.new(host: host, port: port,
                                   max_size: max_size, timeout: timeout)
        server.bind
        announce(host, server.port)
        install_signal_handlers(server)
        server.start
      rescue Errno::EADDRINUSE => e
        abort "Error: Address already in use: #{e.message}"
      rescue Errno::EADDRNOTAVAIL, Errno::EACCES, SocketError => e
        abort "Error: Cannot bind #{host}:#{port}: #{e.message}"
      rescue Canon::Error => e
        abort "Error: #{e.message}"
      end

      private

      def announce(host, port)
        puts "Canon server listening on http://#{host}:#{port}"
        $stdout.flush
      end

      def install_signal_handlers(server)
        %w[INT TERM].each do |signal|
          next unless Signal.list.key?(signal)

          Signal.trap(signal) { server.stop }
        end
      end

      def integer_option(key, default, range)
        raw = @options[key]
        return default if raw.nil?

        value = Integer(raw)
        raise ArgumentError if raw.is_a?(Numeric) && raw != value
        raise ArgumentError unless range.cover?(value)

        value
      rescue ArgumentError, TypeError
        abort "Error: Invalid --#{key.to_s.tr('_', '-')}: #{raw.inspect}" \
              "#{range_suffix(range)}"
      end

      def number_option(key, default)
        raw = @options[key]
        return default if raw.nil?

        value = Float(raw)
        raise ArgumentError unless value.positive? && value.finite?

        value
      rescue ArgumentError, TypeError
        abort "Error: Invalid --#{key.to_s.tr('_', '-')}: #{raw.inspect} " \
              "(must be a positive number of seconds)"
      end

      def range_suffix(range)
        return " (must be a positive integer)" if range.end.nil?

        " (must be between #{range.first} and #{range.last})"
      end
    end
  end
end
