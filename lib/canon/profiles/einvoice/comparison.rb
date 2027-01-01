# frozen_string_literal: true

module Canon
  module Profiles
    module Einvoice
      # One field-level change between two invoice facets: the field
      # name and the before/after values (raw extracted strings, or
      # arrays for `notes`, or strings for party `role` changes).
      class FieldChange
        # @return [Symbol] facet field name
        attr_reader :field
        # @return [Object] value in the first invoice
        attr_reader :before
        # @return [Object] value in the second invoice
        attr_reader :after

        def initialize(field, before, after)
          @field = field.to_sym
          @before = before
          @after = after
        end

        # @return [Hash] `{ field:, before:, after: }`
        def to_h
          { field: @field, before: @before, after: @after }
        end

        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(FieldChange) && other.field == @field &&
            other.before == @before && other.after == @after
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, @field, @before, @after].hash
        end
      end

      # A line-item snapshot: its alignment key (the line ID, with a
      # `#2` suffix for duplicate IDs) and every extracted line field.
      class Line
        # @return [String] alignment key (line ID)
        attr_reader :id
        # @return [Hash{Symbol => String, nil}] line fields
        attr_reader :fields

        def initialize(id, fields)
          @id = id
          @fields = fields.dup
        end

        # Reads a line field.
        def [](field)
          @fields[field.to_sym]
        end

        # @return [Hash] `{ id:, fields: { ... } }`
        def to_h
          { id: @id, fields: @fields.dup }
        end

        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(Line) && other.id == @id && other.fields == @fields
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, @id, @fields].hash
        end
      end

      # A changed line item: the alignment key and the ordered
      # field-level changes.
      class LineChange
        # @return [String] alignment key (line ID)
        attr_reader :id
        # @return [Array<FieldChange>] field changes in LINE_FIELDS order
        attr_reader :changes

        def initialize(id, changes)
          @id = id
          @changes = changes
        end

        # @return [Hash] `{ id:, changes: [{ field:, before:, after: }] }`
        def to_h
          { id: @id, changes: @changes.map(&:to_h) }
        end

        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(LineChange) && other.id == @id &&
            other.changes == @changes
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, @id, @changes].hash
        end
      end

      # A changed supplier or customer party: the aligned role, the
      # party's identity (endpoint ID, falling back to name) and the
      # ordered field changes. When the supplier and customer were
      # swapped between the two invoices, the roles are aligned by
      # identity and the first change is `field: :role`.
      class PartyChange
        # @return [Symbol] the party role in the first invoice
        attr_reader :role
        # @return [String, nil] endpoint ID or name identifying the party
        attr_reader :party_id
        # @return [Array<FieldChange>] field changes
        attr_reader :changes

        def initialize(role, party_id, changes)
          @role = role
          @party_id = party_id
          @changes = changes
        end

        # @return [Hash] `{ role:, party_id:, changes: [...] }`
        def to_h
          { role: @role, party_id: @party_id,
            changes: @changes.map(&:to_h) }
        end

        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(PartyChange) && other.role == @role &&
            other.party_id == @party_id && other.changes == @changes
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, @role, @party_id, @changes].hash
        end
      end

      # One flat, structured difference over a {DiffResult}. Field
      # changes carry `facet`, `kind: :changed`, `key`, `field`,
      # `before` and `after`; line additions/removals carry `facet:
      # :line`, `kind: :added`/`:removed`, `key` and the `line`
      # snapshot.
      class Difference
        # @return [Symbol] :header, :party, :line or :totals
        attr_reader :facet
        # @return [Symbol] :changed, :added or :removed
        attr_reader :kind
        # @return [Symbol, String, nil] party role or line key
        attr_reader :key
        # @return [Symbol, nil] changed field name
        attr_reader :field
        # @return [Object] before value
        attr_reader :before
        # @return [Object] after value
        attr_reader :after
        # @return [Line, nil] line snapshot for added/removed lines
        attr_reader :line

        def initialize(facet:, kind:, key: nil, field: nil, before: nil,
                       after: nil, line: nil)
          @facet = facet
          @kind = kind
          @key = key
          @field = field
          @before = before
          @after = after
          @line = line
        end

        # Human-readable one-line explanation.
        def message
          return "line #{@key} #{@kind}" if %i[added removed].include?(@kind)

          scope = case @facet
                  when :header then "header"
                  when :party then "party #{@key}"
                  when :line then "line #{@key}"
                  when :totals then "totals"
                  else @facet.to_s
                  end
          "#{scope} #{@field} changed from #{@before.inspect} " \
            "to #{@after.inspect}"
        end

        # Converts this difference into a Canon::Policy::Change suitable
        # for policy classification (path, kind, before/after and
        # facet/key/field context).
        #
        # @return [Canon::Policy::Change]
        def to_policy_change
          Canon::Policy::Change.new(
            path: policy_path,
            kind: policy_kind,
            before: @before,
            after: @after,
            context: {
              facet: @facet,
              key: @key,
              field: @field,
              line: @line&.to_h,
            },
          )
        end

        # @return [Hash] structured representation
        def to_h
          if @line
            { facet: @facet, kind: @kind, key: @key, line: @line.to_h }
          else
            { facet: @facet, kind: @kind, key: @key, field: @field,
              before: @before, after: @after }
          end
        end

        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(Difference) && other.facet == @facet &&
            other.kind == @kind && other.key == @key &&
            other.field == @field && other.before == @before &&
            other.after == @after && other.line == @line
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, @facet, @kind, @key, @field, @before, @after,
           @line].hash
        end

        private

        def policy_path
          case @facet
          when :header then "header/#{@field}"
          when :party then "party/#{@key}/#{@field}"
          when :line
            @field ? "line/#{@key}/#{@field}" : "line/#{@key}"
          when :totals then "totals/#{@field}"
          else "#{@facet}/#{@field || @key}"
          end
        end

        def policy_kind
          if @facet == :line && %i[added removed].include?(@kind)
            @kind
          else
            :changed
          end
        end
      end

      # A Difference paired with its policy classification.
      class ClassifiedDifference
        # @return [Difference] the underlying difference
        attr_reader :difference
        # @return [Canon::Policy::ChangeClassification] classification
        attr_reader :classification

        def initialize(difference, classification)
          @difference = difference
          @classification = classification
        end

        # @return [Hash] `{ difference: ..., classification: ... }`
        def to_h
          {
            difference: @difference.to_h,
            classification: @classification.to_h,
          }
        end

        def ==(other)
          other.is_a?(ClassifiedDifference) &&
            other.difference == @difference &&
            other.classification == @classification
        end
        alias eql? ==

        def hash
          [self.class, @difference, @classification].hash
        end
      end

      # The structured result of a faceted invoice comparison.
      #
      # Header and totals changes are {FieldChange} arrays; party
      # changes are {PartyChange} arrays; lines are keyed by line ID:
      # `lines_added` and `lines_removed` hold {Line} snapshots and
      # `lines_changed` holds {LineChange} entries. `equivalent?` is true
      # when every collection is empty. {differences} flattens the result
      # into {Difference} entries in the deterministic order header,
      # parties, lines added, lines removed, lines changed, totals.
      class DiffResult
        # @return [Symbol] the compared concrete profile
        attr_reader :profile
        # @return [Rational] the monetary tolerance used (exact decimal)
        attr_reader :tolerance
        # @return [Array<FieldChange>] header changes
        attr_reader :header_changes
        # @return [Array<PartyChange>] party changes
        attr_reader :party_changes
        # @return [Array<Line>] lines present only in the second invoice
        attr_reader :lines_added
        # @return [Array<Line>] lines present only in the first invoice
        attr_reader :lines_removed
        # @return [Array<LineChange>] lines present in both, changed
        attr_reader :lines_changed
        # @return [Array<FieldChange>] total changes
        attr_reader :totals_changes

        def initialize(profile:, tolerance:, header_changes:, party_changes:,
                       lines_added:, lines_removed:, lines_changed:,
                       totals_changes:)
          @profile = profile
          @tolerance = tolerance
          @header_changes = header_changes
          @party_changes = party_changes
          @lines_added = lines_added
          @lines_removed = lines_removed
          @lines_changed = lines_changed
          @totals_changes = totals_changes
        end

        # @return [Boolean] true when no difference remains
        def equivalent?
          @header_changes.empty? && @party_changes.empty? &&
            @lines_added.empty? && @lines_removed.empty? &&
            @lines_changed.empty? && @totals_changes.empty?
        end

        # @return [Array<Difference>] flat structured differences
        def differences
          items = @header_changes.map { |change| header_difference(change) }
          @party_changes.each do |party|
            items.concat(
              party.changes.map { |change| party_difference(party, change) },
            )
          end
          items.concat(@lines_added.map { |line| line_difference(line, :added) })
          items.concat(
            @lines_removed.map { |line| line_difference(line, :removed) },
          )
          @lines_changed.each do |line_change|
            items.concat(
              line_change.changes.map do |change|
                changed_line_difference(line_change, change)
              end,
            )
          end
          items.concat(
            @totals_changes.map { |change| totals_difference(change) },
          )
          items
        end

        # @param policy [Canon::Policy, Symbol, String, nil] policy used
        #   to classify each difference (default `:einvoice`)
        # @return [Array<ClassifiedDifference>] differences with policy
        #   classifications
        def classified_differences(policy: nil)
          active = Einvoice.resolve_policy(policy)
          differences.map do |difference|
            ClassifiedDifference.new(
              difference, Einvoice.classify(difference, policy: active)
            )
          end
        end

        # The tolerance rendered as an exact decimal string ("0", "0.01").
        def tolerance_string
          Comparison.decimal_string(@tolerance)
        end

        # @return [Hash] symbol-keyed structured report, JSON-ready
        def to_h
          {
            profile: @profile,
            tolerance: tolerance_string,
            equivalent: equivalent?,
            header: @header_changes.map(&:to_h),
            parties: @party_changes.map(&:to_h),
            lines: {
              added: @lines_added.map(&:to_h),
              removed: @lines_removed.map(&:to_h),
              changed: @lines_changed.map(&:to_h),
            },
            totals: @totals_changes.map(&:to_h),
          }
        end

        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(DiffResult) && other.profile == @profile &&
            other.tolerance == @tolerance &&
            other.header_changes == @header_changes &&
            other.party_changes == @party_changes &&
            other.lines_added == @lines_added &&
            other.lines_removed == @lines_removed &&
            other.lines_changed == @lines_changed &&
            other.totals_changes == @totals_changes
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, @profile, @tolerance, @header_changes,
           @party_changes, @lines_added, @lines_removed, @lines_changed,
           @totals_changes].hash
        end

        private

        def header_difference(change)
          Difference.new(facet: :header, kind: :changed,
                         field: change.field, before: change.before,
                         after: change.after)
        end

        def party_difference(party, change)
          Difference.new(facet: :party, kind: :changed, key: party.role,
                         field: change.field, before: change.before,
                         after: change.after)
        end

        def line_difference(line, kind)
          Difference.new(facet: :line, kind: kind, key: line.id, line: line)
        end

        def changed_line_difference(line_change, change)
          Difference.new(facet: :line, kind: :changed, key: line_change.id,
                         field: change.field, before: change.before,
                         after: change.after)
        end

        def totals_difference(change)
          Difference.new(facet: :totals, kind: :changed,
                         field: change.field, before: change.before,
                         after: change.after)
        end
      end

      # Faceted semantic comparison of two invoices of the same
      # concrete profile.
      #
      # * Header scalar fields compare by exact trimmed string; `notes`
      #   compares as an array.
      # * Supplier and customer align by identity (endpoint ID, falling
      #   back to name) across roles — a supplier/customer swap is
      #   reported as a `:role` change — and fall back to role pairing.
      # * Lines align by line ID (`cbc:ID` / CII `LineID`). Duplicate
      #   IDs get `#2`, `#3`, ... suffixes; a missing ID uses
      #   `(line N)` (1-based document position).
      # * Line monetary fields (`amount`, `price`) and every totals
      #   field compare with exact decimal arithmetic (decimal strings
      #   parsed as Rational — no binary floating point) and the
      #   tolerance; other numeric line fields (`quantity`,
      #   `base_quantity`, `tax_percent`) compare as exact numbers;
      #   everything else compares as exact strings.
      module Comparison
        # Line fields compared as monetary amounts (tolerance applies).
        LINE_MONETARY_FIELDS = %i[amount price].freeze

        # Line fields compared as exact numbers (no tolerance).
        LINE_NUMERIC_FIELDS = %i[quantity base_quantity tax_percent].freeze

        module_function

        # Compares two invoices.
        #
        # @param first [String, Document] first invoice
        # @param second [String, Document] second invoice
        # @param profile [Symbol, String] profile selector
        # @param tolerance [Numeric, String, BigDecimal] monetary
        #   tolerance (default 0)
        # @param policy [Canon::Policy, Symbol, String, nil] application
        #   policy (default `:einvoice`)
        # @return [DiffResult]
        # @raise [ProfileMismatchError] different concrete profiles
        # @raise [InvalidToleranceError] invalid tolerance
        def compare(first, second, profile: :auto, tolerance: 0,
                    policy: nil)
          active_policy = Einvoice.resolve_policy(policy)
          first_doc = Einvoice.coerce_document(first, profile: profile)
          second_doc = Einvoice.coerce_document(second, profile: profile)
          if first_doc.profile != second_doc.profile
            raise ProfileMismatchError,
                  "Cannot compare #{first_doc.profile} with " \
                  "#{second_doc.profile}"
          end

          tol = normalize_tolerance(tolerance)
          first_facets = first_doc.facets
          second_facets = second_doc.facets
          added, removed, changed = compare_lines(
            first_facets[:lines], second_facets[:lines], tol, active_policy
          )
          DiffResult.new(
            profile: first_doc.profile,
            tolerance: tol,
            header_changes: compare_header(first_facets[:header],
                                           second_facets[:header],
                                           active_policy),
            party_changes: compare_parties(first_facets[:parties],
                                           second_facets[:parties],
                                           active_policy),
            lines_added: added,
            lines_removed: removed,
            lines_changed: changed,
            totals_changes: compare_totals(first_facets[:totals],
                                           second_facets[:totals], tol,
                                           active_policy),
          )
        end

        # Normalizes a tolerance to a non-negative exact Rational.
        def normalize_tolerance(tolerance)
          return Rational(0) if tolerance.nil?

          value = tolerance.is_a?(Rational) ? tolerance : Rational(tolerance.to_s)
          if value.negative?
            raise InvalidToleranceError, "Tolerance must be non-negative"
          end

          value
        rescue ArgumentError, TypeError, ZeroDivisionError
          raise InvalidToleranceError, "Invalid tolerance: #{tolerance.inspect}"
        end

        # Renders an exact decimal Rational as a plain decimal string.
        def decimal_string(value)
          Canon::Policy::Comparator.decimal_string(value)
        end

        def compare_header(first, second, policy)
          Einvoice::HEADER_FIELDS.filter_map do |field|
            next unless policy.allowed_path?("header/#{field}")

            before = first[field]
            after = second[field]
            next if policy.compare_values(:string, before, after)

            FieldChange.new(field, before, after)
          end
        end

        def compare_parties(first, second, policy)
          alignment = party_alignment(first, second, policy)
          %i[supplier customer].filter_map do |role|
            aligned_role = alignment.fetch(role)
            before_party = first[role]
            after_party = second[aligned_role]
            changes = party_field_changes(before_party, after_party, role,
                                          policy)
            if aligned_role != role && policy.allowed_path?("party/#{role}/role")
              changes.unshift(FieldChange.new(:role, role.to_s,
                                              aligned_role.to_s))
            end
            next if changes.empty?

            PartyChange.new(
              role,
              party_identity_value(before_party, after_party, policy), changes
            )
          end
        end

        def party_field_changes(before_party, after_party, role, policy)
          Einvoice::PARTY_FIELDS.filter_map do |field|
            next unless policy.allowed_path?("party/#{role}/#{field}")

            before = before_party[field]
            after = after_party[field]
            next if policy.compare_values(:string, before, after)

            FieldChange.new(field, before, after)
          end
        end

        def party_alignment(first, second, policy)
          if swapped_parties?(first, second, policy)
            { supplier: :customer, customer: :supplier }
          else
            { supplier: :supplier, customer: :customer }
          end
        end

        # True when the two invoices' supplier and customer identities
        # exchanged places (identity = endpoint ID, else name).
        def swapped_parties?(first, second, policy)
          first_supplier = party_identity(first[:supplier], policy)
          first_customer = party_identity(first[:customer], policy)
          second_supplier = party_identity(second[:supplier], policy)
          second_customer = party_identity(second[:customer], policy)
          return false if [first_supplier, first_customer, second_supplier,
                           second_customer].any?(&:nil?)
          return false if first_supplier == first_customer

          first_supplier == second_customer &&
            first_customer == second_supplier
        end

        def party_identity(party, policy = nil)
          active_policy = Einvoice.resolve_policy(policy)
          active_policy.select_identity(:party_identity, party)
        end

        def party_identity_value(before_party, after_party, policy)
          identity = party_identity(before_party, policy) ||
            party_identity(after_party, policy)
          identity&.last
        end

        def compare_lines(first_lines, second_lines, tolerance, policy)
          before_map = keyed_lines(first_lines, policy)
          after_map = keyed_lines(second_lines, policy)
          added = (after_map.keys - before_map.keys).sort.filter_map do |key|
            next unless policy.allowed_path?("line/#{key}")

            snapshot_line(key, after_map[key])
          end
          removed = (before_map.keys - after_map.keys).sort.filter_map do |key|
            next unless policy.allowed_path?("line/#{key}")

            snapshot_line(key, before_map[key])
          end
          changed = (before_map.keys & after_map.keys).sort.filter_map do |key|
            changes = line_field_changes(key, before_map[key], after_map[key],
                                         tolerance, policy)
            next if changes.empty?

            LineChange.new(key, changes)
          end
          [added, removed, changed]
        end

        def keyed_lines(lines, policy = nil)
          active_policy = Einvoice.resolve_policy(policy)
          lines.each_with_index.with_object({}) do |(line, index), result|
            base = active_policy.select_identity(:line_id, line)
            base = "(line #{index + 1})" if base.nil? || base.empty?
            key = unique_key(base, result)
            result[key] = line
          end
        end

        def unique_key(base, result)
          return base unless result.key?(base)

          suffix = 2
          suffix += 1 while result.key?("#{base}##{suffix}")
          "#{base}##{suffix}"
        end

        def snapshot_line(key, line)
          fields = Einvoice::LINE_FIELDS.to_h do |field|
            [field, line[field]]
          end
          Line.new(key, fields)
        end

        def line_field_changes(key, before_line, after_line, tolerance,
                               policy)
          Einvoice::LINE_FIELDS.filter_map do |field|
            next unless policy.allowed_path?("line/#{key}/#{field}")

            before = before_line[field]
            after = after_line[field]
            next if line_field_equal?(field, before, after, tolerance, policy)

            FieldChange.new(field, before, after)
          end
        end

        def line_field_equal?(field, before, after, tolerance, policy)
          if LINE_MONETARY_FIELDS.include?(field)
            policy.compare_values(:decimal, before, after,
                                  tolerance: tolerance)
          elsif LINE_NUMERIC_FIELDS.include?(field)
            policy.compare_values(:decimal, before, after)
          else
            policy.compare_values(:string, before, after)
          end
        end

        def compare_totals(first, second, tolerance, policy)
          Einvoice::TOTAL_FIELDS.filter_map do |field|
            next unless policy.allowed_path?("totals/#{field}")

            before = first[field]
            after = second[field]
            next if policy.compare_values(:decimal, before, after,
                                          tolerance: tolerance)

            FieldChange.new(field, before, after)
          end
        end

        def numbers_equal?(before, after, tolerance, numeric_tolerance: true,
                           policy: nil)
          active_policy = Einvoice.resolve_policy(policy)
          active_policy.compare_values(
            :decimal, before, after,
            tolerance: numeric_tolerance ? tolerance : nil
          )
        end

        def decimal(value)
          Canon::Policy::Comparator.parse_decimal(value)
        end
      end
    end
  end
end
