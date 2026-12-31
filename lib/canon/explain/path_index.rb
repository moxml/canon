# frozen_string_literal: true

module Canon
  module Explain
    # Presence index for the JSON/YAML data-model diff paths.
    #
    # The index is built with the exact path construction
    # {Canon::Comparison::RubyObjectComparator} uses (keys joined with ".",
    # array indices as "[N]"), so a path generated for a document always
    # resolves to that node. Keys containing dots or brackets can collide
    # with another node's generated path; such a path is reported as
    # present, which makes the disambiguation fail over to "unknown" rather
    # than to a wrong answer.
    class PathIndex
      # @param document [String, Hash, Array] the document
      # @param format [Symbol, nil] +:json+ or +:yaml+ for String documents
      def initialize(document, format)
        @document = document
        @format = format
      end

      # Whether the document could be indexed at all.
      #
      # @return [Boolean]
      def available?
        !index_or_nil.nil?
      end

      # Whether the path addresses a node in the document.
      #
      # @param path [String] a comparator diff path (e.g. "a.b[0].c")
      # @return [Boolean] false when the document could not be indexed;
      #   check {#available?} to distinguish
      def include?(path)
        index = index_or_nil
        return false unless index

        index.key?(path)
      end

      private

      def index_or_nil
        return @index_or_nil if defined?(@index_or_nil)

        @index_or_nil = build_index_or_nil
      end

      def build_index_or_nil
        parsed = parse(@document)
        parsed.nil? ? nil : build(parsed)
      end

      def parse(document)
        case document
        when Hash, Array
          document
        when String
          parse_string(document)
        end
      end

      def parse_string(text)
        case @format
        when :json then Canon::JsonParsing.parse(text)
        when :yaml then Canon::YamlParsing.safe_load(text, aliases: true)
        end
      rescue StandardError
        nil
      end

      # Walk the parsed document iteratively, mapping every node to the
      # path the comparator would report for it.
      def build(root)
        paths = {}
        stack = [[root, ""]]
        until stack.empty?
          value, path = stack.pop
          paths[path] = true unless path.empty?
          collect_children(value, path, stack)
        end
        paths
      end

      def collect_children(value, path, stack)
        case value
        when Hash
          value.each do |key, child|
            child_path = path.empty? ? key.to_s : "#{path}.#{key}"
            stack << [child, child_path]
          end
        when Array
          value.each_with_index do |child, index|
            stack << [child, "#{path}[#{index}]"]
          end
        end
      end
    end
  end
end
