# frozen_string_literal: true

require "openssl"

module Canon
  module Rdfc
    # An identifier issuer (RDFC-1.0 Section 4.5): maps existing blank
    # node identifiers to issued identifiers `<prefix><counter>`, in
    # issuance order.
    class IdentifierIssuer
      # @return [String] the identifier prefix (`c14n` for the canonical
      #   issuer, `b` for temporary issuers)
      attr_reader :prefix

      # @return [Hash{String => String}] issued blank node identifier
      #   for each existing identifier
      attr_reader :issued

      # @return [Array<String>] existing identifiers in issuance order
      attr_reader :order

      # @param prefix [String] the identifier prefix
      def initialize(prefix)
        @prefix = prefix
        @issued = {}
        @order = []
        @counter = 0
      end

      # @param existing [String] an existing blank node identifier
      # @return [String, nil] its issued identifier, or nil
      def get(existing)
        @issued[existing]
      end

      # @param existing [String] an existing blank node identifier
      # @return [Boolean] true when already issued
      def has?(existing)
        @issued.key?(existing)
      end

      # Issues and returns the identifier for +existing+ (an already
      # issued identifier is returned unchanged).
      #
      # @param existing [String] an existing blank node identifier
      # @return [String] the issued identifier
      def issue(existing)
        return @issued[existing] if @issued.key?(existing)

        identifier = "#{@prefix}#{@counter}"
        @counter += 1
        @issued[existing] = identifier
        @order << existing
        identifier
      end

      # @return [Array<String>] existing identifiers in issuance order
      def old_ids
        @order
      end

      private

      # Deep-copies the issuer state so a temporary branch can issue
      # identifiers without touching its parent.
      def initialize_copy(other)
        super
        @issued = other.issued.dup
        @order = other.order.dup
      end
    end

    # The RDFC-1.0 canonicalization algorithm (W3C Recommendation 2024,
    # Section 4): canonical issuer, first-degree hashes, N-degree hash
    # refinement with permutation search, and the dataset relabeling.
    #
    # Pure Ruby, no native extension. The work is driven through
    # {Canonicalizer.canonicalize_dataset}, which returns the relabeled
    # quads (blank nodes carry their canonical `c14n` labels) and the
    # issued identifiers map.
    class Canonicalizer
      # Parses and canonicalizes a dataset.
      #
      # @param dataset [Dataset] the parsed dataset
      # @param max_deep_iterations [Integer, nil] Hash N-Degree Quads
      #   work budget; nil caps it at the cube of the number of blank
      #   nodes sharing a first-degree hash
      # @param digest_algorithm [String] SHA-2 digest name used by the
      #   algorithm's hashing parameter (default "SHA256" — RDFC-1.0;
      #   Data Integrity post-quantum suites pass "SHA384"/"SHA512")
      # @return [Array(Array<Quad>, Hash{String => String})] the
      #   relabeled quads and the issued identifiers map
      # @raise [Canon::RdfcError] work budget exhausted
      # @raise [Canon::SizeLimitExceededError] recursion depth exceeded
      def self.canonicalize_dataset(dataset, max_deep_iterations: nil,
                                    digest_algorithm: "SHA256")
        new(dataset, max_deep_iterations: max_deep_iterations,
                     digest_algorithm: digest_algorithm).canonicalize
      end

      # @param dataset [Dataset] the parsed dataset
      # @param max_deep_iterations [Integer, nil] the work budget
      # @param digest_algorithm [String] SHA-2 digest name
      def initialize(dataset, max_deep_iterations: nil,
                     digest_algorithm: "SHA256")
        unless max_deep_iterations.nil? ||
            (max_deep_iterations.is_a?(Integer) &&
             max_deep_iterations >= 0)
          raise ArgumentError,
                "max_deep_iterations must be a non-negative Integer or nil"
        end

        @digest_algorithm = normalize_digest_algorithm(digest_algorithm)
        @quads = dataset.quads
        @max_deep_iterations_option = max_deep_iterations
        @quads_by_blank = {}
        @first_degree_hashes = {}
        @canonical_issuer = IdentifierIssuer.new("c14n")
        @max_deep_iterations = 0
        @remaining_deep_iterations = 0
      end

      # Runs the full RDFC-1.0 algorithm.
      #
      # @return [Array(Array<Quad>, Hash{String => String})] the
      #   relabeled quads and the issued identifiers map
      def canonicalize
        build_quads_by_blank
        non_unique = issue_unique_first_degree_hashes
        configure_work_budget(non_unique)
        non_unique.each { |id_list| issue_n_degree_identifiers(id_list) }
        relabeled_quads_and_issued
      end

      private

      # Builds the blank node to quads map: each label maps to the
      # indices of the quads mentioning it (first-appearance order).
      def build_quads_by_blank
        @quads.each_with_index do |quad, index|
          quad_blank_labels(quad).each do |label|
            (@quads_by_blank[label] ||= []) << index
          end
        end
      end

      # The blank node labels in +quad+ (subject, object, graph), unique
      # and in that order.
      def quad_blank_labels(quad)
        labels = []
        [quad.subject, quad.object, quad.graph].each do |term|
          next unless term.is_a?(BlankNode)

          label = term.label
          labels << label unless labels.include?(label)
        end
        labels
      end

      # Steps 2-4: computes every first-degree hash; unique hashes get
      # canonical identifiers in code point order of the hash, the rest
      # are returned grouped by shared hash.
      def issue_unique_first_degree_hashes
        labels = @quads_by_blank.keys.sort
        labels.each do |label|
          @first_degree_hashes[label] = hash_first_degree_quads(label)
        end

        hash_to_blank_nodes = {}
        labels.each do |label|
          hash = @first_degree_hashes[label]
          (hash_to_blank_nodes[hash] ||= []) << label
        end

        non_unique = []
        hash_to_blank_nodes.keys.sort.each do |hash|
          id_list = hash_to_blank_nodes[hash]
          if id_list.length > 1
            non_unique << id_list
          else
            @canonical_issuer.issue(id_list.first)
          end
        end
        non_unique
      end

      # The dataset poisoning defense: the default Hash N-Degree Quads
      # budget is the cube of the number of blank nodes sharing a
      # first-degree hash (the W3C suite's "high" complexity tier,
      # rdf-canonize's maxWorkFactor = 3). It admits every positive
      # dataset in the W3C suite and refuses the poison clique test074.
      def configure_work_budget(non_unique)
        non_unique_count = non_unique.sum(&:length)
        default_budget = non_unique_count**3
        @max_deep_iterations =
          if @max_deep_iterations_option.nil?
            default_budget
          else
            @max_deep_iterations_option
          end
        @remaining_deep_iterations = @max_deep_iterations
      end

      # Step 5: N-degree refinement for one shared first-degree hash
      # group, issuing the chosen temporary issuers' identifiers in
      # code point order of their N-degree hashes.
      def issue_n_degree_identifiers(id_list)
        hash_path_list = []
        id_list.each do |identifier|
          next if @canonical_issuer.has?(identifier)

          temporary_issuer = IdentifierIssuer.new("b")
          temporary_issuer.issue(identifier)
          hash_path_list << hash_n_degree_quads(identifier,
                                                temporary_issuer, 0)
        end
        ordered_issuers = hash_path_list.each_with_index
          .sort_by { |entry, index| [entry[0], index] }
          .map { |entry, _index| entry[1] }
        ordered_issuers.each do |temporary_issuer|
          temporary_issuer.old_ids.each do |existing|
            @canonical_issuer.issue(existing)
          end
        end
      end

      # Step 6: relabels the dataset from the issued identifiers map.
      def relabeled_quads_and_issued
        issued = @canonical_issuer.issued
        quads = @quads.map { |quad| relabel_quad(quad, issued) }
        sorted_issued = {}
        issued.keys.sort.each { |label| sorted_issued[label] = issued[label] }
        [quads, sorted_issued]
      end

      # Replaces every blank node label in +quad+ with its issued
      # canonical identifier.
      def relabel_quad(quad, issued)
        Quad.new(
          relabel_term(quad.subject, issued),
          quad.predicate,
          relabel_term(quad.object, issued),
          quad.graph ? relabel_term(quad.graph, issued) : nil,
        )
      end

      def relabel_term(term, issued)
        case term
        when BlankNode
          canonical = issued[term.label]
          if canonical.nil?
            raise Canon::RdfcError,
                  "internal error: no canonical identifier issued for " \
                  "blank node #{term.label.inspect}"
          end

          BlankNode.new(canonical)
        when Iri, Literal
          term
        else
          raise Canon::RdfcError, "unknown RDF term: #{term.class}"
        end
      end

      # Section 4.6 Hash First Degree Quads: serializes the mention set
      # with the reference node as `_:a` and every other blank node as
      # `_:z`, sorts, concatenates and SHA-256 hashes.
      def hash_first_degree_quads(reference)
        nquads = @quads_by_blank.fetch(reference).map do |index|
          NQuads.serialize_quad_with(@quads[index]) do |label|
            label == reference ? "a" : "z"
          end
        end
        digest_hex(nquads.sort.join)
      end

      # Section 4.8 Hash N-Degree Quads.
      def hash_n_degree_quads(identifier, issuer, depth)
        enforce_depth_limit(depth)
        consume_work_budget

        hash_to_related = build_hash_to_related(identifier, issuer)
        data_to_hash = +""
        hash_to_related.keys.sort.each do |related_hash|
          data_to_hash << related_hash
          chosen_path, issuer = choose_related_path(
            hash_to_related[related_hash], issuer, depth
          )
          data_to_hash << chosen_path
        end
        [digest_hex(data_to_hash), issuer]
      end

      def normalize_digest_algorithm(algorithm)
        name = algorithm.to_s.upcase.delete("-").delete("_")
        unless %w[SHA256 SHA384 SHA512].include?(name)
          raise ArgumentError,
                "unsupported RDFC digest algorithm: #{algorithm.inspect}"
        end

        name
      end

      def digest_hex(bytes)
        OpenSSL::Digest.new(@digest_algorithm).hexdigest(bytes)
      end

      def enforce_depth_limit(depth)
        return if depth < MAX_RECURSION_DEPTH

        raise Canon::SizeLimitExceededError.new(
          :rdfc_depth, depth + 1, MAX_RECURSION_DEPTH
        )
      end

      def consume_work_budget
        if @remaining_deep_iterations.zero?
          raise Canon::RdfcError,
                "maximum Hash N-Degree Quads iterations exceeded " \
                "(#{@max_deep_iterations})"
        end
        @remaining_deep_iterations -= 1
      end

      # Section 4.8 step 3: related hashes for every blank node component
      # of the mention set that is not +identifier+.
      def build_hash_to_related(identifier, issuer)
        hash_to_related = {}
        @quads_by_blank.fetch(identifier).each do |quad_index|
          quad = @quads[quad_index]
          add_related("s", quad.subject, identifier, quad, issuer,
                      hash_to_related)
          add_related("o", quad.object, identifier, quad, issuer,
                      hash_to_related)
          if quad.graph
            add_related("g", quad.graph, identifier, quad, issuer,
                        hash_to_related)
          end
        end
        hash_to_related
      end

      # Adds one blank node component to the related hash map (when it
      # is a blank node other than +identifier+).
      def add_related(position, component, identifier, quad, issuer,
                      hash_to_related)
        return unless component.is_a?(BlankNode)

        related = component.label
        return if related == identifier

        related_hash = hash_related_blank_node(related, quad, issuer,
                                               position)
        (hash_to_related[related_hash] ||= []) << related
      end

      # Section 4.7 Hash Related Blank Node.
      def hash_related_blank_node(related, quad, issuer, position)
        input = +position
        input << "<" << quad.predicate << ">" unless position == "g"
        canonical = @canonical_issuer.get(related)
        if canonical
          input << "_:" << canonical
        elsif (issued = issuer.get(related))
          input << "_:" << issued
        else
          input << @first_degree_hashes.fetch(related)
        end
        Rdfc.sha256_hex(input)
      end

      # Section 4.8 steps 5-6: explores every permutation of +blank_node_list+
      # with a temporary issuer and keeps the shortest (then code point
      # least) gossip path.
      def choose_related_path(blank_node_list, issuer, depth)
        permutation = blank_node_list.sort
        chosen_path = nil
        chosen_issuer = nil
        loop do
          issuer_copy = issuer.dup
          path = +""
          recursion_list = []
          skip = false
          permutation.each do |related|
            canonical = @canonical_issuer.get(related)
            if canonical
              path << "_:" << canonical
            else
              recursion_list << related unless issuer_copy.has?(related)
              issued = issuer_copy.issue(related)
              path << "_:" << issued
            end
            if chosen_path && path > chosen_path
              skip = true
              break
            end
          end
          unless skip
            recursion_list.each do |related|
              hash, updated_issuer = hash_n_degree_quads(
                related, issuer_copy.dup, depth + 1
              )
              issued = issuer_copy.issue(related)
              path << "_:" << issued << "<" << hash << ">"
              issuer_copy = updated_issuer
              if chosen_path && path > chosen_path
                skip = true
                break
              end
            end
          end
          if !skip && (chosen_path.nil? || path < chosen_path)
            chosen_path = path
            chosen_issuer = issuer_copy
          end
          break unless advance_permutation?(permutation)
        end
        if chosen_path.nil? || chosen_issuer.nil?
          raise Canon::RdfcError,
                "internal error: related blank node list is empty"
        end

        [chosen_path, chosen_issuer]
      end

      # Advances +slice+ to its next lexicographic permutation (of the
      # multiset), returning false after the last one. The initial slice
      # must be sorted ascending.
      def advance_permutation?(slice)
        return false if slice.length < 2

        pivot = slice.length - 1
        pivot -= 1 while pivot.positive? && slice[pivot - 1] >= slice[pivot]
        return false if pivot.zero?

        swap = slice.length - 1
        swap -= 1 while slice[swap] <= slice[pivot - 1]
        slice[pivot - 1], slice[swap] = slice[swap], slice[pivot - 1]
        slice[pivot..] = slice[pivot..].reverse
        true
      end
    end
  end
end
