# frozen_string_literal: true

module Canon
  module Schema
    module Compatibility
      # Result of a schema-level compatibility diff.
      class Result
        # @return [Array<Change>] deterministic granular changes
        attr_reader :changes
        # @return [Canon::Schema::IR] old schema IR
        attr_reader :old_schema
        # @return [Canon::Schema::IR] new schema IR
        attr_reader :new_schema
        # @return [String] dialect name (json_schema, xsd, dtd, relax_ng)
        attr_reader :dialect

        def initialize(changes:, old_schema:, new_schema:, dialect:)
          @changes = changes.dup.freeze
          @old_schema = old_schema
          @new_schema = new_schema
          @dialect = dialect.to_s
          freeze
        end

        # Compatibility verdict for old instances validated against the
        # new schema (:backward), or new instances validated against the
        # old schema (:forward).
        #
        # @param direction [Symbol] :backward (default) or :forward
        # @return [Symbol] :compatible, :incompatible or :unknown
        def verdict(direction = :backward)
          case normalize_direction(direction)
          when :backward then backward_verdict
          when :forward then forward_verdict
          end
        end

        # Old instances validated against the new schema.
        # @return [Symbol]
        def backward_verdict
          return :incompatible if @changes.any?(&:breaking_for_old?)
          return :unknown if @changes.any?(&:unknown?)

          :compatible
        end

        # New instances validated against the old schema.
        # @return [Symbol]
        def forward_verdict
          return :incompatible if @changes.any?(&:breaking_for_new?)
          return :unknown if @changes.any?(&:unknown?)

          :compatible
        end

        # @param direction [Symbol] :backward or :forward
        # @return [Boolean]
        def compatible?(direction = :backward)
          verdict(direction) == :compatible
        end

        def incompatible?(direction = :backward)
          verdict(direction) == :incompatible
        end

        def unknown?(direction = :backward)
          verdict(direction) == :unknown
        end

        # True when no change alters the accepted instance set (neutral
        # annotation/identity changes only, or no changes at all).
        def equivalent?
          @changes.all?(&:neutral?)
        end

        # Changes that break +direction+ compatibility.
        def breaking_changes(direction = :backward)
          case normalize_direction(direction)
          when :backward
            @changes.select(&:breaking_for_old?)
          when :forward
            @changes.select(&:breaking_for_new?)
          end
        end

        # Changes the core could not decide conservatively.
        def unknowns
          @changes.select(&:unknown?)
        end

        def to_h
          {
            dialect: @dialect,
            compatible: compatible?,
            backward: backward_verdict,
            forward: forward_verdict,
            equivalent: equivalent?,
            changes: @changes.map(&:to_h),
          }
        end

        def ==(other)
          other.is_a?(Result) && other.to_h == to_h
        end
        alias eql? ==

        def hash
          [self.class, to_h].hash
        end

        private

        def normalize_direction(direction)
          key = direction.to_sym
          return :backward if %i[backward old_to_new old_instances].include?(key)
          return :forward if %i[forward new_to_old new_instances].include?(key)

          raise InvalidSchemaError,
                "unsupported compatibility direction: #{direction.inspect} " \
                "(expected :backward or :forward)"
        end
      end
    end
  end
end
