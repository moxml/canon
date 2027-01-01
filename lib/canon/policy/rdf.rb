# frozen_string_literal: true

require "open3"

module Canon
  class Policy
    # RDF semantics policy hooks (moxml/canon#554).
    #
    # The core RDF surface stays term-level RDFC-1.0 canonicalization and
    # quad diff. This policy object adds opt-in behaviour:
    #
    # * optional closure/materialization before diff through a caller
    #   supplied adapter callable or external command (RDFS or OWL-RL
    #   profiles only; OWL-DL and unbounded reasoning are refused, and the
    #   iteration/quad bounds are enforced);
    # * explicit ``owl:sameAs``, class-hierarchy and domain/range policy
    #   flags — all disabled by default (open-world identity is never
    #   applied implicitly), with the applied flags and merged sameAs
    #   equivalence components reported on the closure result;
    # * SHACL/ShEx validation-result ingestion (``:shacl`` and ``:shex``
    #   formats, alongside ``:svrl``/``:xsd``/``:json_schema``) attached to
    #   RDF diff annotations. Canon does not ship a SHACL or ShEx reasoner.
    class Rdf
      OWL_SAME_AS = "http://www.w3.org/2002/07/owl#sameAs"
      SUPPORTED_PROFILES = %i[rdfs owl_rl].freeze
      MAX_ITERATION_LIMIT = 100
      DEFAULT_MAX_ITERATIONS = 1
      DEFAULT_MAX_QUADS = Canon::Rdfc::MAX_QUADS

      # Metadata of one closure application.
      ClosureResult = Struct.new(
        :applied, :profile, :reasoner, :iterations, :max_iterations,
        :before_quads, :after_quads, :added_quads, :same_as_merges,
        :policies, :warnings, :nquads,
        keyword_init: true
      ) do
        def applied?
          applied == true
        end

        def to_h
          {
            applied: applied?,
            profile: profile,
            reasoner: reasoner,
            iterations: iterations,
            max_iterations: max_iterations,
            before_quads: before_quads,
            after_quads: after_quads,
            added_quads: added_quads,
            same_as_merges: same_as_merges,
            policies: policies,
            warnings: warnings,
          }
        end
      end

      # One RDF quad-level difference with policy annotations attached.
      class AnnotatedDifference
        attr_reader :difference, :annotations

        def initialize(difference:, annotations: {})
          @difference = difference
          @annotations = annotations
        end

        def graph
          @difference.graph
        end

        def kind
          @difference.kind
        end

        def statement
          @difference.statement
        end

        def message
          @difference.message
        end

        def to_h
          {
            graph: graph,
            kind: kind,
            statement: statement,
            message: message,
            annotations: @annotations,
          }
        end
      end

      # Result of a policy-routed RDF diff: the term-level RDFC
      # differences with closure metadata and ingested validation
      # annotations.
      class DiffResult
        attr_reader :differences, :base, :closures, :validation,
                    :annotations, :policy, :first_nquads, :second_nquads

        def initialize(differences:, base:, closures:, validation:,
                       annotations:, policy:, first_nquads:, second_nquads:)
          @differences = differences
          @base = base
          @closures = closures
          @validation = validation
          @annotations = annotations
          @policy = policy
          @first_nquads = first_nquads
          @second_nquads = second_nquads
        end

        def equivalent?
          @base.equivalent?
        end

        def changed?
          !equivalent?
        end

        def valid?
          @validation.nil? || @validation.valid?
        end

        def clean?
          equivalent? && valid?
        end

        def closure_applied?
          @closures.any?(&:applied?)
        end

        def closure
          @closures.find(&:applied?) || @closures.first
        end

        def to_h
          {
            policy: @policy,
            equivalent: equivalent?,
            valid: valid?,
            differences: @differences.map(&:to_h),
            closures: @closures.map(&:to_h),
            validation: @validation&.to_h,
            annotations: @annotations,
          }
        end
      end

      # @return [Canon::Policy] owning policy
      attr_reader :policy
      # @return [Hash, nil] active closure configuration
      attr_reader :closure_config

      def initialize(policy, source: nil)
        @policy = policy
        @closure_config = source&.closure_config&.dup
        @same_as = source ? source.same_as? : false
        @class_hierarchy = source ? source.class_hierarchy? : false
        @domain_range = source ? source.domain_range? : false
      end

      # Declares the optional closure/materialization step.
      #
      # @param profile [Symbol] :rdfs or :owl_rl
      # @param adapter [Proc, Method, nil] callable receiving the dataset
      #   and profile and returning a Dataset, N-Quads String or Array of
      #   Quads
      # @param command [Array<String>, nil] external reasoner argv
      # @param max_iterations [Integer] bounded iteration cap (1..100)
      # @param max_quads [Integer] maximum materialized quad count
      # @return [Canon::Policy::Rdf] self
      def closure(profile: :rdfs, adapter: nil, command: nil,
                  max_iterations: DEFAULT_MAX_ITERATIONS,
                  max_quads: DEFAULT_MAX_QUADS, &block)
        callable = adapter || block
        if callable && command
          raise RdfPolicyError,
                "rdf closure accepts either an adapter or a command, not both"
        end
        if callable.nil? && command.nil?
          raise RdfPolicyError,
                "rdf closure requires an adapter callable or an external command"
        end
        if callable && !callable.is_a?(Proc) && !callable.is_a?(Method)
          raise RdfPolicyError,
                "rdf closure adapter must be a Proc or Method, " \
                "got #{callable.class}"
        end
        validate_command!(command) if command
        normalized_profile = validate_profile!(profile)
        normalized_iterations = validate_iterations!(max_iterations)
        normalized_quads = validate_max_quads!(max_quads)
        @closure_config = {
          profile: normalized_profile,
          adapter: callable,
          command: command,
          max_iterations: normalized_iterations,
          max_quads: normalized_quads,
        }
        self
      end

      def configured?
        !@closure_config.nil?
      end

      # Enables explicit owl:sameAs handling (disabled by default).
      # rubocop:disable Style/OptionalBooleanParameter
      def same_as(enabled = true)
        @same_as = boolean_value!(enabled, "same_as")
        self
      end
      alias enable_same_as same_as

      def same_as?
        @same_as
      end

      # Enables explicit class-hierarchy handling (disabled by default).
      def class_hierarchy(enabled = true)
        @class_hierarchy = boolean_value!(enabled, "class_hierarchy")
        self
      end
      alias enable_class_hierarchy class_hierarchy

      def class_hierarchy?
        @class_hierarchy
      end

      # Enables explicit domain/range handling (disabled by default).
      def domain_range(enabled = true)
        @domain_range = boolean_value!(enabled, "domain_range")
        self
      end
      alias enable_domain_range domain_range
      # rubocop:enable Style/OptionalBooleanParameter

      def domain_range?
        @domain_range
      end

      def policies
        {
          same_as: @same_as,
          class_hierarchy: @class_hierarchy,
          domain_range: @domain_range,
          open_world_identity: false,
        }
      end

      # Warnings describing the risks of the enabled RDF policies.
      def warnings
        list = []
        if @same_as
          list << "owl:sameAs is applied only through the configured " \
                  "closure; open-world identity is never assumed implicitly " \
                  "and merged equivalence classes are reported"
        end
        if @class_hierarchy
          list << "class-hierarchy entailment is applied only through the " \
                  "configured closure"
        end
        if @domain_range
          list << "domain/range entailment is applied only through the " \
                  "configured closure"
        end
        list
      end

      # Applies the configured closure to one dataset (or returns a
      # non-applied closure record when none is configured).
      def apply_closure(input)
        canonical_before = canonical_nquads(input)
        before_dataset = Canon::Rdfc::NQuads.parse(canonical_before)
        before_statements = statement_set(before_dataset)
        unless configured?
          return closure_result(applied: false, before: before_dataset,
                                after: before_dataset,
                                canonical_after: canonical_before,
                                added: [], iterations: 0)
        end

        materialized = invoke_reasoner(before_dataset)
        enforce_quad_bound!(materialized)
        merged = union_datasets(before_dataset, materialized)
        enforce_quad_bound!(merged)
        canonical_after = canonical_nquads(Canon::Rdfc::NQuads.serialize(merged))
        after_dataset = Canon::Rdfc::NQuads.parse(canonical_after)
        added = statement_set(after_dataset).reject do |statement|
          before_statements.include?(statement)
        end
        closure_result(
          applied: true, before: before_dataset, after: after_dataset,
          canonical_after: canonical_after, added: added,
          iterations: 1
        )
      end

      # Runs a term-level RDFC diff with optional closure and validation
      # annotation ingestion.
      #
      # @param first [String, Canon::Rdfc::Dataset] first N-Quads/dataset
      # @param second [String, Canon::Rdfc::Dataset] second N-Quads/dataset
      # @param closure [Boolean, nil] nil applies closure when configured
      # @param validation [Hash, nil] format => validation result pairs
      # @return [DiffResult]
      def diff(first, second, closure: nil, validation: nil)
        apply = closure.nil? ? configured? : closure
        raise RdfPolicyError, "closure option must be a boolean" unless
          [true, false].include?(apply)

        if apply && !configured?
          raise RdfPolicyError,
                "closure was requested but no rdf closure adapter/command is configured"
        end

        first_closure = if apply
                          apply_closure(first)
                        else
                          skipped_closure(first)
                        end
        second_closure = if apply
                           apply_closure(second)
                         else
                           skipped_closure(second)
                         end
        base = Canon::Rdfc.diff(first_closure.nquads, second_closure.nquads)
        report = ingest_validation(validation)
        annotated = annotate(base.differences, report)
        annotations = {}
        unless report.nil?
          annotations[:validation] = {
            conforms: report.valid?,
            issues: report.issues.map(&:to_h),
          }
        end
        if configured?
          annotations[:closure] = {
            applied: first_closure.applied? || second_closure.applied?,
          }
        end
        DiffResult.new(
          differences: annotated,
          base: base,
          closures: [first_closure, second_closure],
          validation: report,
          annotations: annotations,
          policy: @policy.name,
          first_nquads: first_closure.nquads,
          second_nquads: second_closure.nquads,
        )
      end

      # @return [Hash] JSON-ready RDF policy configuration
      def to_h
        hash = {
          closure_configured: configured?,
          same_as: @same_as,
          class_hierarchy: @class_hierarchy,
          domain_range: @domain_range,
        }
        if @closure_config
          hash[:closure] = {
            profile: @closure_config[:profile],
            reasoner: reasoner_label(@closure_config),
            max_iterations: @closure_config[:max_iterations],
            max_quads: @closure_config[:max_quads],
          }
        end
        hash
      end

      private

      def validate_profile!(profile)
        key = profile.to_s.tr("-", "_").downcase.to_sym
        if %i[owl_dl owl_dl_equivalent].include?(key)
          raise UnsupportedReasoningError,
                "OWL-DL entailment is not supported: canon refuses " \
                "unbounded reasoning (use :rdfs or :owl_rl closure)"
        end
        return key if SUPPORTED_PROFILES.include?(key)

        raise UnsupportedReasoningError,
              "Unsupported reasoning profile: #{profile.inspect} " \
              "(expected :rdfs or :owl_rl)"
      end

      def validate_iterations!(value)
        unless value.is_a?(Integer) && value.positive?
          raise RdfPolicyError,
                "max_iterations must be a positive Integer (refuse unbounded " \
                "reasoning), got #{value.inspect}"
        end
        if value > MAX_ITERATION_LIMIT
          raise RdfPolicyError,
                "max_iterations #{value} exceeds the bound " \
                "#{MAX_ITERATION_LIMIT} (refuse unbounded reasoning)"
        end

        value
      end

      def validate_max_quads!(value)
        unless value.is_a?(Integer) && value.positive?
          raise RdfPolicyError,
                "max_quads must be a positive Integer, got #{value.inspect}"
        end
        if value > DEFAULT_MAX_QUADS
          raise RdfPolicyError,
                "max_quads #{value} exceeds the bound #{DEFAULT_MAX_QUADS}"
        end

        value
      end

      def validate_command!(command)
        return if command.is_a?(Array) && !command.empty? &&
          command.all? { |part| part.is_a?(String) && !part.empty? }

        raise RdfPolicyError,
              "reasoner command must be a non-empty Array of non-empty " \
              "strings, got #{command.inspect}"
      end

      def boolean_value!(value, name)
        return value if [true, false].include?(value)

        raise RdfPolicyError,
              "#{name} policy must be true or false, got #{value.inspect}"
      end

      def canonical_nquads(input)
        nquads = input_nquads(input)
        Canon::Rdfc.canonicalize(nquads, native: false)
      end

      def input_nquads(input)
        case input
        when String then input
        when Canon::Rdfc::Dataset
          Canon::Rdfc::NQuads.serialize(input)
        else
          raise RdfPolicyError,
                "RDF dataset input must be an N-Quads String or a " \
                "Canon::Rdfc::Dataset, got #{input.class}"
        end
      end

      def skipped_closure(input)
        canonical = canonical_nquads(input)
        dataset = Canon::Rdfc::NQuads.parse(canonical)
        closure_result(applied: false, before: dataset, after: dataset,
                       canonical_after: canonical, added: [], iterations: 0)
      end

      def closure_result(applied:, before:, after:, canonical_after:, added:,
                         iterations:)
        same_as_merges = @same_as ? same_as_groups(after) : []
        ClosureResult.new(
          applied: applied,
          profile: applied ? @closure_config&.[](:profile) : nil,
          reasoner: applied ? reasoner_label(@closure_config) : nil,
          iterations: iterations,
          max_iterations: @closure_config&.[](:max_iterations),
          before_quads: before.quads.length,
          after_quads: after.quads.length,
          added_quads: added.sort,
          same_as_merges: same_as_merges,
          policies: policies,
          warnings: warnings,
          nquads: canonical_after,
        )
      end

      def reasoner_label(config)
        config[:command] ? "command:#{config[:command].join(' ')}" : "adapter"
      end

      def invoke_reasoner(dataset)
        config = @closure_config
        output = if config[:command]
                   run_command(config[:command], dataset)
                 else
                   call_adapter(config[:adapter], dataset, config[:profile])
                 end
        normalize_reasoner_output(output)
      rescue RdfPolicyError, UnsupportedReasoningError
        raise
      rescue Canon::NQuadsParseError => e
        raise RdfPolicyError, "reasoner returned invalid N-Quads: #{e.message}"
      rescue StandardError => e
        raise RdfPolicyError, "reasoner adapter failed: #{e.class}: #{e.message}"
      end

      def call_adapter(callable, dataset, profile)
        arity = callable.arity
        if arity == 1
          callable.call(dataset)
        elsif arity == 2
          callable.call(dataset, profile)
        else
          callable.call(dataset, profile: profile)
        end
      end

      def run_command(argv, dataset)
        input = Canon::Rdfc::NQuads.serialize(dataset)
        stdout, stderr, status = Open3.capture3(*argv, stdin_data: input)
        unless status.success?
          detail = stderr.to_s.strip
          detail = "exit status #{status.exitstatus}" if detail.empty?
          raise RdfPolicyError, "reasoner command failed: #{detail}"
        end
        stdout
      end

      def normalize_reasoner_output(output)
        case output
        when Canon::Rdfc::Dataset
          validate_quads!(output.quads)
          output
        when String
          Canon::Rdfc::NQuads.parse(output)
        when Array
          validate_quads!(output)
          Canon::Rdfc::Dataset.new(output)
        else
          raise RdfPolicyError,
                "reasoner must return a Dataset, N-Quads String or Array " \
                "of Quads, got #{output.class}"
        end
      end

      def validate_quads!(quads)
        return if quads.all?(Canon::Rdfc::Quad)

        raise RdfPolicyError,
              "reasoner returned a non-Quad element in its dataset"
      end

      def enforce_quad_bound!(dataset)
        return if dataset.quads.length <= @closure_config[:max_quads]

        raise RdfPolicyError,
              "reasoner closure produced #{dataset.quads.length} quads, " \
              "exceeding max_quads #{@closure_config[:max_quads]} " \
              "(refuse unbounded reasoning)"
      end

      def union_datasets(first, second)
        seen = {}
        quads = []
        (first.quads + second.quads).each do |quad|
          key = Canon::Rdfc::NQuads.serialize_quad(quad)
          next if seen.key?(key)

          seen[key] = true
          quads << quad
        end
        Canon::Rdfc::Dataset.new(quads)
      end

      def statement_set(dataset)
        dataset.quads.map do |quad|
          Canon::Rdfc::NQuads.serialize_quad(quad).chomp
        end
      end

      def same_as_groups(dataset)
        parent = {}
        find = lambda do |node|
          parent[node] = node unless parent.key?(node)
          current = node
          current = parent[current] while parent[current] != current
          parent[node] = current
          current
        end
        union = lambda do |left, right|
          left_root = find.call(left)
          right_root = find.call(right)
          parent[right_root] = left_root unless left_root == right_root
        end
        dataset.quads.each do |quad|
          next unless quad.predicate == OWL_SAME_AS
          next unless iri_or_blank?(quad.subject) &&
            iri_or_blank?(quad.object)

          left = term_key(quad.subject)
          right = term_key(quad.object)
          union.call(left, right)
        end
        groups = {}
        parent.each_key do |node|
          root = find.call(node)
          (groups[root] ||= []) << node
        end
        groups.values.select { |nodes| nodes.length > 1 }
          .map(&:sort).sort_by(&:first)
      end

      def iri_or_blank?(term)
        term.is_a?(Canon::Rdfc::Iri) || term.is_a?(Canon::Rdfc::BlankNode)
      end

      def term_key(term)
        Canon::Rdfc::NQuads.serialize_term(term)
      end

      def ingest_validation(validation)
        return nil if validation.nil?

        unless validation.is_a?(Hash)
          raise InvalidValidationError,
                "RDF validation must be a Hash of format => result pairs, " \
                "got #{validation.class}"
        end
        @policy.validation_report(validation)
      end

      def annotate(differences, report)
        issues = report ? report.issues : []
        differences.map do |difference|
          annotations = {}
          matched = issues.select do |issue|
            issue_matches_difference?(issue, difference)
          end
          annotations[:validation] = matched.map(&:to_h) unless matched.empty?
          AnnotatedDifference.new(difference: difference,
                                  annotations: annotations)
        end
      end

      def issue_matches_difference?(issue, difference)
        haystack = difference.statement
        [issue.location, issue.test, issue.code].compact.any? do |needle|
          text = needle.to_s
          next false if text.empty?

          haystack.include?(text)
        end
      end
    end
  end
end
