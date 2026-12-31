# frozen_string_literal: true

module Canon
  module Digest
    # Streaming canonical YAML writer: Psych's event parser reads the
    # io and the handler builds one value at a time. A top-level
    # block sequence streams item by item — each item is canonicalized
    # and emitted the moment it completes; any other document shape
    # (mapping, scalar, empty) is held as one root value and emitted
    # at document end (one container, never the whole stream).
    #
    # Scalar resolution rides Psych's own visitor (the same permitted
    # classes as the in-memory lane's safe_load), and merge keys
    # follow the YAML merge spec as yeptris resolves it: explicit
    # keys win over merged ones, earlier merge sources win over
    # later.
    class YamlStream < Psych::Handler
      DONE_SIGNAL = Object.new.freeze
      private_constant :DONE_SIGNAL

      def self.digest(io, sink)
        write(io, sink)
        sink.hexdigest
      end

      # Stream the canonical YAML bytes into `sink` without hashing —
      # the canonicalize lane's entry point ({Canon::Digest.canonicalize_io}).
      def self.write(io, sink)
        handler = new(sink)
        parser = Psych::Parser.new(handler)
        begin
          # Stop after the first document, the way Psych.parse (and the
          # in-memory safe_load built on it) reads only the first
          # document of a stream.
          catch(DONE_SIGNAL) { parser.parse(io) }
        rescue Psych::SyntaxError => e
          raise Canon::ValidationError.new(e.message, format: :yaml)
        end
        handler.finish
        sink
      end

      def initialize(sink)
        super()
        @sink = sink
        @value_stack = []
        @anchors = {}
        @root_state = :none
        @root_value = nil
        @header_emitted = false
        @finalized = false
        @visitor = build_scalar_visitor
      end

      def start_document(_version, _tag_directives, _implicit)
        @root_state = :pending
      end

      def end_document(_implicit)
        finalize_document
        throw DONE_SIGNAL
      end

      def start_sequence(anchor, _tag, _implicit, _style)
        if @value_stack.empty? && @root_state == :pending
          @root_state = :streaming
          @value_stack.push({ kind: :root_sequence })
          return
        end

        value = []
        @anchors[anchor] = value if anchor
        @value_stack.push({ kind: :array, value: value })
      end

      def end_sequence
        frame = @value_stack.pop
        return if frame[:kind] == :root_sequence

        deliver(frame[:value])
      end

      def start_mapping(anchor, _tag, _implicit, _style)
        value = {}
        @anchors[anchor] = value if anchor
        @value_stack.push({ kind: :map, value: value, pending_key: nil,
                            has_key: false, merge_key: false, merges: [] })
      end

      def end_mapping
        frame = @value_stack.pop
        apply_merges(frame)
        deliver(frame[:value])
      end

      def scalar(value, anchor, tag, plain, quoted, style)
        resolved = resolve_scalar(value, tag, plain, quoted, style)
        @anchors[anchor] = resolved if anchor
        merge = plain && tag.nil? && value == "<<"
        deliver(resolved, merge_key: merge)
      end

      def alias(anchor)
        unless @anchors.key?(anchor)
          raise Canon::Error,
                "Unknown YAML alias *#{anchor} in the streaming digest"
        end

        value = @anchors[anchor]
        deliver(value, merge_key: value == "<<")
      end

      # Parser end without any document (empty or comment-only input).
      def finish
        finalize_document unless @finalized
      end

      private

      def finalize_document
        return if @finalized

        @finalized = true
        case @root_state
        when :pending, :none
          emit_canonical(nil)
        when :streaming
          emit_canonical([]) unless @header_emitted
        when :buffered
          emit_canonical(@root_value)
        end
      end

      def deliver(value, merge_key: false)
        frame = @value_stack.last
        if frame.nil?
          @root_state = :buffered
          @root_value = value
          return
        end

        case frame[:kind]
        when :root_sequence
          emit_item(value)
        when :array
          frame[:value] << value
        else
          assign_map_entry(frame, value, merge_key)
        end
      end

      def assign_map_entry(frame, value, merge_key)
        unless frame[:has_key]
          frame[:pending_key] = value
          frame[:has_key] = true
          frame[:merge_key] = merge_key
          return
        end

        key = frame[:pending_key]
        if frame[:merge_key]
          frame[:merge_key] = false
          if value.is_a?(Hash)
            frame[:merges] << value
            frame[:pending_key] = nil
            frame[:has_key] = false
            return
          elsif value.is_a?(Array) && value.all?(Hash)
            frame[:merges].concat(value)
            frame[:pending_key] = nil
            frame[:has_key] = false
            return
          end
        end
        frame[:value][key] = value
        frame[:pending_key] = nil
        frame[:has_key] = false
      end

      def apply_merges(frame)
        merges = frame[:merges]
        return if merges.empty?

        value = frame[:value]
        merges.each do |source|
          source.each do |key, entry|
            value[key] = entry unless value.key?(key)
          end
        end
      end

      def resolve_scalar(value, tag, plain, quoted, style)
        node = Psych::Nodes::Scalar.new(value, nil, tag, plain, quoted, style)
        @visitor.accept(node)
      end

      def build_scalar_visitor
        loader = Psych::ClassLoader::Restricted.new(%w[Symbol Date Time], [])
        scanner = Psych::ScalarScanner.new(loader)
        Psych::Visitors::ToRuby.new(scanner, loader)
      end

      def emit_item(item)
        unless @header_emitted
          @sink << "---\n"
          @header_emitted = true
        end
        @sink << transform_item(item)
      end

      # One sequence item as YAML.dump([item]) spells it: the item's
      # whole-document dump re-indented under a "- " marker.
      def transform_item(item)
        dumped = Canon::YamlParsing.dump(sorted(item))
        body = dumped.sub(/\A---[ \t]?/, "")
        return "-\n" if body.empty? || body == "\n"

        unless body.start_with?("\n")
          return "- #{body}"
        end

        lines = body.delete_prefix("\n").lines
        return "-\n" if lines.empty?

        out = "- #{lines[0]}"
        lines[1..].each do |line|
          out << (line == "\n" ? "\n" : "  #{line}")
        end
        out
      end

      def emit_canonical(value)
        @sink << Canon::YamlParsing.dump(sorted(value))
      end

      def sorted(value)
        Canon::Formatters::YamlFormatter.sort_yaml_keys(value)
      end
    end
  end
end
