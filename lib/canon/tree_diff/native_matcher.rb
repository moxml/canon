# frozen_string_literal: true

module Canon
  module TreeDiff
    # The canon-rs native matcher fast path for the semantic tree diff
    # lane (`Canon::Native.semantic_diff_options`).
    #
    # The semantic algorithm (moxml/canon CLAUDE.md, "Two Comparison
    # Algorithms — Distinct by Design") stays canon's signature-based tree
    # diff; this class supplies the native engine's matching result as a
    # drop-in replacement for {Matchers::UniversalMatcher#match} when the
    # output is the same as the pure-Ruby matcher's:
    #
    # * Canon-rs adds an LCS anchor child-alignment phase Ruby 0.3.149
    #   has no counterpart for. When the native run reports any LCS match
    #   (or any other canon-rs-only phase: `keyed_matches`,
    #   `move_matches`, `rename_matches`) the two lanes diverge — e.g. a
    #   reordered keyless JSON array is insert/delete in Ruby but
    #   attribute_values updates in canon-rs — and the caller falls back
    #   to the pure-Ruby lane.
    # * The native match pairs are mapped back onto the Ruby trees the
    #   format adapter built and replayed through the Ruby matcher's
    #   pair-addition order (hash phase, similarity phase, propagation
    #   phase), using the native pair set as the match oracle. Ruby's own
    #   `OperationDetector` and `OperationConverter` then produce the
    #   operations and DiffNodes, so the fast path changes only how the
    #   trees are matched: the DOM-vs-semantic pipeline boundary and
    #   every Ruby-side semantic rule (dimensions, reasons, normative
    #   classification, node serialization, operation order) are
    #   untouched.
    # * If the replay cannot reproduce the native pair set with the
    #   native phase counts, the matching is outside the parity contract
    #   and the caller falls back to the pure-Ruby lane.
    # * The native matcher serves only the default resolved match
    #   options and XML/JSON/YAML String inputs. HTML keeps the pure-Ruby
    #   lane (canon-rs builds its own HTML tree and does not mirror
    #   canon's rendered-DOM preprocessing: node counts and dropped
    #   style/comment content differ), and any custom profile or
    #   per-dimension match option keeps the pure-Ruby lane too.
    class NativeMatcher
      # Formats the native semantic engine serves in canon's semantic
      # lane. HTML and its flavours keep the pure-Ruby lane.
      SUPPORTED_FORMATS = %i[xml json yaml].freeze

      # canon-rs matcher phases with no counterpart in the Ruby matcher.
      # Any non-zero match count from one of them means the native
      # matching diverges from Ruby's.
      RUBY_ABSENT_PHASES = %w[
        keyed_matches lcs_matches move_matches rename_matches
      ].freeze

      # Maximum tree depth the native matcher serves: canon-rs walks the
      # tree recursively and a pathologically deep document could
      # overflow its stack. Deeper documents use the pure-Ruby lane.
      MAX_DEPTH = 1000

      # StructuralPropagator's weight threshold (canon/tree_diff/matchers).
      PROPAGATION_WEIGHT_THRESHOLD = 10.0

      attr_reader :integrator, :format, :options

      # True when the resolved match options are the format's default
      # resolution (the only option surface the native semantic entry
      # point mirrors). `max_node_count` is excluded: the Ruby integrator
      # enforces it before matching. `match_by` is a pass-through option
      # canon-rs serves natively (ordered keys only — canon-rs has no
      # unordered-set semantics).
      #
      # @param format [Symbol] the semantic format
      # @param options [Hash] the resolved match options
      # @param default_options [Hash] the format's default resolution
      # @return [Boolean]
      def self.eligible?(format:, options:, default_options:)
        return false unless SUPPORTED_FORMATS.include?(format)

        match_by = Canon::Comparison::MatchOptions::MatchBy.spec(options)
        return false if match_by&.unordered

        strip = ->(hash) { hash.except(:max_node_count, :match_by) }
        strip.call(options) == strip.call(default_options)
      end

      # Answers the equivalent? boolean through the native semantic
      # engine without building canon trees or replaying the Ruby
      # matcher. Returns true/false when the native result is inside the
      # parity contract (same formats/options/phases as the full fast
      # path) and nil when the caller must run the pure-Ruby lane (or the
      # full verbose path). The native result's `equivalent` flag agrees
      # with the Ruby semantic lane across the fixture and conformance
      # corpora whenever the canon-rs-only phases are absent.
      #
      # @param left [Object] the first document
      # @param right [Object] the second document
      # @param format [Symbol] the semantic format
      # @param options [Hash] the resolved match options
      # @param default_options [Hash] the format's default resolution
      # @param native [Symbol, Boolean] the caller's `native:` option
      # @return [Boolean, nil]
      def self.equivalent(left, right, format:, options:, default_options:,
                          native:)
        return nil unless left.is_a?(String) && right.is_a?(String)
        return nil unless eligible?(format: format, options: options,
                                    default_options: default_options)
        return nil unless Canon::Native.enabled?(native)
        if format == :json &&
            (json_nesting_depth(left) > MAX_DEPTH ||
             json_nesting_depth(right) > MAX_DEPTH)
          return nil
        end

        result = begin
          Canon::Native.semantic_diff_options(
            format.to_s, left, right, native_options(options)
          )
        rescue StandardError, SystemStackError
          raise if native == true

          nil
        end
        return nil unless result

        match_by = Canon::Comparison::MatchOptions::MatchBy.spec(options)
        return result["equivalent"] == true if match_by

        return nil unless ruby_compatible_phases?(result)

        result["equivalent"] == true
      end

      # The native semantic option hash for a resolved match options hash:
      # the default profile plus `match_by` when configured.
      def self.native_options(options)
        native = { "profile" => "default", "max_node_count" => 0 }
        match_by = Canon::Comparison::MatchOptions::MatchBy.spec(options)
        if match_by
          native["match_by"] =
            Canon::Comparison::MatchOptions::MatchBy.native_value(match_by)
        end
        native
      end

      # Container nesting depth of a JSON text outside string literals
      # (canon-rs's JSON parser is recursive and has no depth guard;
      # Ruby's parser refuses documents deeper than 1000 containers).
      #
      # @param text [String] the JSON source
      # @return [Integer] maximum nesting depth
      def self.json_nesting_depth(text)
        depth = 0
        max_depth = 0
        in_string = false
        escape = false
        text.each_byte do |byte|
          if in_string
            if escape
              escape = false
            elsif byte == 92
              escape = true
            elsif byte == 34
              in_string = false
            end
            next
          end
          case byte
          when 34
            in_string = true
          when 123, 91
            depth += 1
            max_depth = depth if depth > max_depth
          when 125, 93
            depth -= 1 if depth.positive?
          end
        end
        max_depth
      end
      private_class_method :json_nesting_depth

      # canon-rs matcher phases with no counterpart in the Ruby matcher.
      def self.ruby_compatible_phases?(result)
        matcher = result["matcher"]
        return false unless matcher.is_a?(Hash)

        RUBY_ABSENT_PHASES.all? do |phase|
          matcher.fetch(phase, 0).to_i.zero?
        end
      end

      # @param integrator [TreeDiffIntegrator] the format integrator
      # @param format [Symbol] the semantic format
      # @param options [Hash] the resolved match options
      # @param native [Symbol, Boolean] the caller's `native:` option
      def initialize(integrator:, format:, options:, native: :auto)
        @integrator = integrator
        @format = format
        @options = options
        @native = native
      end

      # Runs the native matcher for a document pair. Returns the diff
      # result hash (`operations`, `matching`, `statistics`, `trees`) or
      # nil when the input is outside the parity contract and the caller
      # must use the pure-Ruby matcher.
      #
      # @param doc1 [Object] the parsed first document
      # @param doc2 [Object] the parsed second document
      # @param left [String] the first source string
      # @param right [String] the second source string
      # @return [Hash, nil] the diff result or nil
      def diff(doc1, doc2, left, right)
        return nil unless left.is_a?(String) && right.is_a?(String)
        return nil unless Canon::Native.enabled?(@native)

        tree1, tree2 = @integrator.build_trees(doc1, doc2)
        return nil if tree1.nil? || tree2.nil?

        index1, depth1 = xpath_index(tree1)
        index2, depth2 = xpath_index(tree2)
        return nil if index1.nil? || index2.nil?
        return nil if depth1 > MAX_DEPTH || depth2 > MAX_DEPTH

        result = native_result(left, right)
        return nil if result.nil?

        match_by = Canon::Comparison::MatchOptions::MatchBy.spec(@options)
        if match_by
          return direct_native_diff(tree1, tree2, result, index1, index2)
        end

        return nil unless self.class.ruby_compatible_phases?(result)

        native_pairs = build_native_pairs(result["matches"], index1, index2)
        return nil if native_pairs.nil?
        return nil if native_pairs.length != result.dig("statistics", "total_matches")

        matching = replay_ruby_order(tree1, tree2, native_pairs, result)
        return nil if matching.nil?

        @integrator.diff_with_matching(
          tree1, tree2, matching, statistics_from(result["statistics"])
        )
      end

      private

      # The native semantic result, or nil to fall back to the pure-Ruby
      # lane (`native: true` propagates native errors).
      def native_result(left, right)
        Canon::Native.semantic_diff_options(
          @format.to_s, left, right, self.class.native_options(@options)
        )
      rescue StandardError
        raise if @native == true

        nil
      end

      # Keyed matching: the native matcher is authoritative for `match_by`
      # (keyed alignment adds pairs the Ruby matcher has no phase for), so
      # its pair set becomes the matching directly. Ruby's OperationDetector
      # and OperationConverter still build the operations and DiffNodes.
      def direct_native_diff(tree1, tree2, result, index1, index2)
        matches = result["matches"]
        return nil unless matches.is_a?(Array)

        matching = Core::Matching.new
        matches.each do |entry|
          node1 = index1[entry["a"]]
          node2 = index2[entry["b"]]
          return nil if node1.nil? || node2.nil?
          return nil unless matching.add(node1, node2)
        end

        @integrator.diff_with_matching(
          tree1, tree2, matching, statistics_from(result["statistics"])
        )
      end

      # Maps the native `matches` pair list onto the Ruby tree nodes by
      # xpath. Returns an Array of `[node1, node2]` pairs, or nil when a
      # path is unknown or a pair repeats a node.
      def build_native_pairs(matches, index1, index2)
        return nil unless matches.is_a?(Array)

        pairs = []
        seen1 = {}
        seen2 = {}
        matches.each do |entry|
          node1 = index1[entry["a"]]
          node2 = index2[entry["b"]]
          return nil if node1.nil? || node2.nil?
          return nil if seen1[node1] || seen2[node2]

          seen1[node1] = node2
          seen2[node2] = node1
          pairs << [node1, node2]
        end
        pairs
      end

      # Replays the Ruby matcher's pair-addition order using the native
      # pair set as the match oracle: hash phase, similarity phase, then
      # structural propagation. Returns the resulting {Core::Matching}
      # (in Ruby's pair order) or nil when the replay cannot reproduce
      # the native pair set — the matching is then outside the parity
      # contract and the caller falls back to the pure-Ruby lane.
      def replay_ruby_order(tree1, tree2, native_pairs, result)
        match1 = {}
        match2 = {}
        native_pairs.each do |node1, node2|
          match1[node1] = node2
          match2[node2] = node1
        end

        matching = Core::Matching.new
        return nil if hash_phase(matching, tree2, match1, match2).nil?

        hash_count = matching.size
        return nil if similarity_phase(matching, tree1, tree2).nil?

        similarity_count = matching.size - hash_count
        return nil if propagation_phase(matching, match1).nil?

        propagation_count = matching.size - hash_count - similarity_count
        return nil if matching.size != native_pairs.length
        return nil unless matching.to_a.all? do |node1, node2|
          match1[node1] == node2
        end

        statistics = result["statistics"]
        expected_counts = [
          statistics["hash_matches"].to_i,
          statistics["similarity_matches"].to_i,
          statistics["propagation_matches"].to_i,
        ]
        return nil unless [hash_count, similarity_count,
                           propagation_count] == expected_counts

        matching
      end

      # -- hash phase (mirrors Matchers::HashMatcher) -----------------------

      def hash_phase(matching, tree2, match1, match2)
        nodes2 = collect_nodes(tree2).sort_by do |node|
          -Core::NodeWeight.for(node).value
        end
        nodes2.each do |node2|
          next if matching.matched2?(node2)

          node1 = match2[node2]
          next unless node1 && !matching.matched1?(node1)
          next unless Core::NodeSignature.for(node1) ==
            Core::NodeSignature.for(node2)
          next unless subtrees_match?(node1, node2)

          if matching.add(node1, node2) &&
              !propagate_hash_ancestors(node1, node2, matching, match1,
                                        match2)
            return nil
          end
        end
        true
      end

      # Mirrors HashMatcher#propagate_to_ancestors: match compatible
      # ancestors of a hash-matched pair bottom-up.
      def propagate_hash_ancestors(node1, node2, matching, match1, match2)
        parent1 = node1.parent
        parent2 = node2.parent
        return true unless parent1 && parent2
        return true if matching.matched1?(parent1)
        return true if matching.matched2?(parent2)
        return true unless Core::NodeSignature.for(parent1) ==
          Core::NodeSignature.for(parent2)
        return true unless nodes_match?(parent1, parent2)

        if matching.add(parent1, parent2)
          return nil unless match1[parent1] == parent2

          propagate_hash_ancestors(parent1, parent2, matching, match1, match2)
        else
          true
        end
      end

      # Mirrors HashMatcher#subtrees_match? / nodes_match? (the matcher's
      # text equivalence normalizes whitespace: the integrator never
      # passes a `text_content` option to UniversalMatcher). Results are
      # memoized per node pair so deep documents stay linear.
      def subtrees_match?(node1, node2)
        memo1 = (@subtree_match_memo ||= {})
        memo2 = (memo1[node1] ||= {})
        return memo2[node2] if memo2.key?(node2)

        result = subtrees_match_result?(node1, node2)
        memo2[node2] = result
      end

      def subtrees_match_result?(node1, node2)
        return false unless nodes_match?(node1, node2)

        children1 = node1.children
        children2 = node2.children
        return false unless children1.size == children2.size

        children1.each_with_index do |child1, index|
          return false unless subtrees_match?(child1, children2[index])
        end
        true
      end

      def nodes_match?(node1, node2)
        return false unless node1.label == node2.label
        return false unless text_equivalent?(node1.value, node2.value)

        attrs1 = node1.attributes
        attrs2 = node2.attributes
        if attrs1.is_a?(Array) &&
            attrs1.first.is_a?(Canon::Xml::Nodes::AttributeNode)
          attrs1 == attrs2
        else
          attrs1.keys == attrs2.keys
        end
      end

      def text_equivalent?(text1, text2)
        return true if empty_text?(text1) && empty_text?(text2)
        return false if empty_text?(text1) || empty_text?(text2)
        return true if text1 == text2

        normalize_text(text1) == normalize_text(text2)
      end

      def empty_text?(text)
        text.nil? || text.empty?
      end

      def normalize_text(text)
        return "" if empty_text?(text)

        Core::XmlEntityDecoder.decode_xml_entities(text)
          .gsub(/\s+/, " ").strip
      end

      # -- similarity phase (mirrors Matchers::SimilarityMatcher) -----------

      SIMILARITY_THRESHOLD = 0.95
      private_constant :SIMILARITY_THRESHOLD

      def similarity_phase(matching, tree1, tree2)
        unmatched1 = collect_nodes(tree1).reject { |n| matching.matched1?(n) }
        unmatched2 = collect_nodes(tree2).reject { |n| matching.matched2?(n) }
        groups1 = group_by_loose_signature(unmatched1)
        groups2 = group_by_loose_signature(unmatched2)

        groups2.each do |signature, nodes2|
          nodes1 = groups1[signature]
          next if nodes1.nil? || nodes1.empty?

          return nil unless match_similarity_group(matching, nodes1, nodes2)
        end
        true
      end

      # Mirrors SimilarityMatcher#match_group: pick the best candidate per
      # tree2 node inside the signature group (penalizing attribute
      # differences when the group is ambiguous), then add matches in
      # descending similarity order.
      def match_similarity_group(matching, nodes1, nodes2)
        matches = []
        ambiguous = nodes1.size > 1
        ws1 = nodes1.map { |node| whitespace_sensitive?(node) }

        nodes2.each do |node2|
          next if matching.matched2?(node2)

          best_match = nil
          best_similarity = SIMILARITY_THRESHOLD
          ws2 = whitespace_sensitive?(node2)

          nodes1.each_with_index do |node1, index|
            next if matching.matched1?(node1)
            next if (ws1[index] || ws2) && node1.value != node2.value

            similarity = node1.similarity_to(node2)
            if similarity >= SIMILARITY_THRESHOLD && ambiguous &&
                !node1.attributes.empty?
              attr_diff = node1.attribute_difference(node2)
              similarity *= (1.0 - attr_diff) if attr_diff.positive?
            end
            next unless similarity > best_similarity

            best_similarity = similarity
            best_match = node1
            break if similarity >= 1.0
          end

          matches << [best_match, node2, best_similarity] if best_match
        end

        matches.sort_by! { |_, _, similarity| -similarity }
        matches.each do |node1, node2, _similarity|
          next if matching.matched1?(node1)
          next if matching.matched2?(node2)

          return nil unless matching.add(node1, node2)
        end
        true
      end

      # SimilarityMatcher never fuzzy-matches whitespace-sensitive
      # elements with different text values.
      def whitespace_conflict?(node1, node2)
        return false unless whitespace_sensitive?(node1) ||
          whitespace_sensitive?(node2)

        node1.value != node2.value
      end

      def group_by_loose_signature(nodes)
        nodes.group_by do |node|
          Core::NodeSignature.for(node, include_attributes: false)
        end
      end

      # -- structural propagation phase (mirrors StructuralPropagator) -----

      def propagation_phase(matching, match1)
        return nil unless propagation_bottom_up(matching, match1)
        return nil unless propagation_top_down(matching, match1)

        true
      end

      def propagation_bottom_up(matching, match1)
        matching.to_a.reverse.each do |node1, node2|
          parent1 = node1.parent
          parent2 = node2.parent
          next unless parent1 && parent2
          next if matching.matched1?(parent1)
          next if matching.matched2?(parent2)
          next unless parents_compatible?(parent1, parent2, matching)
          next if propagation_depth(parent1) < 1

          next unless matching.add(parent1, parent2)
          return nil unless match1[parent1] == parent2
        end
        true
      end

      def propagation_top_down(matching, match1)
        matching.to_a.each do |node1, node2|
          unmatched1 = node1.children.reject { |c| matching.matched1?(c) }
          unmatched2 = node2.children.reject { |c| matching.matched2?(c) }
          next if unmatched1.empty? || unmatched2.empty?

          by_label1 = unmatched1.group_by(&:label)
          by_label2 = unmatched2.group_by(&:label)
          by_label1.each do |label, nodes1|
            next unless nodes1.size == 1

            nodes2 = by_label2[label]
            next unless nodes2 && nodes2.size == 1

            child1 = nodes1.first
            child2 = nodes2.first
            next if whitespace_conflict?(child1, child2)
            next if propagation_depth(child1) < 1

            next unless matching.add(child1, child2)
            return nil unless match1[child1] == child2
          end
        end
      end

      def parents_compatible?(parent1, parent2, matching)
        return false unless parent1.label == parent2.label
        return false if 1.0 - parent1.attribute_difference(parent2) < 0.5

        matched_children_align?(parent1, parent2, matching)
      end

      def matched_children_align?(parent1, parent2, matching)
        matched1 = parent1.children.select { |c| matching.matched1?(c) }
        return false if matched1.empty?

        matched1.all? do |child1|
          parent2.children.include?(matching.match_for1(child1))
        end
      end

      # StructuralPropagator never propagates under whitespace-sensitive
      # elements (its text values must match exactly; the parent pair is
      # not in the native set when they differ, so the caller falls back).
      def whitespace_sensitive?(node)
        Core::TreeNode::WHITESPACE_SENSITIVE_TAGS.include?(
          node.label.to_s.downcase,
        )
      end

      def propagation_depth(node)
        weight = Core::NodeWeight.for(node).value
        1 + (weight / PROPAGATION_WEIGHT_THRESHOLD).floor
      end

      def collect_nodes(root)
        nodes = [root]
        nodes.concat(root.descendants)
        nodes
      end

      # Maps every node in a tree to its {Core::TreeNode#xpath} path,
      # matching `TreeNode#construct_path` exactly (1-based ordinal
      # among same-label siblings, `<label>[n]` segments below the root,
      # bare `<label>` at the root), in one O(n) walk. Returns
      # `[nil, depth]` when the tree carries a Nokogiri source node
      # (whose `xpath` comes from Nokogiri, not `construct_path`) or
      # exceeds {MAX_DEPTH}.
      def xpath_index(root)
        index = {}
        max_depth = 0
        nokogiri_node = defined?(::Nokogiri) ? ::Nokogiri::XML::Node : nil
        stack = [[root, "/#{root.label}", 1]]
        until stack.empty?
          node, path, depth = stack.pop
          return [nil, depth] if nokogiri_node &&
            node.source_node.is_a?(nokogiri_node)
          return [nil, depth] if depth > MAX_DEPTH

          index[path] = node
          max_depth = depth if depth > max_depth
          counts = Hash.new(0)
          node.children.each do |child|
            counts[child.label] += 1
            stack.push([
                         child,
                         "#{path}/#{child.label}[#{counts[child.label]}]",
                         depth + 1,
                       ])
          end
        end
        [index, max_depth]
      end

      # Converts the native `tree_diff_statistics` shape into the Ruby
      # matcher's statistics hash (symbol keys; `phases_executed` holds
      # symbols, as `UniversalMatcher#reset_statistics` appends them).
      def statistics_from(statistics)
        statistics.each_with_object({}) do |(key, value), out|
          name = key.to_sym
          out[name] = name == :phases_executed ? value.map(&:to_sym) : value
        end
      end
    end
  end
end
