# frozen_string_literal: true

module Canon
  # Natural-language change explanations over canon's deterministic diff
  # (moxml/canon#485).
  #
  # The explanation layer is strictly derived from canon's diff result:
  # it never changes equivalence, canonical form or digest results, and
  # the default path is fully offline. An optional provider adapter
  # ({Canon::Explain::HttpProvider} or any object with a
  # <tt>#complete(prompt)</tt> method, or a Proc) rewrites the structured
  # change summary as a narrative. Only the structured summary leaves the
  # process — never the documents — and <tt>redact:</tt> masks values
  # before they are sent or printed.
  #
  # @example Deterministic summary (offline)
  #   summary = Canon::Explain.summary('{"a":1}', '{"a":2}', format: :json)
  #   summary.equivalent?        # => false
  #   summary.counts[:changed]   # => 1
  #   summary.changes.first.path # => "a"
  #   summary.changes.first.kind # => :changed
  #   summary.text               # => "The two json documents differ: 1 change (1 changed).\n- ..."
  #
  # @example From an existing comparison result
  #   result = Canon::Comparison.equivalent?(a, b, verbose: true, format: :xml)
  #   summary = Canon::Explain.summary(result)
  #
  # @example Optional provider narrative (opt-in)
  #   text = Canon::Explain.explain(a, b,
  #                                 provider: Canon::Explain::HttpProvider.new(endpoint: url),
  #                                 redact: ["secret-token"])
  module Explain
    autoload :Change, "canon/explain/change"
    autoload :HttpProvider, "canon/explain/http_provider"
    autoload :PathIndex, "canon/explain/path_index"
    autoload :Presence, "canon/explain/presence"
    autoload :Prompt, "canon/explain/prompt"
    autoload :ProviderError, "canon/explain/provider_error"
    autoload :Redactor, "canon/explain/redactor"
    autoload :Summary, "canon/explain/summary"

    class << self
      # The deterministic structured change summary.
      #
      # Accepts two documents (Strings or parsed Hash/Array values, any
      # format canon compares) or a single diff result — a
      # {Canon::Comparison::ComparisonResult} or the verbose differences
      # Array. The summary is built strictly from canon's diff result.
      #
      # @param first [Object] first document, or a diff result
      # @param second [Object, nil] second document (nil for a diff result)
      # @param format [Symbol, String, nil] format hint; auto-detected
      #   when omitted
      # @param profile [Symbol, String, Hash, nil] match profile (preset
      #   name, or a custom profile hash)
      # @param diff_algorithm [Symbol, String, nil] +:dom+ (default) or
      #   +:semantic+
      # @return [Canon::Explain::Summary]
      def summary(first, second = nil, format: nil, profile: nil,
                  diff_algorithm: nil)
        if second.nil?
          return summarize_result(first, format: format, profile: profile)
        end

        result = comparison_result(first, second, format: format, profile: profile, diff_algorithm: diff_algorithm)
        Summary.from_result(
          result,
          format: resolve_format(format, result, first),
          profile: profile,
          documents: [first, second],
        )
      end

      # Explain the changes between two documents: the deterministic
      # offline narrative by default, or the provider's narrative when a
      # provider is given.
      #
      # A {Canon::Explain::Summary} may be passed as +first+ (with no
      # +second+) to narrate an already-built summary.
      #
      # @param first [Object] first document, a diff result, or a Summary
      # @param second [Object, nil] second document
      # @param format [Symbol, String, nil] format hint
      # @param profile [Symbol, String, Hash, nil] match profile
      # @param diff_algorithm [Symbol, String, nil] diff algorithm
      # @param provider [nil, Proc, Hash, Symbol, Object] nil (offline
      #   default), +:http+ / a config Hash / a
      #   {Canon::Explain::HttpProvider} for the built-in HTTP provider, a
      #   Proc taking the prompt, or any object with
      #   <tt>#complete(prompt)</tt>
      # @param redact [Array<String, Regexp>, String, Regexp, nil] values
      #   to mask as <tt>[REDACTED]</tt> in the payload before it is sent
      #   to a provider or returned
      # @return [String]
      # @raise [Canon::Explain::ProviderError] when the provider fails
      def explain(first, second = nil, format: nil, profile: nil,
                  diff_algorithm: nil, provider: nil, redact: [])
        summary = if first.is_a?(Summary) && second.nil?
                    first
                  else
                    summary(first, second, format: format, profile: profile, diff_algorithm: diff_algorithm)
                  end
        narrate(summary, provider: provider, redact: redact)
      end

      # Render a {Canon::Explain::Summary} as text: the deterministic
      # narrative offline, or the provider's narrative when a provider is
      # given.
      #
      # @param summary [Canon::Explain::Summary]
      # @param provider [nil, Proc, Hash, Symbol, Object] see {#explain}
      # @param redact [Array<String, Regexp>, String, Regexp, nil] values
      #   to mask as <tt>[REDACTED]</tt>
      # @return [String]
      # @raise [Canon::Explain::ProviderError] when the provider fails
      def narrate(summary, provider: nil, redact: [])
        patterns = Array(redact)
        payload = if patterns.empty?
                    summary.to_h
                  else
                    Redactor.new(patterns).apply(summary.to_h)
                  end
        return payload[:text] if provider.nil?

        complete(provider, Prompt.build(payload))
      end

      private

      # Build a summary from an existing diff result.
      def summarize_result(result, format:, profile:)
        unless result.is_a?(Canon::Comparison::ComparisonResult) ||
            result.is_a?(Array)
          raise Canon::Error,
                "Explain.summary expects two documents or a diff result " \
                "(Canon::Comparison::ComparisonResult or the verbose " \
                "differences Array)"
        end

        Summary.from_result(result, format: format, profile: profile)
      end

      # Run canon's comparison with the resolved options.
      # rubocop:disable Naming/PredicateMethod -- returns the
      # ComparisonResult (or verbose differences Array), not a Boolean
      def comparison_result(first, second, format:, profile:, diff_algorithm:)
        opts = { verbose: true }
        opts[:format] = format.to_sym if format
        opts[:diff_algorithm] = diff_algorithm.to_sym if diff_algorithm
        apply_profile(opts, profile)
        Canon::Comparison.equivalent?(first, second, opts)
      end
      # rubocop:enable Naming/PredicateMethod

      # Translate the unified +profile:+ option into the match options the
      # comparison pipeline reads for every format (Symbol → match_profile,
      # Hash → match).
      def apply_profile(opts, profile)
        case profile
        when nil then nil
        when Symbol then opts[:match_profile] = profile
        when String then opts[:match_profile] = profile.to_sym
        when Hash then opts[:match] = profile
        else
          raise Canon::Error,
                "Invalid profile type: #{profile.class}. " \
                "Expected Symbol (preset name) or Hash (custom profile)."
        end
      end

      # The format label for the summary: the explicit hint, the comparison
      # result's format, or the detected input format.
      def resolve_format(format, result, first)
        return format.to_sym if format
        if result.is_a?(Canon::Comparison::ComparisonResult)
          return (result.format || :json).to_sym
        end

        detected = Canon::Comparison::FormatDetector.detect(first)
        detected == :ruby_object ? :json : detected
      end

      # Dispatch to the configured provider and validate its result.
      def complete(provider, prompt)
        text = dispatch_provider(provider, prompt)
        unless text.is_a?(String)
          raise ProviderError,
                "explain provider returned #{text.class}, expected String"
        end
        text
      rescue ProviderError
        raise
      rescue StandardError => e
        raise ProviderError,
              "explain provider failed: #{e.class}: #{e.message}"
      end

      def dispatch_provider(provider, prompt)
        case provider
        when :http
          HttpProvider.new.complete(prompt)
        when Hash
          HttpProvider.new(**provider.transform_keys(&:to_sym)).complete(prompt)
        when Proc
          provider.call(prompt)
        when Symbol
          raise ProviderError, "unknown explain provider: #{provider.inspect}"
        else
          provider.complete(prompt)
        end
      end
    end
  end
end
