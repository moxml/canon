# frozen_string_literal: true

module Canon
  module Schema
    module Compatibility
      # One granular schema compatibility change.
      #
      # +impact+ describes how the change affects the set of accepted
      # instances: :widening (new accepts more), :narrowing (new accepts
      # fewer), :incompatible (both directions differ), :neutral (same
      # accepted set, annotations only) or :unknown (not decidable
      # conservatively).
      class Change
        # @return [Symbol] granular change kind
        attr_reader :kind
        # @return [Symbol] one of IMPACTS
        attr_reader :impact
        # @return [String] instance/schema location path
        attr_reader :path
        # @return [String, nil] old schema path
        attr_reader :schema_path
        # @return [Object, nil] old declaration value
        attr_reader :before
        # @return [Object, nil] new declaration value
        attr_reader :after
        # @return [String, nil] human-readable message
        attr_reader :message
        # @return [Symbol, nil] related keyword
        attr_reader :keyword

        def initialize(kind:, impact:, path: "", schema_path: nil, before: nil,
                       after: nil, message: nil, keyword: nil)
          @kind = kind.to_sym
          @impact = normalize_impact(impact)
          @path = path.to_s
          @schema_path = schema_path&.to_s
          @before = before
          @after = after
          @message = message&.to_s
          @keyword = keyword&.to_sym
          freeze
        end

        def widening?
          @impact == :widening
        end

        def narrowing?
          @impact == :narrowing
        end

        def incompatible?
          @impact == :incompatible
        end

        def neutral?
          @impact == :neutral
        end

        def unknown?
          @impact == :unknown
        end

        # True when the change can invalidate old instances under the new
        # schema.
        def breaking_for_old?
          narrowing? || incompatible?
        end

        # True when the change can invalidate new instances under the old
        # schema.
        def breaking_for_new?
          widening? || incompatible?
        end

        def to_h
          hash = {
            kind: @kind,
            impact: @impact,
            path: @path,
            schema_path: @schema_path,
            message: @message,
            keyword: @keyword,
          }
          hash[:before] = @before unless @before.nil?
          hash[:after] = @after unless @after.nil?
          hash
        end

        def ==(other)
          other.is_a?(Change) && other.to_h == to_h
        end
        alias eql? ==

        def hash
          [self.class, to_h].hash
        end

        private

        def normalize_impact(impact)
          key = impact.to_sym
          return key if IMPACTS.include?(key)

          raise InvalidSchemaError,
                "unsupported compatibility impact: #{impact.inspect}"
        end
      end
    end
  end
end
