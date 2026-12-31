# frozen_string_literal: true

module Canon
  module Comparison
    module MatchOptions
      # Opt-in depth rules for comparing text and scalar values.
      #
      # Three match options live here:
      #
      # - +unicode_normalization+: +:none+ (default), +:nfc+, +:nfd+,
      #   +:nfkc+, +:nfkd+. Applied to compared text content (XML/HTML
      #   text nodes) and JSON/YAML string values. Map keys and XML/HTML
      #   attribute values are not normalized.
      # - +numeric_tolerance+: +0+ (default) or a non-negative Numeric
      #   (absolute tolerance) or a Hash with +:absolute+ and/or
      #   +:relative+. When active (any component > 0), numeric-looking
      #   XML/HTML text content and attribute values, and JSON/YAML
      #   numbers, compare numerically instead of by string equality.
      # - +semantic_types+: +true+/+false+ (default +false+). Treats
      #   canonically equivalent scalar representations as equal:
      #   numbers with the same exact mathematical value across
      #   integer/float spellings (+1+ / +1.0+ / +1e0+), and
      #   numeric-looking XML/HTML text.
      #
      # Conservative boundaries: JSON/YAML strings never compare equal
      # to numbers or booleans (+"1"+ vs +1+, +"true"+ vs +true+ stay
      # distinct), XML/HTML text is untyped (+"true"+ vs +"1"+ stay
      # distinct), NaN is never equivalent to anything (including NaN),
      # and +Infinity+ equals only same-sign infinity.
      #
      # These rules are comparison-only: they never alter canonical
      # forms, digests, or serialization.
      module ValueRules
        # Accepted unicode_normalization forms.
        UNICODE_NORMALIZATION_FORMS = %i[none nfc nfd nfkc nfkd].freeze

        DEFAULT_UNICODE_NORMALIZATION = :none
        DEFAULT_NUMERIC_TOLERANCE = 0
        DEFAULT_SEMANTIC_TYPES = false

        # ASCII decimal literal grammar for numeric-looking text.
        #
        # Locale digits (e.g. Arabic-Indic or fullwidth digits) are NOT
        # numeric literals: they compare as strings unless a preceding
        # Unicode normalization (:nfkc/:nfkd) folds them to ASCII.
        NUMERIC_LITERAL = /\A[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+)?\z/

        # Practical bounds guarding Rational construction from hostile
        # inputs. Literals beyond these bounds fall back to string
        # comparison.
        MAX_NUMERIC_LITERAL_LENGTH = 4096
        MAX_NUMERIC_EXPONENT = 1000

        NUMERIC_TYPE_NAMES = %w[integer float].freeze
        TYPED_FORMATS = %i[json yaml].freeze
        TOLERANCE_COMPONENT_KEYS = %i[absolute relative].freeze

        class << self
          # --- option accessors -------------------------------------------

          def unicode_normalization(options)
            value = options && options[:unicode_normalization]
            value || DEFAULT_UNICODE_NORMALIZATION
          end

          def numeric_tolerance(options)
            return DEFAULT_NUMERIC_TOLERANCE unless options&.key?(:numeric_tolerance)

            options[:numeric_tolerance]
          end

          def semantic_types?(options)
            !options.nil? && options[:semantic_types] == true
          end

          # Whether any depth rule could change the comparison outcome.
          def depth_options_active?(options)
            return false unless options

            unicode_normalization(options) != :none ||
              numeric_tolerance_active?(numeric_tolerance(options)) ||
              semantic_types?(options)
          end

          # Whether numeric comparison (tolerance or semantic types) applies.
          def numeric_mode_active?(options)
            numeric_tolerance_active?(numeric_tolerance(options)) ||
              semantic_types?(options)
          end

          # --- validation --------------------------------------------------

          def validate_depth_options!(options)
            return unless options

            if options.key?(:unicode_normalization)
              validate_unicode_normalization!(options[:unicode_normalization])
            end
            if options.key?(:numeric_tolerance)
              validate_numeric_tolerance!(options[:numeric_tolerance])
            end
            if options.key?(:semantic_types)
              validate_semantic_types!(options[:semantic_types])
            end
          end

          def validate_unicode_normalization!(value)
            return if UNICODE_NORMALIZATION_FORMS.include?(value)

            raise Canon::Error,
                  "Invalid unicode_normalization: #{value.inspect}. " \
                  "Valid options: " \
                  "#{UNICODE_NORMALIZATION_FORMS.map { |f| ":#{f}" }.join(', ')}"
          end

          def validate_numeric_tolerance!(value)
            case value
            when Hash
              validate_numeric_tolerance_hash!(value)
            when Numeric
              validate_tolerance_value!(value, :absolute)
            else
              raise Canon::Error,
                    "Invalid numeric_tolerance: #{value.inspect}. " \
                    "Expected a non-negative Numeric or a Hash with " \
                    ":absolute and/or :relative"
            end
          end

          def validate_semantic_types!(value)
            return if [true, false].include?(value)

            raise Canon::Error,
                  "Invalid semantic_types: #{value.inspect}. " \
                  "Expected true or false"
          end

          # --- unicode normalization ---------------------------------------

          def normalize_unicode(text, form)
            return text if form.nil? || form == :none

            text.to_s.unicode_normalize(form)
          end

          # --- numeric tolerance -------------------------------------------

          def numeric_tolerance_active?(tolerance)
            case tolerance
            when Hash
              tolerance.any? do |key, value|
                TOLERANCE_COMPONENT_KEYS.include?(normalize_key(key)) &&
                  positive_finite_number?(value)
              end
            when Numeric
              positive_finite_number?(tolerance)
            else
              false
            end
          end

          # Parse a numeric-looking text into an exact Rational.
          #
          # Returns nil when the text is not an ASCII decimal literal.
          # Leading zeros are accepted ("01" compares equal to "1").
          # Surrounding whitespace is not accepted under strict
          # comparison; +text_content: :normalize+ collapses it first.
          def parse_numeric_literal(text)
            return nil unless text.is_a?(String)
            return nil if text.empty? ||
              text.length > MAX_NUMERIC_LITERAL_LENGTH
            return nil unless NUMERIC_LITERAL.match?(text)

            exponent = text[/[eE]([+-]?\d+)\z/, 1]
            if exponent && exponent.to_i.abs > MAX_NUMERIC_EXPONENT
              return nil
            end

            Rational(text)
          rescue ArgumentError, ZeroDivisionError
            nil
          end

          # Compare two Numeric/Rational values with tolerance.
          #
          # Formula (symmetric): |a - b| <= atol + rtol * max(|a|, |b|)
          #
          # The comparison runs in exact Rational arithmetic so huge
          # integers do not lose precision.
          def numeric_equivalent?(value1, value2, tolerance)
            return false unless numeric_operand?(value1) &&
              numeric_operand?(value2)

            non_finite = non_finite_result(value1, value2)
            return non_finite unless non_finite.nil?

            rational1 = numeric_to_rational(value1)
            rational2 = numeric_to_rational(value2)
            atol, rtol = tolerance_components(tolerance)
            diff = (rational1 - rational2).abs
            return true if diff <= atol
            return false if rtol.zero?

            bound = atol + (rtol * rational_max(rational1.abs, rational2.abs))
            diff <= bound
          end

          # --- text (XML/HTML) equivalence ---------------------------------

          # True when two texts match after the opt-in depth rules
          # (Unicode normalization, numeric tolerance, semantic type
          # numeric equality) are applied on top of the given text
          # behavior.
          def depth_text_match?(text1, text2, match_opts,
                                behavior: :strict, whitespace_type: :strict)
            # :ignore is decided by the dimension behavior itself; the
            # depth rules never reclassify an ignored difference.
            return false if behavior == :ignore
            return false unless depth_options_active?(match_opts)

            form = unicode_normalization(match_opts)
            left = normalize_unicode(text1.to_s, form)
            right = normalize_unicode(text2.to_s, form)

            if behavior == :normalize
              if whitespace_type == :normalize
                left = MatchOptions.normalize_text(left)
                right = MatchOptions.normalize_text(right)
              else
                left = MatchOptions.normalize_text_preserving_type(left)
                right = MatchOptions.normalize_text_preserving_type(right)
              end
            end

            return true if left == right
            return false unless numeric_mode_active?(match_opts)

            numeric_text_equivalent?(left, right, match_opts)
          end

          # Attribute values are compared as text (no Unicode
          # normalization — that rule applies to text content only), with
          # numeric tolerance / semantic numeric equality when active.
          def attribute_values_equivalent?(value1, value2, match_opts)
            return true if value1 == value2
            return false unless numeric_mode_active?(match_opts)

            numeric_text_equivalent?(value1.to_s, value2.to_s, match_opts)
          end

          # --- JSON/YAML DOM scalar equivalence ----------------------------

          # Compare two Ruby scalar values under the depth rules.
          #
          # @return [Symbol, nil] :equivalent, :different, or nil when
          #   the depth rules do not apply (caller keeps its own logic)
          def scalar_equivalence(value1, value2, match_opts)
            return nil unless depth_options_active?(match_opts)

            if value1.is_a?(String) && value2.is_a?(String)
              form = unicode_normalization(match_opts)
              return nil if form == :none

              return normalize_unicode(value1, form) ==
                  normalize_unicode(value2, form) ? :equivalent : :different
            end

            if value1.is_a?(Numeric) && value2.is_a?(Numeric)
              return nil unless numeric_mode_active?(match_opts)

              return numeric_equivalent?(value1, value2,
                                         numeric_tolerance(match_opts)) ? :equivalent : :different
            end

            nil
          end

          # --- semantic tree node equivalence ------------------------------

          # Whether a JSON/YAML typed value pair is equivalent under the
          # depth rules (numeric types cross-compare; string type gets
          # Unicode normalization; other types stay exact).
          def typed_scalar_equivalent?(value1, type1, value2, type2, match_opts)
            return false unless depth_options_active?(match_opts)

            if NUMERIC_TYPE_NAMES.include?(type1) &&
                NUMERIC_TYPE_NAMES.include?(type2)
              return false unless numeric_mode_active?(match_opts)

              number1 = typed_number(value1, type1)
              number2 = typed_number(value2, type2)
              return false if number1.nil? || number2.nil?

              return numeric_equivalent?(number1, number2,
                                         numeric_tolerance(match_opts))
            end

            return false unless type1 == type2
            return value1 == value2 unless type1 == "string"

            form = unicode_normalization(match_opts)
            normalize_unicode(value1, form) == normalize_unicode(value2, form)
          end

          # Whether a tree-node pair's text/value is equivalent under the
          # depth rules. Used by the semantic tree-diff matcher and
          # operation detector after their own text_content handling.
          def tree_value_equivalent?(node1, node2, match_opts, behavior: nil)
            return false unless depth_options_active?(match_opts)

            if typed_format?(match_opts[:format])
              type1 = node1.attributes["type"]
              type2 = node2.attributes["type"]
              return false unless type1 && type2

              typed_scalar_equivalent?(node1.value, type1, node2.value, type2,
                                       match_opts)
            else
              value1 = node1.value
              value2 = node2.value
              return false unless value1.is_a?(String) &&
                value2.is_a?(String)

              mode = behavior || default_text_mode(match_opts)
              depth_text_match?(value1, value2, match_opts,
                                behavior: mode, whitespace_type: :strict)
            end
          end

          # Whether two semantic tree-node attribute hashes are equivalent
          # under the depth rules. For JSON/YAML, an integer/float type
          # change is equivalent when numeric mode is active; for XML/HTML,
          # attribute values compare numerically under numeric mode.
          def tree_attributes_equivalent?(attrs1, attrs2, match_opts)
            return true if attrs1 == attrs2
            return false unless depth_options_active?(match_opts)
            return false unless attrs1.is_a?(Hash) && attrs2.is_a?(Hash)
            return false unless attrs1.keys.sort == attrs2.keys.sort

            if typed_format?(match_opts[:format])
              attrs1.all? do |key, value|
                other = attrs2[key]
                if key == "type"
                  typed_tree_types_equivalent?(value, other, match_opts)
                else
                  value == other
                end
              end
            else
              attrs1.all? do |key, value|
                attribute_values_equivalent?(value.to_s,
                                             attrs2[key].to_s, match_opts)
              end
            end
          end

          def typed_tree_types_equivalent?(type1, type2, match_opts)
            return true if type1 == type2

            numeric_mode_active?(match_opts) &&
              NUMERIC_TYPE_NAMES.include?(type1) &&
              NUMERIC_TYPE_NAMES.include?(type2)
          end

          # True when a JSON/YAML typed value-node pair is a NaN compared
          # under numeric mode. NaN is never equivalent — not even to
          # NaN — so the semantic tree path must not short-circuit on
          # identical string spellings ("NaN" == "NaN").
          def typed_nan_pair?(node1, node2, match_opts)
            return false unless depth_options_active?(match_opts)
            return false unless typed_format?(match_opts[:format])
            return false unless numeric_mode_active?(match_opts)

            type1 = node1.attributes["type"]
            type2 = node2.attributes["type"]
            NUMERIC_TYPE_NAMES.include?(type1) &&
              NUMERIC_TYPE_NAMES.include?(type2) &&
              (node1.value.to_s == "NaN" || node2.value.to_s == "NaN")
          end

          def typed_format?(format)
            TYPED_FORMATS.include?(format)
          end

          private

          def validate_numeric_tolerance_hash!(hash)
            unknown = hash.keys.reject do |key|
              TOLERANCE_COMPONENT_KEYS.include?(normalize_key(key))
            end
            unless unknown.empty?
              raise Canon::Error,
                    "Unknown numeric_tolerance component(s): " \
                    "#{unknown.join(', ')}. " \
                    "Valid components: :absolute, :relative"
            end

            hash.each do |key, value|
              validate_tolerance_value!(value, normalize_key(key))
            end
          end

          def validate_tolerance_value!(value, name)
            return if positive_or_zero_finite_number?(value)

            raise Canon::Error,
                  "Invalid numeric_tolerance #{name}: #{value.inspect}. " \
                  "Expected a finite non-negative Numeric"
          end

          def normalize_key(key)
            key.respond_to?(:to_sym) ? key.to_sym : key
          end

          def positive_finite_number?(value)
            value.is_a?(Numeric) && value.finite? && value.positive?
          end

          def positive_or_zero_finite_number?(value)
            value.is_a?(Numeric) && value.finite? && value >= 0
          end

          def tolerance_components(tolerance)
            case tolerance
            when Hash
              [to_tolerance_rational(component_value(tolerance, :absolute)),
               to_tolerance_rational(component_value(tolerance, :relative))]
            when Numeric
              [to_tolerance_rational(tolerance), Rational(0)]
            else
              [Rational(0), Rational(0)]
            end
          end

          def component_value(hash, key)
            value = hash[key]
            value = hash[key.to_s] if value.nil?
            value || 0
          end

          # Tolerance literals are interpreted as written (decimal intent):
          # `1e-9` is exactly 1/10^9.
          def to_tolerance_rational(value)
            value.is_a?(Float) ? Rational(value.to_s) : value.to_r
          end

          # Operand values keep their exact mathematical value (a Float
          # contributes its exact binary value).
          def numeric_operand?(value)
            value.is_a?(Numeric)
          end

          def numeric_to_rational(value)
            value.to_r
          end

          def rational_max(first, second)
            [first, second].max
          end

          # nil when both operands are finite; true/false for non-finite
          # Float operands.
          def non_finite_result(value1, value2)
            float1 = value1.is_a?(Float) ? value1 : nil
            float2 = value2.is_a?(Float) ? value2 : nil
            non_finite1 = float1 && !float1.finite?
            non_finite2 = float2 && !float2.finite?
            return nil unless non_finite1 || non_finite2

            # NaN is never equivalent to anything, including NaN.
            return false if float1&.nan? || float2&.nan?
            # Infinity is equivalent only to same-sign infinity.
            return false unless non_finite1 && non_finite2

            float1 == float2
          end

          def numeric_text_equivalent?(text1, text2, match_opts)
            number1 = parse_numeric_literal(text1)
            return false if number1.nil?

            number2 = parse_numeric_literal(text2)
            return false if number2.nil?

            numeric_equivalent?(number1, number2,
                                numeric_tolerance(match_opts))
          end

          def default_text_mode(match_opts)
            match_opts[:text_content] == :strict ? :strict : :normalize
          end

          def typed_number(value, type)
            return nil if value.nil?

            string = value.to_s
            return string.to_i if type == "integer"
            return Float::NAN if string == "NaN"
            return Float::INFINITY if string == "Infinity"
            return -Float::INFINITY if string == "-Infinity"

            parse_numeric_literal(string)
          end
        end
      end
    end
  end
end
