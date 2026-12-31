# frozen_string_literal: true

require "yaml"

module Canon
  module Formatters
    # YAML formatter for canonicalization
    class YamlFormatter
      def self.format(yaml)
        parsed = parse(yaml)
        Canon::YamlParsing.dump(sort_yaml_keys(parsed))
      end

      def self.parse(yaml)
        # Validate before parsing
        Canon::Validators::YamlValidator.validate!(yaml)
        # Return as-is if already parsed
        return yaml if yaml.is_a?(Hash) || yaml.is_a?(Array)

        Canon::YamlParsing.safe_load(yaml, aliases: true)
      end

      def self.sort_yaml_keys(obj)
        counter = [0]
        limit = Canon::Limits.max_node_count(:yaml)
        depth_limit = Canon::Limits.configured_depth_limit(:yaml)
        sorted_yaml_value(obj, 0, counter, limit, depth_limit)
      end

      def self.sorted_yaml_value(obj, depth, counter, limit, depth_limit)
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
          # Single pass: sorted keys once, one rebuilt hash (the
          # transform_values + sort.to_h form rebuilt every container
          # twice). YAML mapping keys are heterogeneous by nature
          # (strings, symbols, integers, nil, complex collections) —
          # the canonical order is the TOTAL order over [class, to_s];
          # homogeneous String keys sort exactly as before.
          sorted = {}
          obj.keys.sort_by { |key| [key.class.name, key.to_s] }.each do |key|
            sorted[key] = sorted_yaml_value(obj[key], depth, counter, limit,
                                            depth_limit)
          end
          sorted
        when Array
          obj.map do |item|
            sorted_yaml_value(item, depth, counter, limit, depth_limit)
          end
        else
          obj
        end
      end
      private_class_method :sorted_yaml_value
    end
  end
end
