# frozen_string_literal: true

module Canon
  module Digest
    # Byte counter + OpenSSL digest the streaming writers feed. Writes
    # accumulate in a buffer and flush to the digest in chunks, so the
    # writer's many small appends cost one OpenSSL update per chunk.
    class Sink
      FLUSH_SIZE = 65_536

      attr_reader :bytes

      def initialize(algorithm)
        @digest = OpenSSL::Digest.new(algorithm.to_s)
        @buffer = +"".b
        @bytes = 0
      end

      def <<(chunk)
        @bytes += chunk.bytesize
        @buffer << chunk
        flush if @buffer.bytesize >= FLUSH_SIZE
        self
      end

      def hexdigest
        flush
        @digest.hexdigest
      end

      private

      def flush
        return if @buffer.empty?

        @digest.update(@buffer)
        @buffer.clear
      end
    end
  end
end
