# frozen_string_literal: true

module Canon
  # Application policy/profile layer over Canon's schema-level
  # primitives (moxml/canon#549).
  #
  # Canon's core guarantees schema-level structure, types, identity
  # declarations and compatibility primitives. Domain-specific policy
  # belongs in a Policy: selectors that identify aligned items, typed
  # value comparators and tolerances, ignored or included paths, change
  # classification labels/severities/explanations, validation-result
  # ingestion (Schematron SVRL, XSD, JSON Schema) and schema-version
  # direction. Policies are registered by name and can be derived from a
  # reference profile (see Canon::Profiles::Einvoice.policy).
  class Policy
    autoload :Change, "canon/policy/change"
    autoload :ChangeClassification, "canon/policy/change"
    autoload :Comparator, "canon/policy/comparator"
    autoload :Identity, "canon/policy/identity"
    autoload :Rdf, "canon/policy/rdf"
    autoload :SchemaVersion, "canon/policy/schema_version"
    autoload :ValidationIngestion, "canon/policy/validation_ingestion"
    autoload :ValidationIssue, "canon/policy/validation"
    autoload :ValidationReport, "canon/policy/validation"

    # Base error class for the policy layer.
    class Error < Canon::Error; end

    # Raised when a policy name is unknown in the registry.
    class UnknownPolicyError < Error; end

    # Raised when registering a policy whose name already exists.
    class DuplicatePolicyError < Error; end

    # Raised when a policy or selector argument is invalid.
    class InvalidPolicyError < Error; end

    # Raised when an identity selector name is unknown.
    class UnknownIdentityError < Error; end

    # Raised when a comparator name is unknown.
    class UnknownComparatorError < Error; end

    # Raised when a comparator callable is invalid.
    class InvalidComparatorError < Error; end

    # Raised when a tolerance is negative, non-numeric or not finite.
    class InvalidToleranceError < Error; end

    # Raised when an ignore/include path pattern is invalid.
    class InvalidPathError < Error; end

    # Raised when change or classification input is invalid.
    class InvalidChangeError < Error; end

    # Raised when a change classification is invalid.
    class InvalidClassificationError < Error; end

    # Raised when a schema version name is unknown.
    class UnknownSchemaVersionError < Error; end

    # Raised when a schema version definition or direction is invalid.
    class InvalidSchemaVersionError < Error; end

    # Raised when validation-result ingestion input is invalid.
    class InvalidValidationError < Error; end

    # Raised when a validation-result format has no ingester.
    class UnsupportedValidationFormatError < Error; end

    # Raised for invalid RDF policy configuration or closure application.
    class RdfPolicyError < Error; end

    # Raised when an unsupported or unbounded reasoning profile is asked
    # for (for example OWL-DL).
    class UnsupportedReasoningError < RdfPolicyError; end

    class << self
      # Registers a policy under its name. Accepts a built Policy,
      # or a name plus optional base policy and block:
      #
      #   Canon::Policy.register(:custom, base: :einvoice) do |policy|
      #     policy.ignore_paths "header/notes"
      #   end
      #
      # @return [Policy] the registered policy
      # @raise [DuplicatePolicyError] name already registered
      def register(policy = nil, name: nil, label: nil, description: nil,
                   base: nil, replace: false)
        if policy.is_a?(Policy)
          store_policy(policy, replace: replace)
        else
          policy_name = name || policy
          raise InvalidPolicyError, "policy name is required" if policy_name.nil?

          built = new(policy_name, label: label, description: description,
                                   base: base) do |instance|
            yield instance if block_given?
          end
          store_policy(built, replace: replace)
        end
      end

      # Looks up a registered policy by name.
      #
      # @raise [UnknownPolicyError] unknown name
      def fetch(name)
        key = normalize_name(name)
        registry.fetch(key) do
          raise UnknownPolicyError, "Unknown policy: #{name.inspect}"
        end
      end
      alias [] fetch

      # True when a policy name is registered.
      def registered?(name)
        registry.key?(normalize_name(name))
      end

      # Registered policy names in registration order.
      def names
        registry.keys
      end

      # Removes a registered policy. Primarily useful for test isolation.
      def unregister(name)
        registry.delete(normalize_name(name))
      end

      # Normalizes a policy name to a symbol.
      def normalize_name(name)
        text = name.to_s.strip
        raise InvalidPolicyError, "policy name must not be empty" if text.empty?

        text.tr("-", "_").downcase.to_sym
      end

      private

      def registry
        @registry ||= {}
      end

      def store_policy(policy, replace:)
        if registry.key?(policy.name) && !replace
          raise DuplicatePolicyError,
                "Policy already registered: #{policy.name.inspect}"
        end

        registry[policy.name] = policy
      end
    end

    # @return [Symbol] normalized policy name
    attr_reader :name
    # @return [String] human-readable label
    attr_reader :label
    # @return [String, nil] description
    attr_reader :description
    # @return [ChangeClassification, nil] configured default classification
    attr_reader :default_classification

    # @return [Array<Identity>] identity definitions
    def identity_definitions
      @identities.values
    end

    # @return [Hash{Symbol => Proc, Method}] comparator callables
    def comparator_definitions
      @comparators.dup
    end

    # @return [Array<String, Regexp, Proc>] ignore path patterns
    def ignore_patterns
      @ignore_patterns.dup
    end

    # @return [Array<String, Regexp, Proc>] include path patterns
    def include_patterns
      @include_patterns.dup
    end

    # @return [Array<Proc, Method>] change classification hooks
    def classification_hooks
      @classification_hooks.dup
    end

    # @return [Hash{Symbol => Proc, Method}] custom validation ingesters
    def validation_ingesters
      @validation_ingesters.dup
    end

    # @return [Array<SchemaVersion>] schema versions in definition order
    def schema_version_definitions
      @schema_versions.values
    end

    # Creates a policy. A base policy (or registered policy name) copies
    # its identities, comparators, paths, classifiers, validation
    # ingesters and schema versions before the block runs.
    def initialize(name, label: nil, description: nil, base: nil)
      @name = self.class.normalize_name(name)
      @label = label || @name.to_s
      @description = description
      @identities = {}
      @comparators = {}
      @ignore_patterns = []
      @include_patterns = []
      @classification_hooks = []
      @default_classification = nil
      @validation_ingesters = {}
      @schema_versions = {}
      @rdf = nil
      install_builtin_comparators
      apply_base(base) unless base.nil?
      yield self if block_given?
    end

    # Creates a derived policy (not registered unless +register: true+).
    def derive(name = nil, label: nil, description: nil, register: false)
      derived_name = name || :"#{@name}_derived"
      derived = self.class.new(
        derived_name, label: label || @label,
                      description: description || @description,
                      base: self
      ) do |instance|
        yield instance if block_given?
      end
      self.class.register(derived) if register
      derived
    end

    # -- Identity selectors -------------------------------------------

    # Registers an identity selector callable returning an alignment key
    # for a domain item (line, party, operation, ...).
    def identity(name, selector = nil, &block)
      callable = selector || block
      unless callable.is_a?(Proc) || callable.is_a?(Method)
        raise InvalidPolicyError,
              "identity selector must be a Proc or Method"
      end

      key = normalize_key(name)
      @identities[key] = Identity.new(key, callable)
      self
    end

    # @return [Array<Symbol>] registered identity selector names
    def identity_names
      @identities.keys
    end

    # True when an identity selector is registered.
    def identity?(name)
      @identities.key?(normalize_key(name))
    end

    # Applies a registered identity selector to +node+.
    #
    # @raise [UnknownIdentityError] unknown selector name
    def select_identity(name, node)
      key = normalize_key(name)
      identity = @identities.fetch(key) do
        raise UnknownIdentityError,
              "Unknown identity selector: #{name.inspect}"
      end
      identity.call(node)
    end

    # -- Comparators ---------------------------------------------------

    # Registers a typed value comparator. The callable receives
    # `(before, after, tolerance:, context:)` and returns a truthy value
    # when the two values are equivalent.
    def comparator(name, callable = nil, &block)
      target = callable || block
      unless target.is_a?(Proc) || target.is_a?(Method)
        raise InvalidComparatorError,
              "comparator must be a Proc or Method"
      end

      @comparators[normalize_key(name)] = target
      self
    end

    # @return [Array<Symbol>] registered comparator names
    def comparator_names
      @comparators.keys
    end

    # True when a comparator is registered.
    def comparator?(name)
      @comparators.key?(normalize_key(name))
    end

    # Compares two values with a registered comparator.
    #
    # @raise [UnknownComparatorError] unknown comparator name
    def compare_values(name, before, after, tolerance: nil, context: nil)
      key = normalize_key(name)
      callable = @comparators.fetch(key) do
        raise UnknownComparatorError,
              "Unknown comparator: #{name.inspect}"
      end
      callable.call(before, after, tolerance: tolerance, context: context)
    end

    # -- Ignore / include paths ---------------------------------------

    # Adds path patterns excluded from policy comparisons. A pattern is
    # an exact string, a glob (`party/*/name`, `totals/*`), a Regexp or
    # a Proc receiving the path and returning truthy to match.
    def ignore_paths(*patterns)
      append_patterns(@ignore_patterns, patterns)
      self
    end
    alias ignore_path ignore_paths

    # Adds path patterns restricting comparisons to matching paths.
    # When no include patterns are registered every non-ignored path is
    # included.
    def include_paths(*patterns)
      append_patterns(@include_patterns, patterns)
      self
    end
    alias include_path include_paths

    # True when +path+ matches any ignore pattern.
    def ignored?(path)
      text = normalize_path(path)
      @ignore_patterns.any? { |pattern| match_path?(pattern, text) }
    end

    # True when +path+ is allowed by the include patterns (all paths when
    # no include pattern is registered).
    def included?(path)
      text = normalize_path(path)
      return true if @include_patterns.empty?

      @include_patterns.any? { |pattern| match_path?(pattern, text) }
    end

    # True when +path+ is neither ignored nor excluded by include paths.
    def allowed_path?(path)
      text = normalize_path(path)
      !ignored?(text) && included?(text)
    end

    # -- Change classification ----------------------------------------

    # Removes all registered classification hooks (useful when deriving
    # a policy that replaces the base profile's classification).
    def clear_classifiers
      @classification_hooks = []
      self
    end

    # Registers a classification hook. Hooks run in registration order,
    # receive a {Change}, and return a {ChangeClassification}, a Hash
    # (`label:`, `severity:`, `explanation:`), a String (label), or nil
    # to defer to the next hook. The first non-nil result wins.
    def classifier(callable = nil, &block)
      target = callable || block
      unless target.is_a?(Proc) || target.is_a?(Method)
        raise InvalidClassificationError,
              "classification hook must be a Proc or Method"
      end

      @classification_hooks << target
      self
    end

    # Sets the fallback classification used when no hook matches.
    def set_default_classification(label: "change", severity: :info,
                                   explanation: nil)
      @default_classification = ChangeClassification.new(
        label: label, severity: severity, explanation: explanation,
      )
      self
    end

    # Classifies a change with the registered hooks.
    #
    # @param change [Change, Hash] the change to classify
    # @return [ChangeClassification]
    def classify(change)
      normalized = Change.coerce(change)
      @classification_hooks.each do |hook|
        result = hook.call(normalized)
        next if result.nil?

        return ChangeClassification.coerce(result)
      end
      @default_classification ||
        ChangeClassification.new(label: normalized.kind.to_s,
                                 severity: :info, explanation: nil)
    end

    # -- Validation-result ingestion ---------------------------------

    # Registers or overrides a validation-result ingester. The callable
    # receives `(result, source)` and returns a ValidationIssue, Hash,
    # String, Array of those, or nil. Built-in formats are `:svrl`,
    # `:xsd` and `:json_schema`.
    def validation_ingester(format, callable = nil, &block)
      target = callable || block
      unless target.is_a?(Proc) || target.is_a?(Method)
        raise InvalidValidationError,
              "validation ingester must be a Proc or Method"
      end

      @validation_ingesters[normalize_key(format)] = target
      self
    end

    # @return [Array<Symbol>] custom validation ingester format names
    def validation_ingester_names
      @validation_ingesters.keys
    end

    # Ingests an external validation result and returns normalized
    # ValidationIssue entries.
    #
    # @param format [Symbol, String] `:svrl`, `:xsd`, `:json_schema` or
    #   a custom registered format
    # @param result [Object] the external result
    # @param source [Symbol, nil] issue source symbol (defaults to format)
    # @return [Array<ValidationIssue>]
    def ingest_validation(format, result, source: nil)
      key = normalize_key(format)
      source_value = source.nil? ? key : source.to_s.to_sym
      custom = @validation_ingesters[key]
      if custom
        issues = custom.call(result, source_value)
        ValidationIngestion.normalize_issues(issues, source: source_value)
      else
        ValidationIngestion.ingest(key, result, source: source_value)
      end
    end

    # Ingests named validation results into one report.
    #
    #   policy.validation_report(
    #     svrl: svrl_xml,
    #     xsd: { valid: true },
    #     json_schema: { valid: false, errors: [...] }
    #   )
    #
    # @param inputs [Hash, nil] format => result pairs
    # @param kwargs [Hash] additional format => result pairs
    # @return [ValidationReport]
    def validation_report(inputs = nil, **kwargs)
      if !inputs.nil? && !inputs.is_a?(Hash)
        raise InvalidValidationError,
              "validation_report inputs must be a Hash, got #{inputs.class}"
      end

      entries = (inputs || {}).merge(kwargs)
      sources = []
      issues = []
      entries.each do |format, result|
        key = normalize_key(format)
        issues.concat(ingest_validation(key, result, source: key))
        sources << key
      end
      ValidationReport.new(policy: @name, sources: sources, issues: issues)
    end

    # -- RDF semantics policy hooks -----------------------------------

    # @return [Canon::Policy::Rdf] this policy's RDF semantics hooks
    def rdf
      @rdf ||= Rdf.new(self)
    end

    # Configures the optional RDF closure/materialization step before
    # diff. Profiles are :rdfs or :owl_rl; OWL-DL and unbounded
    # reasoning are refused. The adapter callable or external command
    # must return a closed dataset.
    def rdf_closure(profile: :rdfs, adapter: nil, command: nil,
                    max_iterations: Rdf::DEFAULT_MAX_ITERATIONS,
                    max_quads: Rdf::DEFAULT_MAX_QUADS, &block)
      rdf.closure(profile: profile, adapter: adapter, command: command,
                  max_iterations: max_iterations, max_quads: max_quads,
                  &block)
      self
    end

    # Enables or disables explicit owl:sameAs policy (disabled by
    # default — open-world identity is never applied implicitly).
    # rubocop:disable Style/OptionalBooleanParameter
    def rdf_same_as(enabled = true)
      rdf.same_as(enabled)
      self
    end

    # Enables or disables the explicit class-hierarchy policy.
    def rdf_class_hierarchy(enabled = true)
      rdf.class_hierarchy(enabled)
      self
    end

    # Enables or disables the explicit domain/range policy.
    def rdf_domain_range(enabled = true)
      rdf.domain_range(enabled)
      self
    end
    # rubocop:enable Style/OptionalBooleanParameter

    # Runs a policy-routed RDF diff: optional closure before the
    # term-level RDFC-1.0 diff, validation-result ingestion and diff
    # annotations.
    def rdf_diff(first, second, closure: nil, validation: nil)
      rdf.diff(first, second, closure: closure, validation: validation)
    end

    # -- Schema version policy / direction ----------------------------

    # Declares a schema version and its allowed direction:
    # `:source` (old/input), `:target` (new/output) or `:both`.
    def schema_version(name, direction: :both, label: nil)
      key = SchemaVersion.normalize_name(name)
      version = SchemaVersion.new(name: key, direction: direction,
                                  label: label)
      @schema_versions[key] = version
      self
    end

    # @return [Array<SchemaVersion>] declared versions in order
    def schema_versions
      @schema_versions.values
    end

    # @return [Array<Symbol>] declared schema version names
    def schema_version_names
      @schema_versions.keys
    end

    # True when a schema version is declared.
    def schema_version?(name)
      @schema_versions.key?(normalize_key(name))
    end

    # Looks up a declared schema version.
    #
    # @raise [UnknownSchemaVersionError] unknown version name
    def schema_version_for(name)
      key = normalize_key(name)
      @schema_versions.fetch(key) do
        raise UnknownSchemaVersionError,
              "Unknown schema version: #{name.inspect}"
      end
    end

    # The declared direction for a schema version.
    def direction_for(name)
      schema_version_for(name).direction
    end

    # True when the schema version permits +direction+. A version
    # declared `:both` permits `:source` and `:target`; a query of
    # `:both` is allowed only by a `:both` version.
    def allowed_direction?(name, direction)
      version = schema_version_for(name)
      requested = SchemaVersion.normalize_direction(direction)
      return version.direction == :both if requested == :both

      [:both, requested].include?(version.direction)
    end

    # @return [Hash] JSON-ready policy description
    def to_h
      {
        name: @name,
        label: @label,
        description: @description,
        identities: identity_names,
        comparators: comparator_names,
        ignore_paths: @ignore_patterns.map(&:to_s),
        include_paths: @include_patterns.map(&:to_s),
        schema_versions: schema_versions.map(&:to_h),
      }.tap do |hash|
        if rdf.configured? || rdf.same_as? || rdf.class_hierarchy? ||
            rdf.domain_range?
          hash[:rdf] = rdf.to_h
        end
      end
    end

    private

    def install_builtin_comparators
      @comparators[:string] = Comparator.string
      @comparators[:decimal] = Comparator.decimal
    end

    def apply_base(base)
      source = base.is_a?(Policy) ? base : self.class.fetch(base)
      source.identity_definitions.each do |identity|
        @identities[identity.name] = identity
      end
      source.comparator_definitions.each do |key, callable|
        @comparators[key] = callable
      end
      @ignore_patterns = source.ignore_patterns
      @include_patterns = source.include_patterns
      @classification_hooks = source.classification_hooks
      @default_classification = source.default_classification
      @validation_ingesters = source.validation_ingesters
      source.schema_version_definitions.each do |version|
        @schema_versions[version.name] = version
      end
      @rdf = Rdf.new(self, source: source.rdf)
    end

    def normalize_key(value)
      text = value.to_s.strip
      raise InvalidPolicyError, "name must not be empty" if text.empty?

      text.tr("-", "_").downcase.to_sym
    end

    def append_patterns(collection, patterns)
      patterns.flatten.each do |pattern|
        unless pattern.is_a?(String) || pattern.is_a?(Regexp) ||
            pattern.is_a?(Proc)
          raise InvalidPathError,
                "path pattern must be a String, Regexp or Proc, " \
                "got #{pattern.class}"
        end
        raise InvalidPathError, "path pattern must not be empty" if
          pattern.is_a?(String) && pattern.empty?

        collection << pattern
      end
    end

    def normalize_path(path)
      unless path.is_a?(String) || path.is_a?(Symbol)
        raise InvalidPathError,
              "path must be a String or Symbol, got #{path.class}"
      end

      text = path.to_s
      raise InvalidPathError, "path must not be empty" if text.empty?

      text
    end

    def match_path?(pattern, text)
      case pattern
      when String
        File.fnmatch(pattern, text,
                     File::FNM_PATHNAME | File::FNM_EXTGLOB)
      when Regexp
        pattern.match?(text)
      when Proc
        pattern.call(text) ? true : false
      end
    end
  end
end
