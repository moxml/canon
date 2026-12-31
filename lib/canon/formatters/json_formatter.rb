# frozen_string_literal: true

module Canon
  module Formatters
    # JSON formatter for canonicalization
    class JsonFormatter
      def self.format(json)
        parsed = parse(json)
        Canon::JsonParsing.pretty_generate(sort_json_keys(parsed))
      end

      def self.parse(json)
        # Validate before parsing
        Canon::Validators::JsonValidator.validate!(json)
        # Return as-is if already parsed
        return json if json.is_a?(Hash) || json.is_a?(Array)

        Canon::JsonParsing.parse(json)
      end

      # Build a key-sorted copy of the document and reject non-finite
      # numbers in the same walk. Overflow numbers parse to ±Infinity,
      # which JSON cannot represent: the rejection is canon's, so raise
      # own error (the i_number_real_*_overflow corpus family).
      # Yeptris::JSON.dump would otherwise serialize them as their
      # string spellings.
      def self.sort_json_keys(obj)
        counter = [0]
        limit = Canon::Limits.max_node_count(:json)
        depth_limit = Canon::Limits.configured_depth_limit(:json)
        sorted_json_value(obj, 0, counter, limit, depth_limit)
      end

      def self.sorted_json_value(obj, depth, counter, limit, depth_limit)
        if obj.is_a?(Hash) || obj.is_a?(Array)
          depth += 1
          if depth_limit&.positive? && depth > depth_limit
            raise Canon::SizeLimitExceededError.new(:document_depth, depth,
                                                    depth_limit)
          end
        end
        counter[0] += 1
        if limit&.positive? && counter[0] > limit
          raise Canon::SizeLimitExceededError.new(:node_count, counter[0],
                                                  limit)
        end

        case obj
        when Hash
          # Single pass: sorted keys once, one rebuilt hash. The
          # previous form (transform_values + sort.to_h) rebuilt every
          # container twice per canonicalization.
          sorted = {}
          obj.keys.sort.each do |key|
            sorted[key] = sorted_json_value(obj[key], depth, counter, limit,
                                            depth_limit)
          end
          sorted
        when Array
          obj.map do |item|
            sorted_json_value(item, depth, counter, limit, depth_limit)
          end
        when Float
          return obj if obj.finite?

          raise Canon::ValidationError.new(
            "JSON cannot represent #{obj}: number out of range",
            format: :json,
          )
        else
          obj
        end
      end
      private_class_method :sorted_json_value
    end
  end
end
