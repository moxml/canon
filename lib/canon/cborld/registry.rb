# frozen_string_literal: true

module Canon
  module Cborld
    # A normalized CBOR-LD Registry Entry: the processing model and the
    # registry dictionaries (`typeTables`) selected by a payload's
    # Registry Entry ID.
    #
    # Accepts both shapes found in the wild:
    #
    # * the specification's shape: `typeTables` mapping a type table
    #   type to `{ value => integer }`, and `processingModel` mapping
    #   `semanticCompression` (boolean) and `codecs` (`{ type => codec
    #   identifier }`);
    # * the published registry YAML shape: `mode` (`"default"`) and
    #   `compressionTable`, an array of `{ "type" => ..., "table" =>
    #   { integer => value } }` entries (the inverse direction).
    #
    # The published "Uncompressed CBOR-LD" entry (ID 0, `mode: default`,
    # no tables) normalizes to a processing model without semantic
    # compression or codecs, matching its registry description and the
    # reference implementation's treatment of ID 0; every other
    # `mode: default` entry uses the specification's default processing
    # model (absent `processingModel`).
    class RegistryEntry
      # @return [Integer] the registry entry ID
      attr_reader :id

      # @return [String, nil] the use case description (registry `domain`)
      attr_reader :domain

      # @return [Object, nil] the registry contact metadata
      attr_reader :contact

      # @return [Boolean] whether the entry is provisional
      attr_reader :provisional

      # @return [Hash{String => Hash}] type table type => value => integer
      attr_reader :type_tables

      # @return [Hash{String => Hash}] type table type => integer => value
      attr_reader :reverse_type_tables

      # @return [Hash, nil] normalized processing model, or nil when the
      #   entry relies on the specification's default processing model
      attr_reader :processing_model

      # @return [Array<String>] type-table types the entry marks
      #   `callerProvidedTable`
      attr_reader :caller_provided_types

      class << self
        # Normalizes a registry entry Hash.
        #
        # @param hash [Hash] the entry definition (string or symbol keys)
        # @param id [Integer] the registry entry ID (the hash's own
        #   `id`/`registryEntryId` keys take precedence when present)
        # @return [RegistryEntry]
        # @raise [Canon::CborLdRegistryError] malformed entry
        def from_hash(hash, id:)
          unless hash.is_a?(Hash)
            raise CborLdRegistryError.new(
              "registry entry must be a Hash, got #{hash.class}",
              code: "ERR_INVALID_REGISTRY_ENTRY",
            )
          end
          entry_id = Cborld.extract_entry_id(hash)
          entry_id = id if entry_id.nil?
          new(hash, entry_id)
        end
      end

      # @param hash [Hash] the entry definition
      # @param id [Integer] the registry entry ID
      def initialize(hash, id)
        unless id.is_a?(Integer) && id >= 0 && id <= Canon::Cbor::UINT64_MAX
          raise CborLdRegistryError.new(
            "registry entry ID must be an unsigned 64-bit integer, got " \
            "#{id.inspect}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end

        @id = id
        fields = stringify_shallow(hash)
        @domain = fields["domain"] || fields["useCase"] || fields["use_case"]
        @contact = fields["contact"]
        @provisional = fields["provisional"] == true
        @type_tables, @caller_provided_types = extract_type_tables(fields)
        @caller_provided_types = @caller_provided_types.freeze
        @reverse_type_tables = build_reverse_tables(@type_tables).freeze
        @processing_model = normalize_processing(fields)
        @type_tables.freeze
        freeze
      end

      # The type tables for this entry with caller-provided overrides
      # merged in (`callerProvidedTable`).
      #
      # @param overrides [Hash, nil] caller-provided type tables in the
      #   specification's shape (`type => { value => integer }`)
      # @return [Hash{String => Hash}]
      # @raise [Canon::CborLdRegistryError] a `callerProvidedTable` was
      #   not supplied
      def resolve_type_tables(overrides)
        normalized_overrides = normalize_overrides(overrides)
        missing = @caller_provided_types - normalized_overrides.keys
        unless missing.empty?
          raise CborLdRegistryError.new(
            "registry entry #{@id} requires caller-provided type tables for " \
            "#{missing.join(', ')}",
            code: "ERR_MISSING_TYPE_TABLE",
          )
        end
        return @type_tables if normalized_overrides.empty?

        merged = @type_tables.dup
        normalized_overrides.each do |type, table|
          merged[type] =
            if merged.key?(type)
              merged[type].merge(table)
            else
              table
            end
        end
        merged
      end

      def inspect
        "#<Canon::Cborld::RegistryEntry id=#{@id} domain=#{@domain.inspect} " \
          "types=#{@type_tables.keys.inspect}>"
      end

      private

      def stringify_shallow(hash)
        hash.each_with_object({}) do |(key, value), result|
          result[key.is_a?(Symbol) ? key.to_s : key] = value
        end
      end

      def extract_type_tables(fields)
        raw = fields["typeTables"]
        raw = fields["compressionTable"] unless fields.key?("typeTables")
        caller_provided = []
        tables = {}
        if raw.nil?
          return [tables, caller_provided]
        end

        if raw.is_a?(Hash)
          raw.each do |type, table|
            type_name = type.to_s
            if table == "callerProvidedTable"
              caller_provided << type_name
              next
            end
            tables[type_name] =
              normalize_table(table, field: "typeTables[#{type_name}]",
                                     invert: :auto)
          end
        elsif raw.is_a?(Array)
          array_style = fields.key?("compressionTable")
          raw.each do |entry|
            unless entry.is_a?(Hash)
              raise CborLdRegistryError.new(
                "typeTables entry must be a Hash, got #{entry.class}",
                code: "ERR_INVALID_REGISTRY_ENTRY",
              )
            end
            entry = stringify_shallow(entry)
            type_name = entry["type"].to_s
            table = entry["table"]
            if table == "callerProvidedTable"
              caller_provided << type_name
              next
            end
            tables[type_name] =
              normalize_table(table, field: "typeTables[#{type_name}]",
                                     invert: array_style ? true : :auto)
          end
        else
          raise CborLdRegistryError.new(
            "typeTables must be a map or array, got #{raw.class}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        [tables, caller_provided]
      end

      def normalize_processing(fields)
        if fields.key?("processingModel") && !fields["processingModel"].nil?
          normalize_processing_model(fields["processingModel"])
        elsif fields.key?("mode")
          normalize_mode(fields["mode"])
        end
      end

      def normalize_processing_model(raw)
        unless raw.is_a?(Hash)
          raise CborLdRegistryError.new(
            "processingModel must be a map, got #{raw.class}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        model = {}
        raw = stringify_shallow(raw)
        if raw.key?("semanticCompression")
          semantic = raw["semanticCompression"]
          unless semantic.equal?(true) || semantic.equal?(false)
            raise CborLdRegistryError.new(
              "processingModel semanticCompression must be a boolean",
              code: "ERR_INVALID_REGISTRY_ENTRY",
            )
          end
          model["semanticCompression"] = semantic
        end
        if raw.key?("codecs")
          codecs = raw["codecs"]
          unless codecs.is_a?(Hash)
            raise CborLdRegistryError.new(
              "processingModel codecs must be a map, got #{codecs.class}",
              code: "ERR_INVALID_REGISTRY_ENTRY",
            )
          end
          model["codecs"] = codecs.each_with_object({}) do |(type, id), result|
            result[type.to_s] = id.is_a?(Symbol) ? id.to_s : id
          end.freeze
        end
        model.freeze
      end

      def normalize_mode(mode)
        case mode.to_s
        when "default"
          if @id.zero? && @type_tables.empty? && @caller_provided_types.empty?
            { "semanticCompression" => false, "codecs" => {} }.freeze
          end
        when "none", "no-compression", "uncompressed"
          { "semanticCompression" => false, "codecs" => {} }.freeze
        else
          raise CborLdRegistryError.new(
            "unknown registry entry mode #{mode.inspect}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
      end

      def normalize_overrides(overrides)
        return {} if overrides.nil?

        unless overrides.is_a?(Hash)
          raise CborLdRegistryError.new(
            "type_tables must be a Hash, got #{overrides.class}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        overrides.each_with_object({}) do |(type, table), result|
          type_name = type.to_s
          result[type_name] =
            normalize_table(table, field: "type_tables[#{type_name}]",
                                   invert: :auto)
        end
      end

      # Normalizes a registry dictionary hash to `{ value => integer }`.
      #
      # `invert: true` means the input is in the published registry's
      # `{ integer => value }` direction; `invert: :auto` treats values
      # that are all non-negative integers as `{ value => integer }` and
      # anything else as `{ integer => value }`.
      def normalize_table(table, field:, invert:)
        unless table.is_a?(Hash)
          raise CborLdRegistryError.new(
            "#{field} must be a map, got #{table.class}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
        return {}.freeze if table.empty?

        direction = invert
        if direction == :auto
          direction = if table.values.all? do |value|
            value.is_a?(Integer) && value >= 0
          end
                        false
                      else
                        true
                      end
        end
        result =
          if direction
            invert_code_to_value(table, field)
          else
            build_value_to_code(table, field)
          end
        seen_codes = {}
        result.each_value do |code|
          if seen_codes.key?(code)
            raise CborLdRegistryError.new(
              "#{field} maps two values to the same code #{code}",
              code: "ERR_INVALID_REGISTRY_ENTRY",
            )
          end
          seen_codes[code] = true
        end
        result.freeze
      end

      def invert_code_to_value(table, field)
        result = {}
        seen_values = {}
        table.each do |raw_code, raw_value|
          code = integer_code(raw_code, field)
          value = normalize_table_key(raw_value, field)
          if seen_values.key?(value)
            raise CborLdRegistryError.new(
              "#{field} maps code #{raw_code} and #{seen_values[value]} to " \
              "the same value",
              code: "ERR_INVALID_REGISTRY_ENTRY",
            )
          end
          seen_values[value] = raw_code
          result[value] = code
        end
        result
      end

      def build_value_to_code(table, field)
        result = {}
        table.each do |raw_value, raw_code|
          value = normalize_table_key(raw_value, field)
          unless raw_code.is_a?(Integer) && raw_code >= 0
            raise CborLdRegistryError.new(
              "#{field} value for #{value.inspect} must be a non-negative " \
              "integer code, got #{raw_code.inspect}",
              code: "ERR_INVALID_REGISTRY_ENTRY",
            )
          end
          if result.key?(value)
            raise CborLdRegistryError.new(
              "#{field} repeats the value #{value.inspect}",
              code: "ERR_INVALID_REGISTRY_ENTRY",
            )
          end
          result[value] = raw_code
        end
        result
      end

      def integer_code(raw_code, field)
        return raw_code if raw_code.is_a?(Integer) && raw_code >= 0
        if raw_code.is_a?(String) && raw_code.match?(/\A\d+\z/)
          return raw_code.to_i
        end

        raise CborLdRegistryError.new(
          "#{field} code must be a non-negative integer, got " \
          "#{raw_code.inspect}",
          code: "ERR_INVALID_REGISTRY_ENTRY",
        )
      end

      def normalize_table_key(value, field)
        case value
        when String, Integer, Float, true, false
          value
        when Symbol
          value.to_s
        else
          raise CborLdRegistryError.new(
            "#{field} keys must be JSON scalar values, got #{value.class}",
            code: "ERR_INVALID_REGISTRY_ENTRY",
          )
        end
      end

      def build_reverse_tables(tables)
        tables.each_with_object({}) do |(type, table), result|
          inverse = {}
          table.each { |value, code| inverse[code] = value }
          result[type] = inverse.freeze
        end
      end
    end

    # An offline registry of CBOR-LD Registry Entries keyed by ID.
    #
    # {Registry.default} is the bundled snapshot of the published CBOR-LD
    # Registry (see {PublishedRegistry}). Callers may pass their own
    # `Registry` or a Hash of `{ id => entry }` through the `registry:`
    # keyword; canon never fetches registry entries from the network.
    class Registry
      class << self
        # The bundled published registry snapshot.
        #
        # @return [Registry]
        def default
          DEFAULT
        end

        # Coerces a `registry:` argument to a {Registry}.
        #
        # @param value [Registry, Hash, nil]
        # @return [Registry]
        def coerce(value)
          case value
          when nil then default
          when Registry then value
          when Hash then new(value)
          else
            raise CborLdRegistryError.new(
              "registry must be a Canon::Cborld::Registry or a Hash keyed by " \
              "registry entry ID, got #{value.class}",
              code: "ERR_INVALID_REGISTRY_ENTRY",
            )
          end
        end
      end

      # @param entries [Hash{Integer => Hash, RegistryEntry}] entries
      #   keyed by registry entry ID
      def initialize(entries = {})
        @entries = {}
        entries.each do |raw_id, value|
          id = normalize_id(raw_id)
          entry =
            if value.is_a?(RegistryEntry)
              value
            else
              RegistryEntry.from_hash(value, id: id)
            end
          @entries[entry.id] = entry
        end
        @entries.freeze
        freeze
      end

      # @param id [Integer] the registry entry ID
      # @return [RegistryEntry]
      # @raise [Canon::CborLdUnknownRegistryEntryError] unknown ID
      def fetch(id)
        entry = self[id]
        unless entry
          raise CborLdUnknownRegistryEntryError.new(
            "unknown CBOR-LD registry entry ID #{id.inspect}",
            code: "ERR_UNKNOWN_REGISTRY_ENTRY",
          )
        end
        entry
      end

      # @param id [Integer] the registry entry ID
      # @return [RegistryEntry, nil]
      def [](id)
        return nil unless id.is_a?(Integer)

        @entries[id]
      end

      # @param id [Integer]
      # @return [Boolean]
      def key?(id)
        id.is_a?(Integer) && @entries.key?(id)
      end

      # @return [Array<Integer>] registered IDs in ascending order
      def ids
        @entries.keys.sort
      end

      def normalize_id(raw_id)
        return raw_id if raw_id.is_a?(Integer) && raw_id >= 0
        if raw_id.is_a?(String) && raw_id.match?(/\A\d+\z/)
          return raw_id.to_i
        end

        raise CborLdRegistryError.new(
          "registry entry ID must be a non-negative integer, got " \
          "#{raw_id.inspect}",
          code: "ERR_INVALID_REGISTRY_ENTRY",
        )
      end

      private :normalize_id

      DEFAULT = Canon::RactorSupport.shareable_value(
        new(PublishedRegistry::ENTRIES),
      )
    end
  end
end
