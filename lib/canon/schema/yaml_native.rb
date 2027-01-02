# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName

require "date"
require "moxml"
require "psych"

module Canon
  module Schema
    # Native YAML data model for schema-aware YAML diff (moxml/canon#547).
    #
    # Parses YAML through the moxml YAML document/node model
    # (`Moxml::YAML.document`) so explicit tags, anchors, aliases, merge
    # keys and multi-document streams survive into the schema-typed
    # model. Scalar tag resolution follows the YAML 1.2
    # core, JSON and failsafe schemas (with Canon's canonical-YAML
    # timestamp extension under :core); explicit standard tags always
    # resolve. Alias cycles, unknown aliases and malformed tags refuse
    # cleanly; alias expansion obeys the node-count and depth hazard
    # bounds. Anchor names are presentation metadata (never compared)
    # unless an identity policy selects them.
    module YAMLNative
      SCHEMAS = %i[core json failsafe].freeze
      STANDARD_PREFIX = "tag:yaml.org,2002:"
      MERGE_KEY = "<<"

      INTEGER_DECIMAL = /\A[-+]?[0-9]+\z/
      INTEGER_OCTAL = /\A([-+]?)0o([0-7]+)\z/
      INTEGER_HEX = /\A([-+]?)0x([0-9a-fA-F]+)\z/
      FLOAT_DECIMAL = /\A[-+]?(?:\.[0-9]+|[0-9]+(?:\.[0-9]*)?)(?:[eE][-+]?[0-9]+)?\z/
      JSON_NUMBER = /\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?\z/
      DATE_PATTERN = /\A(-?\d{4,})-(\d{2})-(\d{2})\z/
      DATETIME_PATTERN = /\A(-?\d{4,})-(\d{2})-(\d{2})[Tt ](\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:?\d{2})?\z/

      # One resolved YAML data-model value with native tag/anchor metadata.
      class YAMLValue
        attr_reader :kind, :value, :tag, :anchor, :explicit_tag, :plain,
                    :style, :subtree_size

        def initialize(kind:, value:, tag:, anchor: nil, explicit_tag: false,
                       plain: false, style: nil, subtree_size: 1)
          @kind = kind
          @value = value
          @tag = tag
          @anchor = anchor
          @explicit_tag = explicit_tag ? true : false
          @plain = plain ? true : false
          @style = style
          @subtree_size = subtree_size
          freeze
        end

        def scalar?
          @kind == :scalar
        end

        def sequence?
          @kind == :sequence
        end

        def mapping?
          @kind == :mapping
        end

        # Converts to the plain Ruby value tree consumed by the typed
        # instance builder.
        def to_ruby
          case @kind
          when :sequence
            @value.map(&:to_ruby)
          when :mapping
            @value.each_with_object({}) do |(key, item), out|
              out[key.to_ruby] = item.to_ruby
            end
          else
            @value
          end
        end

        # Collects path-keyed native tag/anchor metadata for the typed
        # instance builder (JSON Pointer paths matching TypedNode#path).
        def collect_meta(meta, path: "")
          meta[path] = { tag: @tag, anchor: @anchor }
          case @kind
          when :sequence
            @value.each_with_index do |item, index|
              item.collect_meta(meta, path: "#{path}/#{index}")
            end
          when :mapping
            @value.each do |key, item|
              key_text = key.to_ruby.to_s
              child = "#{path}/#{key_text.gsub('~', '~0').gsub('/', '~1')}"
              item.collect_meta(meta, path: child)
            end
          end
          meta
        end
      end

      # A parsed YAML stream: an ordered list of documents.
      class Stream
        attr_reader :documents, :schema

        def initialize(documents:, schema:)
          @documents = documents.freeze
          @schema = schema
          freeze
        end

        def document_count
          @documents.length
        end
      end

      # Typed schema-aware view of a multi-document (or empty) YAML
      # stream: one TypedDocument per document with document-prefixed
      # validation paths.
      class TypedStream
        attr_reader :documents, :schema, :violations

        def initialize(documents:, schema:)
          @documents = documents.freeze
          @schema = schema
          @violations = build_violations
          freeze
        end

        def format
          :yaml
        end

        def valid?
          violations.empty?
        end

        def document_count
          @documents.length
        end

        private

        def build_violations
          list = []
          @documents.each_with_index do |document, index|
            document.violations.each do |violation|
              list << TypedViolation.new(
                path: document_path(index, violation.path),
                schema_path: violation.schema_path,
                keyword: violation.keyword,
                message: violation.message,
              )
            end
          end
          list.freeze
        end

        def document_path(index, path)
          prefix = "/documents/#{index}"
          return prefix if path.nil? || path.empty?

          "#{prefix}#{path}"
        end
      end

      module_function

      def validate_schema!(schema)
        value = (schema || :core).to_sym
        return value if SCHEMAS.include?(value)

        raise InvalidInstanceError,
              "unsupported YAML schema: #{schema.inspect} " \
              "(expected core, json or failsafe)"
      end

      # Parses a YAML source (or returns an existing Stream) into native
      # YAML documents.
      #
      # @param source [String, Stream] YAML text or parsed stream
      # @param schema [Symbol] :core, :json or :failsafe
      # @return [Stream]
      def parse_stream(source, schema: :core)
        return source if source.is_a?(Stream)

        unless source.is_a?(String)
          raise InvalidInstanceError,
                "YAML source must be a String or YAMLNative::Stream, " \
                "got #{source.class}"
        end

        resolved_schema = validate_schema!(schema)
        Canon::Limits.check_file_size!(source, :yaml)
        document = begin
          Moxml::YAML.document(source)
        rescue Moxml::FormatParseError => e
          raise translate_parse_error(e)
        end
        builder = Builder.new(schema: resolved_schema)
        documents = if document.nil?
                      []
                    else
                      Array.new(document.document_count) do |index|
                        builder.build_document(document.root(index))
                      end
                    end
        if documents.length > Canon::Multidoc::MAX_DOCUMENTS
          raise Canon::SizeLimitExceededError.new(
            :multidoc_documents, documents.length,
            Canon::Multidoc::MAX_DOCUMENTS
          )
        end

        Stream.new(documents: documents, schema: resolved_schema)
      end

      # Translates a moxml YAML parse failure into the canon schema error
      # taxonomy: undefined aliases are InvalidInstanceError, depth
      # breaches are SizeLimitExceededError, and every other malformed
      # document stays a Psych::SyntaxError.
      def translate_parse_error(error)
        message = error.message.to_s
        first = message.lines.first.to_s.strip
        if error.reason == :depth_limit
          limit = Canon::Limits.configured_depth_limit(:yaml) ||
            Canon::Limits::YAML_ENGINE_DEPTH
          raise Canon::SizeLimitExceededError.new(:document_depth, nil,
                                                  limit)
        end
        if message.include?("undefined anchor")
          raise InvalidInstanceError, "unknown YAML alias (#{first})"
        end

        raise Psych::SyntaxError.new(nil, 0, 0, 0, message, "")
      end

      # Builds the schema-typed YAML view for schema-aware diffing: a
      # TypedDocument for a single-document stream, a TypedStream for
      # multi-document or empty streams.
      def build_typed(source, schema_ir, schema: :core)
        stream = parse_stream(source, schema: schema)
        documents = stream.documents.map do |document|
          build_typed_document(document, schema_ir)
        end
        return documents.first if documents.length == 1

        TypedStream.new(documents: documents, schema: schema_ir)
      end

      # Builds a single typed YAML document (first document of a stream;
      # a document-less stream yields a null document, matching
      # TypedDocument.build's single-document semantics).
      def typed_document(source, schema_ir, schema: :core)
        stream = parse_stream(source, schema: schema)
        document = stream.documents.first || null_document
        build_typed_document(document, schema_ir)
      end

      def null_document
        YAMLValue.new(kind: :scalar, value: nil, tag: "!!null")
      end

      def build_typed_document(document, schema_ir)
        ruby = document.to_ruby
        Canon::Limits.check_value_node_count!(ruby, :yaml)
        meta = document.collect_meta({}, path: "")
        TypedDocument.build(ruby, schema_ir, format: :yaml, yaml_meta: meta)
      end

      # Walks the moxml YAML node tree into YAMLValue trees.
      class Builder
        def initialize(schema:)
          @schema = schema
          @anchors = {}
          @node_count = 0
          @node_limit = Canon::Limits.max_node_count(:yaml)
          @depth_limit = Canon::Limits.configured_depth_limit(:yaml) ||
            Canon::Limits::YAML_ENGINE_DEPTH
        end

        def build_document(root)
          @anchors = {}
          return YAMLNative.null_document unless root

          build_node(root, 0)
        end

        private

        def build_node(node, depth)
          check_depth!(depth)
          case node.kind
          when :scalar then build_scalar(node)
          when :sequence then build_sequence(node, depth)
          when :mapping then build_mapping(node, depth)
          when :alias then build_alias(node)
          else
            raise InvalidInstanceError,
                  "unsupported YAML node: #{node.kind.inspect}"
          end
        end

        def build_scalar(node)
          count_node!
          explicit = normalize_tag(node.tag)
          raw = node.text.to_s
          plain = node.style == :plain || node.style.nil?
          value, resolved_tag = resolve_scalar(raw, explicit, plain)
          result = YAMLValue.new(
            kind: :scalar, value: value, tag: resolved_tag,
            anchor: present_anchor(node.anchor),
            explicit_tag: !explicit.nil?, plain: plain,
            style: node.style, subtree_size: 1
          )
          register_anchor(node.anchor, result)
          result
        end

        def build_sequence(node, depth)
          count_node!
          explicit = normalize_tag(node.tag)
          validate_container_tag!(explicit, "!!seq")
          anchor = present_anchor(node.anchor)
          start_anchor(anchor)
          items = node.items.map { |child| build_node(child, depth + 1) }
          size = 1 + items.sum(&:subtree_size)
          result = YAMLValue.new(
            kind: :sequence, value: items.freeze, tag: explicit || "!!seq",
            anchor: anchor, explicit_tag: !explicit.nil?, subtree_size: size
          )
          finish_anchor(anchor, result)
          result
        end

        def build_mapping(node, depth)
          count_node!
          explicit = normalize_tag(node.tag)
          validate_container_tag!(explicit, "!!map")
          anchor = present_anchor(node.anchor)
          start_anchor(anchor)
          explicit_pairs = []
          merges = []
          node.pairs.each do |key_node, value_node|
            key = build_node(key_node, depth + 1)
            merge = merge_key?(key)
            value = build_node(value_node, depth + 1)
            if merge
              merges.concat(merge_mappings(value))
            else
              merge_explicit_pair!(explicit_pairs, key, value)
            end
          end
          pairs = apply_merges(explicit_pairs, merges)
          size = 1 + pairs.sum do |key, item|
            key.subtree_size + item.subtree_size
          end
          result = YAMLValue.new(
            kind: :mapping, value: pairs.freeze, tag: explicit || "!!map",
            anchor: anchor, explicit_tag: !explicit.nil?, subtree_size: size
          )
          finish_anchor(anchor, result)
          result
        end

        def build_alias(node)
          target_node = node.alias_target
          anchor = target_node && present_anchor(target_node.anchor)
          target = anchor ? @anchors[anchor] : nil
          if target.nil?
            raise InvalidInstanceError,
                  "unknown YAML alias *#{anchor}"
          end
          if target == :in_progress
            raise InvalidInstanceError,
                  "cyclic YAML alias *#{anchor} is not allowed"
          end

          @node_count += target.subtree_size
          check_node_limit!
          target
        end

        # --- anchors and hazards ------------------------------------------------

        def present_anchor(anchor)
          text = anchor.to_s
          text.empty? ? nil : text
        end

        def start_anchor(anchor)
          @anchors[anchor] = :in_progress if anchor
        end

        def finish_anchor(anchor, value)
          @anchors[anchor] = value if anchor
        end

        def register_anchor(anchor, value)
          finished = present_anchor(anchor)
          @anchors[finished] = value if finished
        end

        def count_node!
          @node_count += 1
          check_node_limit!
        end

        def check_node_limit!
          limit = @node_limit
          return unless limit&.positive? && @node_count > limit

          raise Canon::SizeLimitExceededError.new(:node_count, @node_count,
                                                  limit)
        end

        def check_depth!(depth)
          return unless depth > @depth_limit

          raise Canon::SizeLimitExceededError.new(:document_depth, depth,
                                                  @depth_limit)
        end

        # --- merge keys ---------------------------------------------------------

        def merge_key?(key)
          key.scalar? && key.plain && !key.explicit_tag &&
            key.value == MERGE_KEY && key.tag == "!!str"
        end

        def merge_mappings(value)
          case value.kind
          when :mapping then [value]
          when :sequence
            unless value.value.all?(&:mapping?)
              raise InvalidInstanceError,
                    "YAML merge key requires a mapping or sequence of mappings"
            end
            value.value
          else
            raise InvalidInstanceError,
                  "YAML merge key requires a mapping or sequence of mappings"
          end
        end

        def merge_explicit_pair!(pairs, key, value)
          key_identity = key.to_ruby
          existing = pairs.find { |pair_key, _| pair_key.to_ruby == key_identity }
          if existing
            existing[1] = value
          else
            pairs << [key, value]
          end
        end

        def apply_merges(explicit_pairs, merges)
          result = explicit_pairs.dup
          present = explicit_pairs.to_h { |key, _| [key.to_ruby, true] }
          merges.each do |source|
            source.value.each do |key, item|
              identity = key.to_ruby
              next if present[identity]

              present[identity] = true
              result << [key, item]
            end
          end
          result
        end

        # --- tags and scalar resolution ----------------------------------------

        def normalize_tag(tag)
          return nil if tag.nil?

          text = tag.to_s
          return nil if text.empty?
          return "!!#{text.delete_prefix(STANDARD_PREFIX)}" if
            text.start_with?(STANDARD_PREFIX)

          text
        end

        def validate_container_tag!(explicit, expected)
          return if explicit.nil?

          allowed = [expected]
          allowed << "!!set" if expected == "!!map"
          allowed.push("!!omap", "!!pairs") if expected == "!!seq"
          return if allowed.include?(explicit)
          return unless explicit.start_with?("!!")

          raise InvalidInstanceError,
                "YAML tag #{explicit} is not valid for a container " \
                "(expected #{expected})"
        end

        def resolve_scalar(raw, explicit, plain)
          if explicit
            resolve_explicit(raw, explicit)
          elsif !plain
            [raw, "!!str"]
          else
            resolve_implicit(raw)
          end
        end

        def resolve_implicit(raw)
          case @schema
          when :failsafe
            [raw, "!!str"]
          when :json
            resolve_json(raw)
          else
            resolve_core(raw)
          end
        end

        def resolve_core(raw)
          return [nil, "!!null"] if null_scalar?(raw)
          return [true, "!!bool"] if %w[true True TRUE].include?(raw)
          return [false, "!!bool"] if %w[false False FALSE].include?(raw)

          integer = parse_core_integer(raw)
          return [integer, "!!int"] unless integer.nil?

          float = parse_core_float(raw)
          return [float, "!!float"] unless float.nil?

          temporal = parse_implicit_timestamp(raw)
          return [temporal, "!!timestamp"] unless temporal.nil?

          [raw, "!!str"]
        end

        def resolve_json(raw)
          return [nil, "!!null"] if raw.empty? || raw == "null"
          return [true, "!!bool"] if raw == "true"
          return [false, "!!bool"] if raw == "false"

          if JSON_NUMBER.match?(raw)
            return raw.match?(/[.eE]/) ? [Float(raw), "!!float"] : [Integer(raw, 10), "!!int"]
          end

          [raw, "!!str"]
        end

        def resolve_explicit(raw, tag)
          case tag
          when "!!str" then [raw, "!!str"]
          when "!!null" then resolve_explicit_null(raw)
          when "!!bool" then resolve_explicit_bool(raw)
          when "!!int" then resolve_explicit_int(raw)
          when "!!float" then resolve_explicit_float(raw)
          when "!!timestamp" then resolve_explicit_timestamp(raw)
          when "!!binary" then [resolve_binary(raw), "!!binary"]
          when "!!seq", "!!map", "!!set", "!!omap", "!!pairs"
            raise InvalidInstanceError,
                  "YAML tag #{tag} is not valid for a scalar"
          else
            [raw, tag]
          end
        end

        def resolve_explicit_null(raw)
          text = raw.strip
          unless text.empty? || text == "~" ||
              %w[null Null NULL].include?(text)
            raise InvalidInstanceError,
                  "invalid YAML !!null scalar: #{raw.inspect}"
          end
          [nil, "!!null"]
        end

        def resolve_explicit_bool(raw)
          text = raw.strip
          return [true, "!!bool"] if %w[true True TRUE].include?(text)
          return [false, "!!bool"] if %w[false False FALSE].include?(text)

          raise InvalidInstanceError,
                "invalid YAML !!bool scalar: #{raw.inspect}"
        end

        def resolve_explicit_int(raw)
          integer = parse_core_integer(raw.strip)
          if integer.nil?
            raise InvalidInstanceError,
                  "invalid YAML !!int scalar: #{raw.inspect}"
          end
          [integer, "!!int"]
        end

        def resolve_explicit_float(raw)
          text = raw.strip
          if INTEGER_DECIMAL.match?(text)
            return [Float(text), "!!float"]
          end

          float = parse_core_float(text)
          if float.nil?
            raise InvalidInstanceError,
                  "invalid YAML !!float scalar: #{raw.inspect}"
          end
          [float, "!!float"]
        end

        def resolve_explicit_timestamp(raw)
          temporal = parse_timestamp(raw.strip)
          if temporal.nil?
            raise InvalidInstanceError,
                  "invalid YAML !!timestamp scalar: #{raw.inspect}"
          end
          [temporal, "!!timestamp"]
        end

        def null_scalar?(raw)
          raw.empty? || raw == "~" || %w[null Null NULL].include?(raw)
        end

        def parse_core_integer(raw)
          if INTEGER_DECIMAL.match?(raw)
            return Integer(raw, 10)
          end

          if (match = INTEGER_OCTAL.match(raw))
            value = match[2].to_i(8)
            return match[1] == "-" ? -value : value
          end
          if (match = INTEGER_HEX.match(raw))
            value = match[2].to_i(16)
            return match[1] == "-" ? -value : value
          end

          nil
        rescue ArgumentError
          nil
        end

        def parse_core_float(raw)
          return Float::INFINITY if %w[.inf .Inf .INF +.inf +.Inf +.INF].include?(raw)
          return -Float::INFINITY if %w[-.inf -.Inf -.INF].include?(raw)
          return Float::NAN if %w[.nan .NaN .NAN].include?(raw)
          return nil unless FLOAT_DECIMAL.match?(raw)
          return nil unless raw.include?(".") || raw.match?(/[eE]/)

          Float(raw.sub(/\.(?=[eE]|\z)/, ".0"))
        rescue ArgumentError
          nil
        end

        def parse_implicit_timestamp(raw)
          return nil unless raw.match?(/\A\d{4}-\d{2}-\d{2}/)

          parse_timestamp(raw)
        end

        def parse_timestamp(text)
          if (match = DATE_PATTERN.match(text))
            year = match[1].to_i
            month = match[2].to_i
            day = match[3].to_i
            return nil unless Date.valid_date?(year, month, day)

            return Date.new(year, month, day)
          end
          match = DATETIME_PATTERN.match(text)
          return nil unless match

          year = match[1].to_i
          month = match[2].to_i
          day = match[3].to_i
          hour = match[4].to_i
          minute = match[5].to_i
          second = match[6].to_i
          fraction = match[7] ? Rational(match[7].to_i, 10**match[7].length) : 0
          offset = parse_offset(match[8])
          return nil if offset == :invalid
          return nil unless Date.valid_date?(year, month, day) &&
            hour <= 23 && minute <= 59 && second <= 60
          return nil if offset.nil? && !match[8].nil?

          DateTime.new(year, month, day, hour, minute,
                       second + fraction, offset || 0)
        rescue ArgumentError
          nil
        end

        def parse_offset(zone)
          return 0 if zone.nil? || zone == "Z"

          match = /\A([+-])(\d{2}):?(\d{2})\z/.match(zone)
          return :invalid unless match

          sign = match[1] == "-" ? -1 : 1
          sign * ((match[2].to_i * 3600) + (match[3].to_i * 60))/86_400r
        end

        def resolve_binary(raw)
          compact = raw.gsub(/\s+/, "")
          return "".b if compact.empty?
          unless /\A[A-Za-z0-9+\/]*={0,2}\z/.match?(compact) &&
              (compact.length % 4).zero?
            raise InvalidInstanceError,
                  "invalid YAML !!binary scalar"
          end

          compact.unpack1("m0")
        rescue ArgumentError
          raise InvalidInstanceError, "invalid YAML !!binary scalar"
        end
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/ParameterLists, Naming/MethodParameterName
