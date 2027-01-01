# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Naming/MethodParameterName

require "date"
require "uri"

module Canon
  module Schema
    # Typed value-space comparison for schema-aware diffing.
    #
    # Compares two scalar values under the value space and facets
    # declared by a Schema IR node: decimal/integer/float/double,
    # boolean, date/time/dateTime/duration (with timezone awareness),
    # QName, anyURI, base64Binary/hexBinary, XML Schema list/union,
    # token/normalizedString whitespace, TOML date/time/offset types and
    # YAML native tags. Comparison-only overrides:
    #
    # * numeric tolerance (absolute/relative) — exact Rational
    #   arithmetic, NaN never equivalent;
    # * Unicode normalization (nfc/nfd/nfkc/nfkd) — applied to typed
    #   string values.
    #
    # Values that do not conform to a declared value space fall back to
    # lexical comparison and report +lexical_fallback+ / +valid1+ /
    # +valid2+; the structural layer separately reports schema validity
    # violations. Canonical wire bytes and digests are never touched.
    module ValueComparator
      # Comparison outcome for one scalar pair.
      Result = Struct.new(:equivalent, :typed, :valid1, :valid2,
                          :lexical_fallback, :reason, :before, :after,
                          keyword_init: true) do
        def equivalent?
          equivalent == true
        end

        def typed?
          typed == true
        end

        def lexical_fallback?
          lexical_fallback == true
        end
      end

      # Canonicalized value.
      Canonical = Struct.new(:ok, :kind, :value, :shown, keyword_init: true)

      INTEGER_LEXICAL = /\A[+-]?\d+\z/
      DECIMAL_LEXICAL = /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/
      FLOAT_LEXICAL = /\A[+-]?(?:(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?|INF|NaN)\z/
      BOOLEAN_LEXICAL = /\A(?:true|false|1|0)\z/
      DATE_TIME_LEXICAL = /\A(-?\d{4,})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:\d{2})?\z/
      DATE_LEXICAL = /\A(-?\d{4,})-(\d{2})-(\d{2})(Z|[+-]\d{2}:\d{2})?\z/
      TIME_LEXICAL = /\A(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:\d{2})?\z/
      DURATION_LEXICAL = /\A(-)?P(?:(\d+)Y)?(?:(\d+)M)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?)?\z/
      QNAME_LEXICAL = /\A(?:([A-Za-z_][\w.-]*):)?([A-Za-z_][\w.-]*)\z/
      HEX_LEXICAL = /\A(?:[0-9A-Fa-f]{2})*\z/
      NUMBER_KINDS = %i[integer decimal float double].freeze
      STRING_KINDS = %i[string token normalized_string language name ncname].freeze
      TEMPORAL_KINDS = %i[date_time date time].freeze
      DURATION_KINDS = %i[duration day_time month_day year_month year_month_day].freeze
      WS_RE = /[ \t\r\n]+/
      EPOCH_JD = Date.new(1970, 1, 1).jd
      XML_WS_RE = /[\t\n\r]/

      module_function

      # Compares two scalar values under a schema node's value space.
      #
      # @param value1 [Object] expected-side scalar
      # @param value2 [Object] received-side scalar
      # @param node [Canon::Schema::Node, nil] governing schema node
      # @param tolerance [Numeric, Hash] numeric tolerance (0 disables)
      # @param unicode_normalization [Symbol] :none/:nfc/:nfd/:nfkc/:nfkd
      # @param namespaces [Hash, nil] prefix=>uri map for QName values
      # @param lexical [Boolean] true for XML lexical strings; false for
      #   format-native JSON/YAML/TOML values
      # @return [Result]
      def compare(value1, value2, node: nil, tolerance: 0,
                  unicode_normalization: :none, namespaces: nil,
                  lexical: false)
        form = normalize_form(unicode_normalization)
        return nil_result(value1, value2) if value1.nil? || value2.nil?

        space = space_for(node)
        if space && space.kind != :any
          compare_in_space(value1, value2, space, node, tolerance: tolerance,
                                                        form: form,
                                                        namespaces: namespaces,
                                                        lexical: lexical)
        else
          compare_generic(value1, value2, tolerance: tolerance, form: form)
        end
      end

      # Returns the declared value space for a schema node.
      def space_for(node)
        return nil unless node

        node.value_space || node.datatype&.value_space
      end

      # Canonicalizes a lexical/native value under a value space.
      #
      # @return [Canonical] ok=false when the value does not conform
      def canonicalize(value, space, node: nil, unicode_normalization: :none,
                       namespaces: nil, lexical: false)
        unless space
          return Canonical.new(ok: true, kind: :any, value: value,
                               shown: value.to_s)
        end

        form = normalize_form(unicode_normalization)
        case space.kind
        when :string, :token, :normalized_string, :language, :name, :ncname
          canonical_string(value, space, node, form: form)
        when *NUMBER_KINDS
          canonical_number(value, space, lexical: lexical)
        when :boolean
          canonical_boolean(value, lexical: lexical)
        when :null
          value.nil? ? ok(:null, nil, "nil") : invalid_canonical
        when :date_time, :date, :time
          canonical_temporal(value, space)
        when *DURATION_KINDS
          canonical_duration(value, space)
        when :qname
          canonical_qname(value, namespaces)
        when :any_uri
          canonical_uri(value, form: form)
        when :base64_binary
          canonical_base64(value)
        when :hex_binary
          canonical_hex(value)
        when :list
          canonical_list(value, space, node, form: form,
                                             namespaces: namespaces,
                                             lexical: lexical)
        when :union
          canonical_union(value, space, node, form: form,
                                              namespaces: namespaces,
                                              lexical: lexical)
        else
          Canonical.new(ok: true, kind: :any, value: normalize_string(value, form),
                        shown: value.to_s)
        end
      end

      # Validates lexical value and facets for an XML instance value.
      # Returns an array of [keyword(Symbol), message] pairs.
      def validate_lexical(value, node, namespaces: nil)
        issues = []
        space = space_for(node)
        canonical = nil
        if space && space.kind != :any
          canonical = canonicalize(value, space, node: node,
                                                 namespaces: namespaces,
                                                 lexical: true)
          unless canonical.ok
            issues << [:type,
                       "value #{value.inspect} does not conform to #{space.kind}"]
          end
        end
        check_enumeration(value, canonical, node, issues)
        check_facets(value, canonical, node, issues)
        issues
      end

      # Whether nil is allowed by nillable or nullable schema declarations.
      def nillable?(node)
        return false unless node

        node.nillable?
      end

      def normalize_form(form)
        value = (form || :none).to_sym
        return value if Canon::Comparison::MatchOptions::ValueRules::UNICODE_NORMALIZATION_FORMS.include?(value)

        value
      end

      def nil_result(value1, value2)
        if value1.nil? && value2.nil?
          Result.new(equivalent: true, typed: true, valid1: true,
                     valid2: true, lexical_fallback: false, reason: nil,
                     before: "nil", after: "nil")
        else
          equal = value1.nil? == value2.nil?
          Result.new(equivalent: equal, typed: true, valid1: true,
                     valid2: true, lexical_fallback: false,
                     reason: "nil differs from non-nil typed value",
                     before: value1_display(value1),
                     after: value1_display(value2))
        end
      end

      def value1_display(value)
        value.nil? ? "nil" : value.to_s
      end

      # --- space comparison ---------------------------------------------------

      def compare_in_space(value1, value2, space, node, tolerance:, form:,
                           namespaces:, lexical:)
        c1 = canonicalize(value1, space, node: node,
                                         unicode_normalization: form,
                                         namespaces: namespaces,
                                         lexical: lexical)
        c2 = canonicalize(value2, space, node: node,
                                         unicode_normalization: form,
                                         namespaces: namespaces,
                                         lexical: lexical)
        if c1.ok && c2.ok
          eq, reason = typed_equal(c1, c2, tolerance)
          return Result.new(equivalent: eq, typed: true, valid1: true,
                            valid2: true, lexical_fallback: false,
                            reason: reason,
                            before: c1.shown, after: c2.shown)
        end

        # Lexical fallback for schema-invalid values.
        lexical_equal?(value1, value2, form)
        Result.new(
          equivalent: lexical_equal?(value1, value2, form),
          typed: true, valid1: c1.ok, valid2: c2.ok,
          lexical_fallback: true,
          reason: "value does not conform to declared #{space.kind} " \
                  "value space; lexical fallback",
          before: value1_display(value1), after: value1_display(value2)
        )
      end

      def compare_generic(value1, value2, tolerance:, form:)
        if value1.is_a?(Numeric) && value2.is_a?(Numeric)
          eq = numeric_equivalent?(value1, value2, tolerance)
          return Result.new(equivalent: eq, typed: false, valid1: true,
                            valid2: true, lexical_fallback: false,
                            reason: eq ? nil : "numeric values differ",
                            before: numeric_display(value1),
                            after: numeric_display(value2))
        end
        if temporal_object?(value1) && temporal_object?(value2)
          c1 = canonical_temporal_object(value1)
          c2 = canonical_temporal_object(value2)
          eq, reason = typed_equal(c1, c2, tolerance)
          return Result.new(equivalent: eq, typed: true, valid1: c1.ok,
                            valid2: c2.ok, lexical_fallback: false,
                            reason: reason, before: c1.shown,
                            after: c2.shown)
        end
        if value1.is_a?(String) && value2.is_a?(String)
          eq = normalize_string(value1, form) == normalize_string(value2, form)
          return Result.new(equivalent: eq, typed: false, valid1: true,
                            valid2: true, lexical_fallback: false,
                            reason: eq ? nil : "string values differ",
                            before: value1, after: value2)
        end
        eq = value1 == value2
        Result.new(equivalent: eq, typed: false, valid1: true,
                   valid2: true, lexical_fallback: false,
                   reason: eq ? nil : "values differ (#{value1.class} vs #{value2.class})",
                   before: value1_display(value1),
                   after: value1_display(value2))
      end

      def typed_equal(first, second, tolerance)
        if timezone_mismatch_kinds?(first.kind, second.kind)
          return [false, "timezone awareness differs (#{first.kind} vs #{second.kind})"]
        end
        return [false, "value kinds differ (#{first.kind} vs #{second.kind})"] if first.kind != second.kind
        return [false, "NaN is never equivalent to any value"] if
          (first.value.respond_to?(:nan?) && first.value.nan?) ||
            (second.value.respond_to?(:nan?) && second.value.nan?)

        case first.kind
        when :number
          [numeric_equivalent?(first.value, second.value, tolerance),
           "numeric values differ"]
        when :date_time_instant, :time_instant
          [first.value == second.value, "temporal instants differ"]
        when :date_time_local, :date_local, :time_local
          [first.value == second.value, "local temporal values differ"]
        when :temporal_mixed
          [false, "timezone awareness differs"]
        when :duration
          [first.value == second.value, "durations differ"]
        else
          [first.value == second.value, "typed values differ"]
        end
      end

      def timezone_mismatch_kinds?(first, second)
        local = %i[date_time_local date_local time_local]
        instant = %i[date_time_instant time_instant]
        (local.include?(first) && instant.include?(second)) ||
          (instant.include?(first) && local.include?(second))
      end

      # --- canonicalizers -----------------------------------------------------

      def canonical_string(value, space, node, form:)
        return invalid_canonical unless value.is_a?(String)

        text = value
        text = apply_whitespace_facet(text, space, node)
        Canonical.new(ok: true, kind: :string,
                      value: normalize_string(text, form), shown: text)
      end

      def apply_whitespace_facet(text, space, node)
        rule = facet(node, :whiteSpace) ||
          (space.kind == :token || %i[language name ncname].include?(space.kind) ? :collapse : nil) ||
          (space.kind == :normalized_string ? :replace : nil)
        case rule
        when :collapse then text.gsub(WS_RE, " ").strip
        when :replace then text.gsub(XML_WS_RE, " ")
        else text
        end
      end

      def canonical_number(value, space, lexical:)
        number = number_operand(value, space, lexical: lexical)
        return invalid_canonical if number.nil?

        if number.is_a?(Float) && (number.nan? || number.infinite?) && (number.nan? || number.infinite?)
          return Canonical.new(ok: true, kind: :number,
                               value: number, shown: number.to_s)
        end
        display = value.is_a?(Float) && value.nan? ? "NaN" : value.to_s
        Canonical.new(ok: true, kind: :number, value: number.to_r,
                      shown: display)
      end

      def number_operand(value, space, lexical:)
        if value.is_a?(Float)
          return value if value.nan? || value.infinite?

          return value.to_r
        end
        return value.to_r if value.is_a?(Numeric)
        return nil unless value.is_a?(String)

        return nil unless lexical

        parse_lexical_number(value.strip, space.kind)
      end

      def parse_lexical_number(text, kind)
        return nil if text.empty?

        case kind
        when :integer
          return nil unless INTEGER_LEXICAL.match?(text)

          Rational(text)
        when :decimal
          return nil unless DECIMAL_LEXICAL.match?(text)

          Rational(text)
        when :float, :double
          return Float::INFINITY if %w[INF +INF].include?(text)
          return -Float::INFINITY if text == "-INF"
          return Float::NAN if text == "NaN"
          return nil unless FLOAT_LEXICAL.match?(text)

          Rational(text)
        end
      rescue ArgumentError, ZeroDivisionError
        nil
      end

      def canonical_boolean(value, lexical:)
        if value.is_a?(TrueClass) || value.is_a?(FalseClass)
          return Canonical.new(ok: true, kind: :boolean, value: value,
                               shown: value.to_s)
        end
        return invalid_canonical unless lexical && value.is_a?(String)

        text = value.strip
        return invalid_canonical unless BOOLEAN_LEXICAL.match?(text)

        bool = ["true", "1"].include?(text)
        Canonical.new(ok: true, kind: :boolean, value: bool, shown: text)
      end

      def canonical_temporal(value, space)
        return canonical_temporal_object(value) if temporal_object?(value)
        return invalid_canonical unless value.is_a?(String)

        text = value.strip
        if (match = DATE_TIME_LEXICAL.match(text))
          build_temporal(match, :date_time, text, space)
        elsif (match = DATE_LEXICAL.match(text))
          build_date_temporal(match, text, space)
        elsif (match = TIME_LEXICAL.match(text))
          build_time_temporal(match, text, space)
        else
          invalid_canonical
        end
      end

      def build_temporal(match, kind, text, space)
        year = match[1].to_i
        month = match[2].to_i
        day = match[3].to_i
        hour = match[4].to_i
        min = match[5].to_i
        sec = match[6].to_i
        fraction = Rational(match[7].to_i, 10**match[7].length) if match[7]
        zone = match[8]
        return invalid_canonical unless timezone_allowed?(zone, space)
        return invalid_canonical unless valid_date?(year, month, day) &&
          hour <= 24 && min <= 59 && sec <= 60
        return invalid_canonical if hour == 24 && (min.positive? || sec.positive? ||
                                                   fraction&.positive?)

        seconds = (hour * 3600) + (min * 60) + sec + (fraction || 0)
        temporal_result(kind, year, month, day, seconds, zone, text)
      rescue ArgumentError
        invalid_canonical
      end

      def build_date_temporal(match, text, space)
        year = match[1].to_i
        month = match[2].to_i
        day = match[3].to_i
        zone = match[4]
        return invalid_canonical unless timezone_allowed?(zone, space)
        return invalid_canonical unless valid_date?(year, month, day)

        temporal_result(:date, year, month, day, 0, zone, text)
      rescue ArgumentError
        invalid_canonical
      end

      def build_time_temporal(match, text, space)
        hour = match[1].to_i
        min = match[2].to_i
        sec = match[3].to_i
        fraction = Rational(match[4].to_i, 10**match[4].length) if match[4]
        zone = match[5]
        return invalid_canonical unless timezone_allowed?(zone, space)
        return invalid_canonical unless hour <= 24 && min <= 59 &&
          sec <= 60 && !(hour == 24 && (min.positive? || sec.positive? ||
                                        (fraction && fraction.positive?)))

        seconds = (hour * 3600) + (min * 60) + sec + (fraction || 0)
        temporal_result(:time, 0, 0, 0, seconds, zone, text)
      rescue ArgumentError
        invalid_canonical
      end

      def temporal_result(kind, year, month, day, seconds, zone, text)
        offset = parse_offset(zone)
        return invalid_canonical if offset == :invalid

        base = if kind == :time
                 seconds
               else
                 ((Date.new(year, month, day).jd - EPOCH_JD) * 86_400) + seconds
               end
        if offset.nil?
          local = case kind
                  when :time then seconds
                  when :date then [year, month, day]
                  else [year, month, day, seconds]
                  end
          return Canonical.new(ok: true,
                               kind: local_kind(kind), value: local,
                               shown: text)
        end
        instant = base - offset
        Canonical.new(ok: true, kind: instant_kind(kind), value: instant,
                      shown: text)
      rescue ArgumentError
        invalid_canonical
      end

      def timezone_allowed?(zone, space)
        requirement = space&.timezone
        return true if requirement.nil? || requirement == :optional
        return zone.nil? || zone.empty? if requirement == :prohibited

        !(zone.nil? || zone.empty?)
      end

      def parse_offset(zone)
        return nil if zone.nil? || zone.empty?
        return 0 if zone == "Z"

        match = /\A([+-])(\d{2}):(\d{2})\z/.match(zone)
        return :invalid unless match

        hours = match[2].to_i
        minutes = match[3].to_i
        return :invalid if hours > 14 || minutes > 59 ||
          (hours == 14 && minutes.positive?)

        total = (hours * 3600) + (minutes * 60)
        match[1] == "-" ? -total : total
      end

      def local_kind(kind)
        { date_time: :date_time_local, date: :date_local,
          time: :time_local }.fetch(kind)
      end

      def instant_kind(kind)
        { date_time: :date_time_instant, date: :date_time_instant,
          time: :time_instant }.fetch(kind)
      end

      def valid_date?(year, month, day)
        Date.valid_date?(year, month, day)
      end

      def temporal_object?(value)
        value.is_a?(Date) || value.is_a?(Time) ||
          (defined?(Canon::Toml::Datetime) && value.is_a?(Canon::Toml::Datetime))
      end

      def canonical_temporal_object(value)
        if defined?(Canon::Toml::Datetime) && value.is_a?(Canon::Toml::Datetime)
          return canonical_toml_datetime(value)
        end

        if value.is_a?(DateTime)
          seconds = (value.hour * 3600) + (value.minute * 60) + value.second +
            value.sec_fraction
          offset = (value.offset * 86_400).to_i
          base = ((value.jd - EPOCH_JD) * 86_400) + seconds - offset
          return Canonical.new(ok: true, kind: :date_time_instant,
                               value: base.to_r, shown: value.to_s)
        end
        if value.is_a?(Date)
          return Canonical.new(ok: true, kind: :date_local,
                               value: [value.year, value.month, value.day],
                               shown: value.to_s)
        end
        if value.is_a?(Time)
          return Canonical.new(ok: true, kind: :date_time_instant,
                               value: value.to_r, shown: value.to_s)
        end

        invalid_canonical
      end

      def canonical_toml_datetime(value)
        case value.kind
        when :date
          Canonical.new(ok: true, kind: :date_local,
                        value: [value.year, value.month, value.day],
                        shown: value.to_s)
        when :time
          seconds = (value.hour * 3600) + (value.minute * 60) +
            value.second + Rational(value.nanosecond, 1_000_000_000)
          Canonical.new(ok: true, kind: :time_local, value: seconds,
                        shown: value.to_s)
        when :offset
          temporal_result(:date_time, value.year, value.month, value.day,
                          (value.hour * 3600) + (value.minute * 60) +
                          value.second + Rational(value.nanosecond, 1_000_000_000),
                          format_offset(value.offset_seconds), value.to_s)
        when :local
          temporal_result(:date_time, value.year, value.month, value.day,
                          (value.hour * 3600) + (value.minute * 60) +
                          value.second + Rational(value.nanosecond, 1_000_000_000),
                          nil, value.to_s)
        else
          invalid_canonical
        end
      rescue ArgumentError
        invalid_canonical
      end

      def format_offset(seconds)
        return "Z" if seconds.zero?

        sign = seconds.negative? ? "-" : "+"
        magnitude = seconds.abs
        format("%<sign>s%<h>02d:%<m>02d", sign: sign,
                                          h: magnitude / 3600,
                                          m: (magnitude % 3600) / 60)
      end

      def canonical_duration(value, space)
        return invalid_canonical unless value.is_a?(String)

        text = value.strip
        return invalid_canonical unless DURATION_LEXICAL.match?(text)

        match = DURATION_LEXICAL.match(text)
        parts = match.captures[1..].map { |item| item.nil? ? 0 : item }
        years, months, days, hours, minutes, seconds = parts
        return invalid_canonical if years.to_i.positive? && space.kind == :day_time
        return invalid_canonical if days.to_i.positive? && space.kind == :year_month

        sign = match[1] == "-" ? -1 : 1
        month_total = sign * ((years.to_i * 12) + months.to_i)
        second_total = sign * ((days.to_i * 86_400) + (hours.to_i * 3600) +
          (minutes.to_i * 60) + Rational(seconds))
        Canonical.new(ok: true, kind: :duration,
                      value: [month_total, second_total], shown: text)
      rescue ArgumentError
        invalid_canonical
      end

      def canonical_qname(value, namespaces)
        return invalid_canonical unless value.is_a?(String)

        text = value.strip
        match = QNAME_LEXICAL.match(text)
        return invalid_canonical unless match

        prefix = match[1].to_s
        local = match[2]
        unless namespaces
          return Canonical.new(ok: true, kind: :qname, value: text,
                               shown: text)
        end

        uri = if prefix.empty?
                namespaces[""] || namespaces[nil] || ""
              else
                namespaces[prefix]
              end
        return invalid_canonical if uri.nil?

        Canonical.new(ok: true, kind: :qname, value: "{#{uri}}#{local}",
                      shown: text)
      end

      def canonical_uri(value, form:)
        return invalid_canonical unless value.is_a?(String)

        text = value.strip.gsub(XML_WS_RE, " ")
        if text.empty?
          return Canonical.new(ok: true, kind: :any_uri, value: text,
                               shown: text)
        end

        uri = URI.parse(text)
        normalized = normalize_uri(uri)
        Canonical.new(ok: true, kind: :any_uri,
                      value: normalize_string(normalized, form),
                      shown: text)
      rescue URI::InvalidURIError
        invalid_canonical
      end

      def normalize_uri(uri)
        scheme = uri.scheme&.downcase
        return uri.to_s unless scheme && uri.host

        host = uri.host.downcase
        port = uri.port
        default_port = (scheme == "http" && port == 80) ||
          (scheme == "https" && port == 443)
        authority = default_port ? host : "#{host}:#{port}"
        path = uri.path.to_s.empty? ? "" : percent_normalize(uri.path)
        query = uri.query ? "?#{percent_normalize(uri.query)}" : ""
        fragment = uri.fragment ? "##{percent_normalize(uri.fragment)}" : ""
        "#{scheme}://#{authority}#{path}#{query}#{fragment}"
      end

      def percent_normalize(text)
        text.gsub(/%[0-9a-fA-F]{2}/, &:upcase)
      end

      def canonical_base64(value)
        return invalid_canonical unless value.is_a?(String)

        compact = value.gsub(/\s+/, "")
        if compact.empty?
          return Canonical.new(ok: true, kind: :base64, value: "".b,
                               shown: value)
        end
        return invalid_canonical unless /\A[A-Za-z0-9+\/]*={0,2}\z/.match?(compact) &&
          (compact.length % 4).zero?

        bytes = compact.unpack1("m0")
        Canonical.new(ok: true, kind: :base64, value: bytes,
                      shown: compact)
      rescue ArgumentError
        invalid_canonical
      end

      def canonical_hex(value)
        return invalid_canonical unless value.is_a?(String)

        text = value.gsub(/\s+/, "")
        return invalid_canonical unless HEX_LEXICAL.match?(text)

        Canonical.new(ok: true, kind: :hex, value: text.downcase,
                      shown: text)
      end

      def canonical_list(value, space, node, form:, namespaces:, lexical:)
        items = space.items
        items = [ValueSpace.new(kind: :token)] if items.empty?
        raw_items = case value
                    when Array then value
                    when String
                      stripped = value.strip
                      stripped.empty? ? [] : stripped.split(WS_RE)
                    else return invalid_canonical
                    end
        canonical_items = raw_items.each_with_index.map do |item, index|
          member = items[[index, items.length - 1].min]
          canonicalize(item, member, node: node,
                                     unicode_normalization: form,
                                     namespaces: namespaces,
                                     lexical: lexical)
        end
        return invalid_canonical if canonical_items.any? { |item| !item.ok }

        Canonical.new(ok: true, kind: :list,
                      value: canonical_items.map(&:value),
                      shown: raw_items.join(" "))
      end

      def canonical_union(value, space, node, form:, namespaces:, lexical:)
        space.items.each do |member|
          canonical = canonicalize(value, member, node: node,
                                                  unicode_normalization: form,
                                                  namespaces: namespaces,
                                                  lexical: lexical)
          next unless canonical.ok

          return Canonical.new(ok: true, kind: [:union, member.kind],
                               value: canonical.value,
                               shown: canonical.shown)
        end
        invalid_canonical
      end

      # --- facets -------------------------------------------------------------

      def facet(node, key)
        return nil unless node

        node.facets[key] || node.datatype&.facets&.fetch(key, nil)
      end

      def check_enumeration(value, canonical, node, issues)
        allowed = node&.enum || facet(node, :enumeration)
        return unless allowed.is_a?(Array) && !allowed.empty?

        return if allowed.any? do |entry|
          entry.to_s == value.to_s ||
            (canonical&.ok && canonical.shown.to_s == entry.to_s)
        end

        issues << [:enum, "value #{value.inspect} is not in the enumeration"]
      end

      def check_facets(value, canonical, node, issues)
        return unless node

        facets = node.facets.merge(node.datatype&.facets || {})
        check_numeric_facets(canonical, facets, issues)
        check_length_facets(value, canonical, facets, issues)
        check_pattern_facets(value, facets, issues)
      end

      def check_numeric_facets(canonical, facets, issues)
        return unless canonical&.ok && canonical.kind == :number &&
          canonical.value.is_a?(Rational)

        number = canonical.value
        bounds = {
          minimum: [:>=, "minimum"], minInclusive: [:>=, "minInclusive"],
          maximum: [:<=, "maximum"], maxInclusive: [:<=, "maxInclusive"],
          exclusiveMinimum: [:>, "exclusiveMinimum"],
          minExclusive: [:>, "minExclusive"],
          exclusiveMaximum: [:<, "exclusiveMaximum"],
          maxExclusive: [:<, "maxExclusive"]
        }
        bounds.each do |key, (operator, label)|
          limit = facets[key]
          next unless limit.is_a?(Numeric)

          limit_r = limit.to_r
          passed = case operator
                   when :>= then number >= limit_r
                   when :<= then number <= limit_r
                   when :>  then number > limit_r
                   when :<  then number < limit_r
                   end
          next if passed

          issues << [key, "value #{canonical.shown} fails #{label} #{limit}"]
        end
        check_digit_facets(canonical, facets, issues)
      end

      def check_digit_facets(canonical, facets, issues)
        text = canonical.shown.to_s
        digits = text.sub(/\A[+-]/, "").delete(".").sub(/\A0+/, "")
        total = digits.empty? ? 1 : digits.length
        fraction = text.include?(".") ? text.split(".", 2).last.length : 0
        if facets[:totalDigits] && total > facets[:totalDigits]
          issues << [:totalDigits,
                     "value has #{total} digits, maximum #{facets[:totalDigits]}"]
        end
        if facets[:fractionDigits] && fraction > facets[:fractionDigits]
          issues << [:fractionDigits,
                     "value has #{fraction} fractional digits, maximum " \
                     "#{facets[:fractionDigits]}"]
        end
      end

      def check_length_facets(value, canonical, facets, issues)
        length = if canonical&.ok && canonical.kind == :list
                   canonical.value.length
                 elsif canonical&.ok && canonical.kind == :string
                   canonical.value.length
                 elsif value.is_a?(String)
                   value.length
                 end
        return unless length

        if facets[:length] && length != facets[:length]
          issues << [:length, "length #{length} is not #{facets[:length]}"]
        end
        if facets[:minLength] && length < facets[:minLength]
          issues << [:minLength,
                     "length #{length} is below #{facets[:minLength]}"]
        end
        return unless facets[:maxLength] && length > facets[:maxLength]

        issues << [:maxLength,
                   "length #{length} exceeds #{facets[:maxLength]}"]
      end

      def check_pattern_facets(value, facets, issues)
        patterns = Array(facets[:pattern]).compact
        return if patterns.empty? || !value.is_a?(String)

        patterns.each do |pattern|
          next if Regexp.new(pattern.to_s).match?(value)

          issues << [:pattern, "value does not match pattern #{pattern}"]
        rescue RegexpError
          issues << [:pattern, "invalid pattern #{pattern}"]
        end
      end

      # --- helpers ------------------------------------------------------------

      def numeric_equivalent?(value1, value2, tolerance)
        return true if tolerance.is_a?(Numeric) && tolerance.zero? && value1 == value2

        Canon::Comparison::MatchOptions::ValueRules.numeric_equivalent?(
          value1, value2, tolerance
        )
      end

      def normalize_string(text, form)
        return text if form.nil? || form == :none
        return text unless text.is_a?(String)

        text.unicode_normalize(form)
      end

      def lexical_equal?(value1, value2, form)
        text1 = value1.to_s
        text2 = value2.to_s
        normalize_string(text1, form) == normalize_string(text2, form)
      end

      def numeric_display(value)
        value.is_a?(Float) && value.nan? ? "NaN" : value.to_s
      end

      def number_display(number)
        return number.to_s if number.is_a?(Float)

        number.to_s
      end

      def ok(kind, value, display)
        Canonical.new(ok: true, kind: kind, value: value, shown: display)
      end

      def invalid_canonical
        Canonical.new(ok: false, kind: :invalid, value: nil, shown: nil)
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Naming/MethodParameterName
