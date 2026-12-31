# frozen_string_literal: true

module Canon
  module Explain
    # The deterministic structured change summary derived from canon's diff
    # result.
    #
    # {#to_h} is the stable JSON-ready shape; {#text} is the offline
    # deterministic narrative (one header sentence plus one sentence per
    # change). Both are derived strictly from the diff entries — no
    # network, no document re-reading beyond the JSON/YAML presence index
    # for null-valued member diffs.
    class Summary
      # Kind order used in counts sentences.
      KIND_ORDER = %i[added removed changed reordered formatting].freeze

      attr_reader :format, :changes, :counts, :profile, :algorithm, :text

      # Build a summary from a diff result.
      #
      # @param result [Canon::Comparison::ComparisonResult, Array] the
      #   comparison result, or the verbose differences Array
      # @param format [Symbol, String, nil] format label for an Array
      #   result (ignored for a ComparisonResult, which carries its own)
      # @param profile [Symbol, String, Hash, nil] the profile the
      #   comparison used
      # @param documents [Array, nil] the two compared documents (used to
      #   disambiguate null-valued member diffs in JSON/YAML)
      # @return [Canon::Explain::Summary]
      def self.from_result(result, format: nil, profile: nil, documents: nil)
        unless result.is_a?(Canon::Comparison::ComparisonResult) ||
            result.is_a?(Array)
          raise Canon::Error,
                "Expected a ComparisonResult or an Array of differences, " \
                "got #{result.class}"
        end

        unpacked = unpack(result, format)
        presence = Presence.new(documents, unpacked[:format])
        changes = unpacked[:differences].filter_map do |diff|
          Change.from_difference(diff, presence: presence)
        end
        new(
          format: unpacked[:format],
          equivalent: unpacked[:equivalent],
          changes: sort_changes(changes),
          profile: profile,
          algorithm: unpacked[:algorithm],
        )
      end

      class << self
        private

        # Extract the differences, format label, equivalence and algorithm
        # from a ComparisonResult or a differences Array.
        def unpack(result, format)
          if result.is_a?(Canon::Comparison::ComparisonResult)
            {
              differences: result.differences,
              format: (format || result.format || :json).to_sym,
              equivalent: result.equivalent?,
              algorithm: result.algorithm || :dom,
            }
          else
            {
              differences: result,
              format: (format || :json).to_sym,
              equivalent: result.empty?,
              algorithm: :dom,
            }
          end
        end

        # A deterministic order independent of document key order.
        def sort_changes(changes)
          changes.sort_by do |change|
            [change.path, change.kind.to_s, change.dimension.to_s,
             change.description]
          end
        end
      end

      # @param format [Symbol]
      # @param equivalent [Boolean] whether the documents are equivalent
      # @param changes [Array<Canon::Explain::Change>]
      # @param profile [Symbol, String, Hash, nil] the profile used
      # @param algorithm [Symbol, nil] the diff algorithm used
      def initialize(format:, equivalent:, changes:, profile: nil,
                     algorithm: :dom)
        @format = format.to_sym
        @equivalent = equivalent
        @changes = changes.freeze
        @profile = profile
        @algorithm = algorithm || :dom
        @counts = compute_counts
        @text = build_text
      end

      # Whether the compared documents are equivalent under the profile.
      def equivalent?
        @equivalent
      end

      # @return [Hash] the JSON-ready summary shape (Symbol keys)
      def to_h
        {
          format: format.to_s,
          equivalent: equivalent?,
          profile: profile,
          algorithm: algorithm.to_s,
          counts: counts,
          changes: changes.map(&:to_h),
          text: text,
        }
      end

      # The compact JSON rendering of {#to_h}.
      def to_json(*_args)
        Canon::JsonParsing.generate(to_h)
      end

      private

      def compute_counts
        base = {
          total: changes.size,
          normative: changes.count(&:normative?),
          informative: changes.count(&:informative?),
          formatting: changes.count(&:formatting?),
        }
        KIND_ORDER.each_with_object(base) do |kind, counts|
          counts[kind] = changes.count { |change| change.kind == kind }
        end
      end

      def build_text
        lines = [header_sentence]
        changes.each { |change| lines << "- #{change.description}" }
        lines.join("\n")
      end

      def header_sentence
        clause = profile_clause
        if equivalent?
          if changes.empty?
            "The two #{format} documents are equivalent#{clause}."
          else
            "The two #{format} documents are equivalent#{clause}; no " \
              "normative differences. #{counts_sentence}:"
          end
        else
          "The two #{format} documents differ#{clause}: #{counts_sentence}."
        end
      end

      def profile_clause
        return "" if profile.nil?

        " under the #{profile_label} profile"
      end

      def profile_label
        profile.is_a?(Hash) ? "custom" : profile.to_s
      end

      def counts_sentence
        total = changes.size
        return "no recorded differences" if total.zero?

        parts = KIND_ORDER.filter_map do |kind|
          count = counts[kind]
          "#{count} #{kind}" if count.positive?
        end
        noun = total == 1 ? "change" : "changes"
        "#{total} #{noun} (#{parts.join(', ')})"
      end
    end
  end
end
