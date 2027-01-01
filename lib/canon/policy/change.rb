# frozen_string_literal: true

module Canon
  class Policy
    # A single change entering policy classification: a path, a kind
    # (:added, :removed, :changed, ...), before/after values and
    # optional context (facet, key, field, ...).
    class Change
      # @return [String] slash-separated change path
      attr_reader :path
      # @return [Symbol] change kind
      attr_reader :kind
      # @return [Object] value in the first document
      attr_reader :before
      # @return [Object] value in the second document
      attr_reader :after
      # @return [Hash] classification context
      attr_reader :context

      def initialize(path:, kind:, before: nil, after: nil, context: {})
        @path = validate_path(path)
        @kind = normalize_kind(kind)
        @before = before
        @after = after
        @context = validate_context(context)
      end

      # Coerces a Change or Hash to a Change.
      def self.coerce(value)
        case value
        when Change then value
        when Hash then from_hash(value)
        else
          raise InvalidChangeError,
                "Expected a Canon::Policy::Change or Hash, got #{value.class}"
        end
      end

      # Builds a Change from a symbol- or string-keyed Hash.
      def self.from_hash(hash)
        path = fetch_value(hash, :path)
        kind = fetch_value(hash, :kind)
        context = fetch_value(hash, :context)
        new(
          path: path,
          kind: kind,
          before: fetch_value(hash, :before),
          after: fetch_value(hash, :after),
          context: context.nil? ? {} : context,
        )
      end

      def self.fetch_value(hash, key)
        return hash[key] if hash.key?(key)

        hash[key.to_s]
      end
      private_class_method :fetch_value

      # @return [Hash] structured representation
      def to_h
        {
          path: @path,
          kind: @kind,
          before: @before,
          after: @after,
          context: @context.dup,
        }
      end

      def ==(other)
        other.is_a?(Change) && other.path == @path &&
          other.kind == @kind && other.before == @before &&
          other.after == @after && other.context == @context
      end
      alias eql? ==

      def hash
        [self.class, @path, @kind, @before, @after, @context].hash
      end

      private

      def validate_path(path)
        unless path.is_a?(String) || path.is_a?(Symbol)
          raise InvalidChangeError,
                "change path must be a String or Symbol, got #{path.class}"
        end

        text = path.to_s
        raise InvalidChangeError, "change path must not be empty" if text.empty?

        text
      end

      def normalize_kind(kind)
        if kind.nil? || kind.to_s.strip.empty?
          raise InvalidChangeError, "change kind is required"
        end

        kind.to_s.tr("-", "_").downcase.to_sym
      end

      def validate_context(context)
        unless context.is_a?(Hash)
          raise InvalidChangeError,
                "change context must be a Hash, got #{context.class}"
        end

        context.dup
      end
    end

    # A policy's classification of a change: a label, a severity
    # (:info, :warning or :error) and an explanation.
    class ChangeClassification
      SEVERITIES = %i[info warning error].freeze

      SEVERITY_ALIASES = {
        "error" => :error, "err" => :error, "fatal" => :error,
        "fatal-error" => :error, "fatal_error" => :error,
        "warning" => :warning, "warn" => :warning,
        "info" => :info, "notice" => :info, "information" => :info,
        "informational" => :info
      }.freeze

      # @return [String] classification label
      attr_reader :label
      # @return [Symbol] :info, :warning or :error
      attr_reader :severity
      # @return [String, nil] explanation
      attr_reader :explanation

      def initialize(label:, severity: :info, explanation: nil)
        if label.nil? || label.to_s.strip.empty?
          raise InvalidClassificationError,
                "classification label must not be empty"
        end

        @label = label.to_s
        @severity = self.class.normalize_severity(severity)
        @explanation = explanation&.to_s
      end

      # Normalizes a severity spelling to one of {SEVERITIES}.
      def self.normalize_severity(severity)
        return severity if SEVERITIES.include?(severity)

        key = severity.nil? ? "" : severity.to_s.downcase
        SEVERITY_ALIASES.fetch(key) do
          raise InvalidClassificationError,
                "Unsupported severity: #{severity.inspect} " \
                "(expected info, warning or error)"
        end
      end

      # Coerces a ChangeClassification, Hash or String label.
      def self.coerce(value)
        case value
        when ChangeClassification then value
        when Hash then from_hash(value)
        when String, Symbol then new(label: value.to_s)
        else
          raise InvalidClassificationError,
                "Expected ChangeClassification, Hash or String, " \
                "got #{value.class}"
        end
      end

      # Builds a classification from a symbol- or string-keyed Hash.
      def self.from_hash(hash)
        label = fetch_value(hash, :label)
        severity = fetch_value(hash, :severity)
        explanation = fetch_value(hash, :explanation)
        new(
          label: label,
          severity: severity.nil? ? :info : severity,
          explanation: explanation,
        )
      end

      def self.fetch_value(hash, key)
        return hash[key] if hash.key?(key)

        hash[key.to_s]
      end
      private_class_method :fetch_value

      # @return [Hash] structured representation
      def to_h
        {
          label: @label,
          severity: @severity,
          explanation: @explanation,
        }
      end

      def ==(other)
        other.is_a?(ChangeClassification) && other.label == @label &&
          other.severity == @severity &&
          other.explanation == @explanation
      end
      alias eql? ==

      def hash
        [self.class, @label, @severity, @explanation].hash
      end
    end
  end
end
