# frozen_string_literal: true

require "date"

module Canon
  # Structural three-way merge (moxml/canon#442, moxml/canon#478).
  #
  # {Canon::Merge.merge} combines two divergent edits of a common base
  # document at the data-model level, over RFC 6901 JSON Pointers for
  # JSON and YAML and over XPath/selector paths for XML and HTML — not
  # textually, so reformatting, key reordering, attribute reordering and
  # other canonical-equivalent differences are never conflicts.
  #
  # JSON and YAML are implemented over the same data model as the patch
  # layer ({Canon::Patch}). XML and HTML are implemented over the
  # element/attribute/text tree model ({Canon::Merge::Markup}): elements
  # align by an identity attribute (`xml:id` for XML, `id` for HTML, or
  # a caller-supplied attribute), attributes merge as an expanded-name-
  # keyed map, and output is the format's canonical form (C14N 1.1 with
  # comments for XML, the HTML canonical form for HTML).
  #
  # == Semantics
  #
  # For each pointer the merge compares the base, ours and theirs values
  # by the format's canonical equality:
  #
  # * ours and theirs agree — that value is taken once (identical edits
  #   merge cleanly, including identical deletions);
  # * only one side changed the value — the changed side wins (this
  #   covers a deletion accepted from one side);
  # * both sides changed the value differently:
  #   * mappings recurse key by key;
  #   * sequences are aligned by longest common subsequence, and each
  #     side's edits are expressed as hunks over base positions. Hunks
  #     from opposite sides that do not overlap compose; overlapping
  #     hunks whose results agree merge cleanly, an overlap whose base
  #     region, ours result and theirs result all have the same length
  #     recurses element-wise (so two sides editing different fields of
  #     the same record merge cleanly), and any other overlap is a
  #     `:sequence_overlap` conflict. Past the array `base × side` cell
  #     budget the alignment is skipped and the whole array is one
  #     region ({ARRAY_MERGE_CELL_BUDGET});
  #   * a key added on both sides with different values is an `:add_add`
  #     conflict;
  #   * a value modified on one side and deleted on the other is a
  #     `:modify_delete` conflict;
  #   * every other differing edit on the same pointer is a `:value`
  #     conflict.
  #
  # XML and HTML follow the same policy on the element tree: attributes
  # merge as a map keyed by expanded name, element children align by an
  # identity attribute with a positional fallback, and conflict paths
  # are selector paths (`doc/item[2]/@status`, `doc/a/text()[1]`). See
  # {Canon::Merge::Markup} for the full grammar.
  #
  # == Conflict resolution policy
  #
  # A conflicted merge still emits a deterministic best-effort document:
  # at every conflict the `ours` value (including an `ours` deletion) is
  # kept, and every non-conflicting `theirs` change is applied. The
  # document is always valid and always rendered in the format's
  # canonical form (RFC 8785 JCS for JSON, canonical key-sorted YAML for
  # YAML, C14N 1.1 with comments for XML, the HTML canonical form for
  # HTML).
  #
  # Conflicts are reported in ascending path order (RFC 6901 pointer
  # order for JSON/YAML, selector-path order for XML/HTML) as
  # Symbol-keyed Hashes `{ path:, base:, ours:, theirs:, reason: }` where
  # `reason` is one of `:value`, `:add_add`, `:modify_delete`,
  # `:sequence_overlap`. The detection itself is symmetric: swapping
  # `ours` and `theirs` yields the same conflict paths and reasons (with
  # the `ours`/`theirs` values swapped). A conflict inside a sequence
  # element carries the aligned element's position in the base sequence
  # as its index token; a sequence-region conflict addresses the sequence
  # itself and carries the conflicting base/ours/theirs slices as
  # sequences. Absent values (the base of an `add_add` conflict, the
  # deleting side of a `modify_delete` conflict) are reported as `nil`.
  #
  # == Engines
  #
  # The pure-Ruby implementation mirrors the canon-rs Rust core
  # (`src/merge.rs`, `src/merge/xml.rs`) exactly. When the magnus native
  # extension is loaded ({Canon::Native.available?}) and all three
  # documents are Strings, the native {Canon::Native.merge} serves as
  # the fast path; `native: false` forces the pure-Ruby lane and
  # `native: true` forces the native lane. Both lanes produce identical
  # results (`spec/canon/merge_spec.rb` pins the parity).
  #
  # The pinned canon-rs release refuses XML and HTML in `merge`; a
  # markup merge whose native call is refused with
  # `Unsupported merge format` falls back to the pure-Ruby lane (a
  # future canon-rs release that adds XML/HTML accelerates the same
  # path automatically). An explicit `identity_attribute:` also selects
  # the pure-Ruby lane until the native binding exposes the option.
  #
  # @example
  #   result = Canon.merge('{"a":1,"b":{"c":2,"d":3}}',
  #                        '{"a":1,"b":{"c":9,"d":3}}',
  #                        '{"a":1,"b":{"c":2,"d":4}}')
  #   result.clean?              # => true
  #   result.merged              # => '{"a":1,"b":{"c":9,"d":4}}'
  #
  #   conflict = Canon.merge('{"a":1}', '{"a":2}', '{"a":3}')
  #   conflict.clean?            # => false
  #   conflict.conflicts         # => [{path: "/a", base: 1, ours: 2, theirs: 3, reason: :value}]
  #   conflict.merged            # => '{"a":2}'
  module Merge
    autoload :Markup, "canon/merge/markup"

    # Formats with a tree-data-model structural merge (the JSON/YAML
    # tree formats of the patch layer).
    TREE_FORMATS = %i[json yaml].freeze

    # Markup formats merged over the element tree
    # ({Canon::Merge::Markup}).
    MARKUP_FORMATS = %i[xml html html4 html5].freeze

    # Every format {Canon::Merge.merge} accepts.
    MERGE_FORMATS = (TREE_FORMATS + MARKUP_FORMATS).freeze

    # Arrays whose base × side cell count exceeds this budget skip the
    # LCS alignment and are merged as one whole-array region (the same
    # guard the patch generator uses). Measured per side:
    # `base.length * side.length`.
    ARRAY_MERGE_CELL_BUDGET = 4_000_000

    # Permitted `conflict_style` values: `:report` (the structured
    # result, rendered as the canonical merged document), `:markers`
    # (git conflict markers around the conflicted values) and `:json`
    # (the JSON structured report for tooling).
    CONFLICT_STYLES = %i[report markers json].freeze

    # Permitted conflict reasons.
    CONFLICT_REASONS = %i[value add_add modify_delete sequence_overlap].freeze

    # Default git conflict-marker width.
    DEFAULT_MARKER_SIZE = 7

    # Internal presence sentinel: distinguishes an absent mapping key (or
    # deleted sequence element) from a present `nil` value.
    ABSENT = Object.new.freeze

    # The result of a structural three-way merge.
    #
    # `merged` is always the best-effort canonical merged document (ours
    # wins at each conflict; every non-conflicting theirs change is
    # applied). `render` selects the text for the requested conflict
    # style.
    class Result
      # @return [String] the merged document in the format's canonical form
      attr_reader :merged

      # @return [Array<Hash>] conflicts in ascending path order (RFC 6901
      #   pointer for JSON/YAML, selector path for XML/HTML), each
      #   `{ path:, base:, ours:, theirs:, reason: }`
      attr_reader :conflicts

      # @return [Symbol] :json, :yaml, :xml, :html, :html4 or :html5
      attr_reader :format

      # @return [Symbol] the requested conflict style
      attr_reader :conflict_style

      # @return [Canon::Schema::IR, nil] governing schema IR when the
      #   merge was schema-aware (nil for schema-less merges)
      attr_reader :schema

      def initialize(merged:, conflicts:, format:, conflict_style: :report,
                     schema: nil)
        @merged = merged
        @conflicts = conflicts
        @format = format
        @conflict_style = conflict_style
        @schema = schema
      end

      # @return [Boolean] true when the merge had no conflicts
      def clean?
        @conflicts.empty?
      end

      # @return [Boolean] true when the merge is schema-aware and carries
      #   schema conflict annotations
      def schema_annotated?
        !@schema.nil? || @conflicts.any? do |conflict|
          !conflict[:schema_path].nil? ||
            !conflict[:schema_change_kind].nil?
        end
      end

      # The structured result hash, in the shape the native engine
      # returns: `{ merged:, clean:, conflicts: }` (Symbol keys).
      #
      # @return [Hash]
      def report
        { merged: @merged, clean: clean?, conflicts: @conflicts }
      end

      # Render the result for a conflict style.
      #
      # * `:report` — the canonical merged document (`merged`);
      # * `:markers` — the conflict-marker rendering ({#markers});
      # * `:json` — the JSON structured report (`{ "merged", "clean",
      #   "conflicts" }`, pretty-printed, reason as a string).
      #
      # @param conflict_style [Symbol] :report, :markers or :json
      #   (defaults to the style requested on the result)
      # @param marker_size [Integer] marker width for :markers
      # @return [String]
      def render(conflict_style = @conflict_style,
                 marker_size: DEFAULT_MARKER_SIZE)
        case Merge.normalize_conflict_style(conflict_style)
        when :report then @merged
        when :markers then markers(marker_size: marker_size)
        when :json then Merge.report_json(self)
        end
      end

      # Schema annotations carried by a schema-aware conflict, shaped like
      # the diff-v1 `schema` object.
      def conflict_schema_annotation(conflict)
        annotation = {}
        annotation["schema_path"] = conflict[:schema_path] if
          conflict.key?(:schema_path)
        annotation["schema_type"] = conflict[:schema_type] if
          conflict.key?(:schema_type)
        annotation["schema_required"] = conflict[:schema_required] if
          conflict.key?(:schema_required)
        if conflict.key?(:schema_change_kind)
          annotation["schema_change_kind"] =
            conflict[:schema_change_kind].to_s
        end
        annotation["identity_key"] = conflict[:identity_key] if
          conflict.key?(:identity_key)
        annotation
      end

      # The conflict-marker rendering: the canonical merged document,
      # followed (when conflicted) by one git-syntax conflict block per
      # conflict in ascending pointer order. Returns the plain merged
      # document when the merge is clean.
      #
      # @param marker_size [Integer] marker width (default 7, git's %L)
      # @return [String]
      def markers(marker_size: DEFAULT_MARKER_SIZE)
        return @merged if clean?

        Merge.marker_text(self, marker_size)
      end
    end

    # A side's edit against the base sequence: base items `[start, stop)`
    # are replaced by `items` (a deletion has empty items, an insertion
    # has `start == stop`).
    Hunk = Struct.new(:start, :stop, :items) do
      def insertion?
        start == stop
      end
    end

    # A same-length changed region merged element-wise against base
    # positions: conflicts are reported at element and field paths, not
    # as a whole-sequence conflict.
    Elementwise = Struct.new(:start, :base, :ours, :theirs)

    # Hunks from the two sides that belong to one resolved component.
    ComponentGroup = Struct.new(:ours, :theirs)

    # Disjoint-set union for connecting overlapping hunks across sides.
    class UnionFind
      def initialize(length)
        @parent = (0...length).to_a
      end

      def find(index)
        root = index
        root = @parent[root] while @parent[root] != root
        current = index
        while @parent[current] != root
          nxt = @parent[current]
          @parent[current] = root
          current = nxt
        end
        root
      end

      def union(left, right)
        left_root = find(left)
        right_root = find(right)
        return if left_root == right_root

        if left_root < right_root
          @parent[right_root] = left_root
        else
          @parent[left_root] = right_root
        end
      end
    end

    module_function

    # Structurally merge `base`, `ours` and `theirs` in `format`.
    #
    # @param base [String, Hash, Array] the common ancestor document
    #   (JSON/YAML may also be parsed Hash/Array values; XML/HTML must
    #   be Strings)
    # @param ours [String, Hash, Array] our document
    # @param theirs [String, Hash, Array] their document
    # @param format [Symbol, String, nil] :json, :yaml, :xml, :html,
    #   :html4 or :html5; detected from the document content when nil
    # @param conflict_style [Symbol, String] :report (default),
    #   :markers or :json — selects {Result#render}
    # @param native [Symbol, Boolean] engine selection: `:auto`
    #   (default: native when available and all inputs are Strings),
    #   `true` (native required) or `false` (pure Ruby)
    # @param identity_attribute [String, nil] the XML/HTML element
    #   identity attribute used to align children; nil selects the
    #   format default (`xml:id` for XML, `id` for HTML), `""` disables
    #   identity alignment
    # @return [Canon::Merge::Result]
    # rubocop:disable Metrics/ParameterLists
    def merge(base, ours, theirs, format: nil, conflict_style: :report,
              native: :auto, identity_attribute: nil, schema: nil,
              schema_dialect: nil, dialect: nil, numeric_tolerance: nil,
              unicode_normalization: nil, yaml_schema: nil, match_by: nil,
              conflict_classifier: nil)
      style = normalize_conflict_style(conflict_style)
      if schema
        return schema_merge(base, ours, theirs, schema: schema,
                                                format: format,
                                                dialect: schema_dialect || dialect,
                                                conflict_style: style,
                                                numeric_tolerance: numeric_tolerance,
                                                unicode_normalization: unicode_normalization,
                                                yaml_schema: yaml_schema, match_by: match_by,
                                                conflict_classifier: conflict_classifier)
      end
      fmt = resolve_format(format, base, ours, theirs)
      guard_inputs!(base, ours, theirs, fmt)
      outcome = merge_outcome(fmt, base, ours, theirs, native,
                              identity_attribute)
      Result.new(
        merged: outcome[:merged],
        conflicts: outcome[:conflicts],
        format: fmt,
        conflict_style: style,
      )
    end

    # Routes a schema-aware merge (moxml/canon#550) through the L3
    # schema-aware merge engine and returns a {Result} in the requested
    # conflict style.
    def schema_merge(base, ours, theirs, schema:, format:, dialect:,
                     conflict_style:, numeric_tolerance:,
                     unicode_normalization:, yaml_schema:, match_by:,
                     conflict_classifier:)
      options = {}
      unless numeric_tolerance.nil?
        options[:numeric_tolerance] = numeric_tolerance
      end
      unless unicode_normalization.nil?
        options[:unicode_normalization] = unicode_normalization
      end
      options[:yaml_schema] = yaml_schema unless yaml_schema.nil?
      options[:match_by] = match_by unless match_by.nil?
      unless conflict_classifier.nil?
        options[:conflict_classifier] = conflict_classifier
      end
      result = Canon::Schema::AwareMerge.merge(
        base, ours, theirs,
        schema: schema, format: format, dialect: dialect, **options
      )
      Result.new(
        merged: result.merged,
        conflicts: result.conflicts,
        format: result.format,
        conflict_style: conflict_style,
        schema: result.schema,
      )
    end
    # rubocop:enable Metrics/ParameterLists

    # Apply the parse-hardening input guards before either engine lane:
    # the native merge parses in Rust and would otherwise bypass the
    # pure-Ruby parsers' byte/depth/alias limits.
    def guard_inputs!(base, ours, theirs, fmt)
      [base, ours, theirs].each do |doc|
        next unless doc.is_a?(String)

        Canon::Limits.check_file_size!(doc, fmt)
        case fmt
        when :json
          Canon::Limits.check_json_input!(doc, format: :json)
        when :yaml
          Canon::YamlParsing.safe_load(doc, aliases: true) if doc.include?("*")
        end
      end
    end

    # -- engine selection ---------------------------------------------------

    def normalize_conflict_style(conflict_style)
      style = conflict_style.to_sym
      return style if CONFLICT_STYLES.include?(style)

      raise Canon::Error,
            "Unsupported conflict style: #{conflict_style} " \
            "(expected report, markers or json)"
    end

    def resolve_format(format, base, ours, theirs)
      fmt = if format.nil?
              detect_format(base, ours, theirs)
            else
              format.to_sym
            end
      return fmt if MERGE_FORMATS.include?(fmt)

      raise Canon::Error, "Unsupported merge format: #{fmt}"
    end

    def detect_format(base, ours, theirs)
      [base, ours, theirs].each do |document|
        next unless document.is_a?(String)

        detected = Canon::Comparison::FormatDetector.detect_string(document)
        return detected unless detected == :string
      end
      raise Canon::Error,
            "Cannot detect merge format; specify format: :json, :yaml, " \
            ":xml or :html"
    end

    def markup_format?(fmt)
      MARKUP_FORMATS.include?(fmt)
    end

    def use_native?(native, base, ours, theirs)
      case native
      when true then true
      when false then false
      when :auto
        [base, ours, theirs].all?(String) &&
          Canon::Native.available?
      else
        raise Canon::Error,
              "Unsupported native option: #{native.inspect} " \
              "(expected :auto, true or false)"
      end
    end

    def merge_outcome(fmt, base, ours, theirs, native, identity_attribute)
      if use_native?(native, base, ours, theirs)
        return native_outcome(fmt, base, ours, theirs, identity_attribute)
      end

      pure_merge(base, ours, theirs, fmt,
                 identity_attribute: identity_attribute)
    end

    def native_outcome(fmt, base, ours, theirs, identity_attribute)
      # The native binding has no options surface yet: an explicit
      # identity attribute takes the pure-Ruby lane.
      if identity_attribute && markup_format?(fmt)
        return pure_merge(base, ours, theirs, fmt,
                          identity_attribute: identity_attribute)
      end

      native_merge(fmt, base, ours, theirs)
    rescue Canon::Error => e
      raise unless markup_format?(fmt) && native_refuses_format?(e)

      pure_merge(base, ours, theirs, fmt,
                 identity_attribute: identity_attribute)
    end

    def native_refuses_format?(error)
      error.message.include?("Unsupported merge format")
    end

    def native_merge(fmt, base, ours, theirs)
      Canon::Native.merge(fmt, base, ours, theirs)
    end

    # -- pure-Ruby merge (mirrors canon-rs src/merge.rs) --------------------

    def pure_merge(base, ours, theirs, fmt, identity_attribute: nil)
      if markup_format?(fmt)
        return Markup.merge(base, ours, theirs, fmt,
                            identity_attribute: identity_attribute)
      end

      base_value = load_document(base, fmt)
      ours_value = load_document(ours, fmt)
      theirs_value = load_document(theirs, fmt)
      conflicts = []
      tokens = []
      merged = merge_value(base_value, ours_value, theirs_value,
                           tokens, conflicts, fmt)
      merged = nil if merged.equal?(ABSENT)
      conflicts = sort_conflicts(conflicts)
      {
        merged: render_merged(merged, fmt),
        conflicts: conflicts,
        clean: conflicts.empty?,
      }
    end

    def load_document(document, fmt)
      Canon::Patch.load(document, fmt)
    end

    def sort_conflicts(conflicts)
      indexed = conflicts.each_with_index.to_a
      indexed.sort_by { |(conflict, index)| [conflict[:path], index] }
        .map(&:first)
    end

    def merge_value(base, ours, theirs, tokens, conflicts, fmt)
      return ours if option_eq?(ours, theirs, fmt)
      return theirs if option_eq?(ours, base, fmt)
      return ours if option_eq?(theirs, base, fmt)

      if base.is_a?(Hash) && ours.is_a?(Hash) && theirs.is_a?(Hash)
        Canon::Patch.ensure_addressable!(base, tokens, fmt)
        Canon::Patch.ensure_addressable!(ours, tokens, fmt)
        Canon::Patch.ensure_addressable!(theirs, tokens, fmt)
        return merge_mapping(base, ours, theirs, tokens, conflicts, fmt)
      end

      if base.is_a?(Array) && ours.is_a?(Array) && theirs.is_a?(Array)
        return merge_sequence(base, ours, theirs, tokens, conflicts, fmt)
      end

      if base.equal?(ABSENT)
        push_conflict(tokens, base, ours, theirs, :add_add, conflicts)
        return ours
      end

      if ours.equal?(ABSENT) || theirs.equal?(ABSENT)
        push_conflict(tokens, base, ours, theirs, :modify_delete, conflicts)
        return ours
      end

      push_conflict(tokens, base, ours, theirs, :value, conflicts)
      ours
    end

    def merge_mapping(base, ours, theirs, tokens, conflicts, fmt)
      keys = union_keys(base, ours, theirs)
      merged = {}
      keys.each do |key|
        base_value = mapping_get(base, key)
        ours_value = mapping_get(ours, key)
        theirs_value = mapping_get(theirs, key)
        tokens.push(Canon::Patch.key_token(key))
        value = merge_value(base_value, ours_value, theirs_value,
                            tokens, conflicts, fmt)
        tokens.pop
        merged[key] = value unless value.equal?(ABSENT)
      end
      merged
    end

    def union_keys(*mappings)
      keys = []
      seen = {}
      mappings.each do |mapping|
        mapping.each_key do |key|
          next if seen.key?(key)

          seen[key] = true
          keys << key
        end
      end
      keys
    end

    def mapping_get(mapping, key)
      mapping.key?(key) ? mapping[key] : ABSENT
    end

    def push_conflict(tokens, base, ours, theirs, reason, conflicts)
      conflicts << {
        path: Canon::Patch.pointer_encode(tokens),
        base: conflict_value(base),
        ours: conflict_value(ours),
        theirs: conflict_value(theirs),
        reason: reason,
      }
    end

    # A conflict value in the JSON-shaped form the native engine returns:
    # mapping keys by their pointer spelling, YAML symbols and dates as
    # strings.
    def conflict_value(value)
      return nil if value.equal?(ABSENT)

      normalize_value(value)
    end

    def normalize_value(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, item), out|
          out[Canon::Patch.key_token(key)] = normalize_value(item)
        end
      when Array
        value.map { |item| normalize_value(item) }
      when Symbol, Date
        value.to_s
      when String
        value.dup
      else
        value
      end
    end

    # -- canonical equality -------------------------------------------------

    def canonical_eq?(left, right, fmt)
      return true if left.equal?(right)

      Canon::Patch.canonical_key(left, fmt) ==
        Canon::Patch.canonical_key(right, fmt)
    end

    def option_eq?(left, right, fmt)
      left_absent = left.equal?(ABSENT)
      right_absent = right.equal?(ABSENT)
      return true if left_absent && right_absent
      return false if left_absent || right_absent

      canonical_eq?(left, right, fmt)
    end

    def seq_equals?(left, right, fmt)
      return false unless left.length == right.length

      left.each_with_index.all? do |item, index|
        canonical_eq?(item, right[index], fmt)
      end
    end

    # -- sequence merge -----------------------------------------------------

    def merge_sequence(base, ours, theirs, tokens, conflicts, fmt)
      ours_hunks = side_hunks(base, ours, fmt)
      theirs_hunks = side_hunks(base, theirs, fmt)
      return base.dup if ours_hunks.empty? && theirs_hunks.empty?

      paired, union_find = pair_hunks(ours_hunks, theirs_hunks, fmt)
      plan = paired_plan(ours_hunks, paired)
      groups = group_unpaired_hunks(ours_hunks, theirs_hunks, paired,
                                    union_find)
      groups.each do |group|
        plan.concat(resolve_group(group, base, tokens, conflicts, fmt))
      end
      assemble_plan(plan, base, tokens, conflicts, fmt)
    end

    def pair_hunks(ours_hunks, theirs_hunks, fmt)
      ours_count = ours_hunks.length
      total = ours_count + theirs_hunks.length
      paired = Array.new(total, false)
      union_find = UnionFind.new(total)
      ours_hunks.each_with_index do |ours_hunk, ours_index|
        pair_with_theirs(ours_hunk, ours_index, ours_count, theirs_hunks,
                         paired, union_find, fmt)
      end
      [paired, union_find]
    end

    def pair_with_theirs(ours_hunk, ours_index, ours_count, theirs_hunks,
                         paired, union_find, fmt)
      theirs_hunks.each_with_index do |theirs_hunk, theirs_index|
        if hunks_equal?(ours_hunk, theirs_hunk, fmt)
          paired[ours_index] = true
          paired[ours_count + theirs_index] = true
          break
        end
        next unless hunks_overlap?(ours_hunk, theirs_hunk)

        union_find.union(ours_index, ours_count + theirs_index)
      end
    end

    def paired_plan(ours_hunks, paired)
      plan = []
      ours_hunks.each_with_index do |hunk, index|
        plan << hunk if paired[index]
      end
      plan
    end

    def group_unpaired_hunks(ours_hunks, theirs_hunks, paired, union_find)
      ours_count = ours_hunks.length
      groups = {}
      (ours_count + theirs_hunks.length).times do |index|
        next if paired[index]

        root = union_find.find(index)
        group = (groups[root] ||= ComponentGroup.new([], []))
        if index < ours_count
          group.ours << ours_hunks[index]
        else
          group.theirs << theirs_hunks[index - ours_count]
        end
      end
      sorted_groups(groups)
    end

    # Components resolve in base order so conflicts emitted at a shared
    # sequence pointer keep a stable, side-symmetric order.
    def sorted_groups(groups)
      ranked = groups.keys.sort.map do |root|
        group = groups[root]
        [*group_span(group), root, group]
      end
      ranked.sort_by { |(start, stop, root, _group)| [start, stop, root] }
        .map(&:last)
    end

    # The base span `[start, stop)` covered by a component's hunks.
    def group_span(group)
      hunks = group.ours + group.theirs
      return [0, 0] if hunks.empty?

      start = hunks.map(&:start).min
      stop = hunks.map(&:stop).max
      [start, stop]
    end

    def resolve_group(group, base, tokens, conflicts, fmt)
      return group.theirs if group.ours.empty?
      return group.ours if group.theirs.empty?

      resolve_shared_group(group, base, tokens, conflicts, fmt)
    end

    def resolve_shared_group(group, base, tokens, conflicts, fmt)
      span_start, span_stop = group_span(group)
      ours_result = splice_component(base, span_start, span_stop, group.ours)
      theirs_result = splice_component(base, span_start, span_stop, group.theirs)
      base_slice = base[span_start...span_stop]
      if seq_equals?(ours_result, theirs_result, fmt)
        [Hunk.new(span_start, span_stop, ours_result)]
      elsif recursable_overlap?(base_slice, ours_result, theirs_result)
        [Elementwise.new(span_start, base_slice, ours_result, theirs_result)]
      else
        push_conflict(tokens, base_slice, ours_result, theirs_result,
                      :sequence_overlap, conflicts)
        [Hunk.new(span_start, span_stop, ours_result)]
      end
    end

    def recursable_overlap?(base_slice, ours_result, theirs_result)
      !base_slice.empty? &&
        ours_result.length == base_slice.length &&
        theirs_result.length == base_slice.length
    end

    def assemble_plan(plan, base, tokens, conflicts, fmt)
      output = []
      cursor = 0
      sorted_plan(plan).each do |entry|
        output.concat(base[cursor...entry.start])
        if entry.is_a?(Hunk)
          output.concat(entry.items)
          cursor = entry.stop
        else
          output.concat(merge_elementwise(entry, tokens, conflicts, fmt))
          cursor = entry.start + entry.base.length
        end
      end
      output.concat(base[cursor..] || [])
      output
    end

    def sorted_plan(plan)
      indexed = plan.each_with_index.to_a
      indexed.sort_by { |(entry, index)| [plan_sort_key(entry), index] }
        .map(&:first)
    end

    def plan_sort_key(entry)
      case entry
      when Hunk then [entry.start, entry.stop]
      else [entry.start, entry.start + entry.base.length]
      end
    end

    def merge_elementwise(entry, tokens, conflicts, fmt)
      entry.base.each_with_index.map do |base_item, index|
        tokens.push((entry.start + index).to_s)
        merged = merge_value(base_item, entry.ours[index],
                             entry.theirs[index], tokens, conflicts, fmt)
        tokens.pop
        merged
      end.reject { |value| value.equal?(ABSENT) }
    end

    # Expresses `side` against `base` as disjoint hunks in base order.
    def side_hunks(base, side, fmt)
      return [] if seq_equals?(base, side, fmt)
      return [Hunk.new(0, 0, side.dup)] if base.empty?
      return [Hunk.new(0, base.length, [])] if side.empty?

      if base.length * side.length > ARRAY_MERGE_CELL_BUDGET
        return [Hunk.new(0, base.length, side.dup)]
      end

      base_keys = base.map { |value| Canon::Patch.canonical_key(value, fmt) }
      side_keys = side.map { |value| Canon::Patch.canonical_key(value, fmt) }
      hunks_from_pairs(base, side, lcs_pairs(base_keys, side_keys))
    end

    def hunks_from_pairs(base, side, pairs)
      hunks = []
      next_base = 0
      next_side = 0
      pairs.each do |(base_index, side_index)|
        if next_base < base_index || next_side < side_index
          hunks << Hunk.new(next_base, base_index,
                            side[next_side...side_index])
        end
        next_base = base_index + 1
        next_side = side_index + 1
      end
      if next_base < base.length || next_side < side.length
        hunks << Hunk.new(next_base, base.length, side[next_side..] || [])
      end
      hunks
    end

    # Longest common subsequence match pairs `(base_index, side_index)`,
    # strictly increasing in both coordinates. Ties prefer advancing in
    # `base`, so the alignment is deterministic.
    def lcs_pairs(base_keys, side_keys)
      base_len = base_keys.length
      side_len = side_keys.length
      width = side_len + 1
      table = Array.new((base_len + 1) * width, 0)
      (base_len - 1).downto(0) do |base_index|
        (side_len - 1).downto(0) do |side_index|
          cell = (base_index * width) + side_index
          table[cell] =
            lcs_cell(table, base_keys, side_keys, base_index, side_index, width)
        end
      end
      lcs_trace(table, base_keys, side_keys, width, base_len, side_len)
    end

    def lcs_cell(table, base_keys, side_keys, base_index, side_index, width)
      if base_keys[base_index] == side_keys[side_index]
        table[((base_index + 1) * width) + side_index + 1] + 1
      else
        down = table[((base_index + 1) * width) + side_index]
        right = table[(base_index * width) + side_index + 1]
        [down, right].max
      end
    end

    def lcs_trace(table, base_keys, side_keys, width, base_len, side_len)
      pairs = []
      base_index = 0
      side_index = 0
      while base_index < base_len && side_index < side_len
        if base_keys[base_index] == side_keys[side_index]
          pairs << [base_index, side_index]
          base_index += 1
          side_index += 1
        elsif lcs_prefers_base?(table, width, base_index, side_index)
          base_index += 1
        else
          side_index += 1
        end
      end
      pairs
    end

    # Ties prefer advancing in `base` (the Rust `down >= right` rule).
    def lcs_prefers_base?(table, width, base_index, side_index)
      down = table[((base_index + 1) * width) + side_index]
      right = table[(base_index * width) + side_index + 1]
      down >= right
    end

    def hunks_equal?(left, right, fmt)
      return false unless left.start == right.start && left.stop == right.stop

      seq_equals?(left.items, right.items, fmt)
    end

    # Two hunks are conflict-relevant overlap when:
    # * two non-empty base ranges share a base index;
    # * an insertion falls strictly inside a non-empty range (at a
    #   boundary the insertion composes before or after);
    # * two insertions overlap only at the same base position.
    def hunks_overlap?(left, right)
      case [left.insertion?, right.insertion?]
      when [false, false]
        left.start < right.stop && right.start < left.stop
      when [true, false]
        right.start < left.start && left.start < right.stop
      when [false, true]
        left.start < right.start && right.start < left.stop
      else
        left.start == right.start
      end
    end

    # Applies one side's hunks (all from the same side, so disjoint) to
    # `base[span_start...span_stop]`.
    def splice_component(base, span_start, span_stop, hunks)
      items = []
      cursor = span_start
      hunks.sort_by { |hunk| [hunk.start, hunk.stop] }.each do |hunk|
        items.concat(base[cursor...hunk.start])
        items.concat(hunk.items)
        cursor = hunk.stop
      end
      items.concat(base[cursor...span_stop])
      items
    end

    # -- rendering ----------------------------------------------------------

    def render_merged(value, fmt)
      if fmt == :json
        Canon::Json::JCS.serialize(value)
      else
        Canon::Patch.render(value, :yaml)
      end
    end

    # The JSON structured report for the `:json` conflict style: the
    # merged document, the clean flag and the conflicts with their
    # reason as a string.
    def report_json(result)
      Canon::JsonParsing.pretty_generate(
        {
          "merged" => result.merged,
          "clean" => result.clean?,
          "conflicts" => result.conflicts.map do |conflict|
            entry = {
              "path" => conflict[:path],
              "base" => conflict[:base],
              "ours" => conflict[:ours],
              "theirs" => conflict[:theirs],
              "reason" => conflict[:reason].to_s,
            }
            entry["message"] = conflict[:message] if conflict[:message]
            annotation = conflict_schema_annotation(conflict)
            entry["schema"] = annotation unless annotation.empty?
            if conflict[:classification]
              entry["classification"] = conflict[:classification]
            end
            entry
          end,
        },
      )
    end

    # Schema annotations carried by a schema-aware conflict, shaped like
    # the diff-v1 `schema` object.
    def conflict_schema_annotation(conflict)
      annotation = {}
      annotation["schema_path"] = conflict[:schema_path] if
        conflict.key?(:schema_path)
      annotation["schema_type"] = conflict[:schema_type] if
        conflict.key?(:schema_type)
      annotation["schema_required"] = conflict[:schema_required] if
        conflict.key?(:schema_required)
      if conflict.key?(:schema_change_kind)
        annotation["schema_change_kind"] =
          conflict[:schema_change_kind].to_s
      end
      annotation["identity_key"] = conflict[:identity_key] if
        conflict.key?(:identity_key)
      annotation
    end

    # The conflict-marker rendering: the canonical merged document,
    # followed by one git-syntax conflict block per conflict.
    def marker_text(result, marker_size = DEFAULT_MARKER_SIZE)
      unless marker_size.is_a?(Integer) && marker_size.positive?
        raise Canon::Error, "Invalid conflict marker size: #{marker_size}"
      end

      text = +""
      text << result.merged
      text << "\n" unless text.end_with?("\n")
      result.conflicts.each do |conflict|
        append_conflict_block(text, conflict, result.format, marker_size)
      end
      text
    end

    def append_conflict_block(text, conflict, fmt, marker_size)
      text << "#{'<' * marker_size} ours #{marker_label(conflict)}\n"
      append_marker_value(text, conflict, :ours, fmt)
      text << "#{'|' * marker_size} base\n"
      append_marker_value(text, conflict, :base, fmt)
      text << "#{'=' * marker_size}\n"
      append_marker_value(text, conflict, :theirs, fmt)
      text << "#{'>' * marker_size} theirs\n"
    end

    def marker_label(conflict)
      "#{conflict[:path].inspect} (#{conflict[:reason]})"
    end

    def append_marker_value(text, conflict, side, fmt)
      return if marker_absent?(conflict, side)

      rendered = marker_render_value(conflict[side], fmt)
      text << rendered
      text << "\n" unless rendered.empty? || rendered.end_with?("\n")
    end

    # The base of an `add_add` conflict and the nil side of a
    # `modify_delete` conflict carry no value: they render as an empty
    # section.
    def marker_absent?(conflict, side)
      reason = conflict[:reason]
      return true if side == :base && reason == :add_add

      reason == :modify_delete && side != :base && conflict[side].nil?
    end

    # Conflict values render as the format's canonical value: JSON via
    # RFC 8785 JCS, YAML via canonical key-sorted YAML with the leading
    # `---` document marker stripped, XML/HTML as the serialized node or
    # value text (a sequence-region slice lists one serialized node per
    # line).
    def marker_render_value(value, fmt)
      return "null\n" if value.nil?
      return markup_marker_value(value) if markup_format?(fmt)

      if fmt == :json
        "#{Canon::Json::JCS.serialize(value)}\n"
      elsif fmt == :toml
        toml_marker_value(value)
      else
        strip_yaml_document_marker(Canon::Patch.render(value, :yaml))
      end
    end

    def toml_marker_value(value)
      rendered = if value.is_a?(Hash)
                   Canon::Toml.format(value)
                 else
                   Canon::Toml.value_text(value)
                 end
      rendered.end_with?("\n") ? rendered : "#{rendered}\n"
    rescue Canon::Error
      "#{value}\n"
    end

    # An XML/HTML conflict value is a String (attribute value, text or
    # serialized node); a sequence-region slice is an Array of them. An
    # empty slice renders as an empty section.
    def markup_marker_value(value)
      items = value.is_a?(Array) ? value : [value]
      return "" if items.empty?

      "#{items.join("\n")}\n"
    end

    def strip_yaml_document_marker(text)
      return text[4..] if text.start_with?("---\n", "--- ")
      return "" if text == "---"

      text
    end
  end
end
