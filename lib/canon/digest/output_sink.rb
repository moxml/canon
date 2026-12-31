# frozen_string_literal: true

module Canon
  module Digest
    # Buffered canonical-output writer for the streaming writers'
    # canonicalize path — the sibling of {Sink}: the same `<<`
    # protocol, writing the bytes to an output instead of hashing
    # them. Writes accumulate in a fixed-size buffer and flush to the
    # output in large chunks, so the writer's many small appends cost
    # one output write per chunk.
    #
    # The output is any object that accepts `<<` with a String — an
    # IO (opened in binary mode for portability), a StringIO, or a
    # String.
    class OutputSink
      FLUSH_SIZE = 65_536

      attr_reader :bytes

      def initialize(out)
        @out = out
        @buffer = +""
        @bytes = 0
      end

      def <<(chunk)
        @bytes += chunk.bytesize
        @buffer << chunk
        flush if @buffer.bytesize >= FLUSH_SIZE
        self
      end

      # Flush the buffered bytes to the output. The streaming writers
      # do not know the output object; canonicalize calls this after
      # the writer finishes.
      def finish
        flush
        self
      end

      def flush
        return self if @buffer.empty?

        @out << @buffer
        @buffer.clear
        self
      end
    end
  end
end
