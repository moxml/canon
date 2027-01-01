# frozen_string_literal: true

module Canon
  class Policy
    # One normalized validation finding, regardless of which external
    # source produced it (well-formedness, Schematron SVRL, XSD, JSON
    # Schema, a validator callable, or an external validator command).
    class ValidationIssue
      # Allowed severities.
      SEVERITIES = %i[error warning info].freeze

      # External severity/role spellings mapped to canon severities.
      SEVERITY_ALIASES = {
        "error" => :error, "err" => :error, "fatal" => :error,
        "fatal-error" => :error, "fatal_error" => :error,
        "warning" => :warning, "warn" => :warning,
        "info" => :info, "information" => :info,
        "informational" => :info
      }.freeze

      # @return [Symbol] issue source (e.g. :svrl, :schematron, :xsd,
      #   :json_schema, :custom, :command)
      attr_reader :source
      # @return [Symbol] :error, :warning or :info
      attr_reader :severity
      # @return [String] the finding message
      attr_reader :message
      # @return [String, nil] SVRL location or equivalent path
      attr_reader :location
      # @return [Integer, nil] source line, when known
      attr_reader :line
      # @return [Integer, nil] source column, when known
      attr_reader :column
      # @return [String, nil] Schematron test or keyword expression
      attr_reader :test
      # @return [String, nil] rule/assert identifier, when known
      attr_reader :code

      # Normalizes a severity spelling to one of {SEVERITIES}.
      def self.normalize_severity(severity, default: :error)
        return severity if SEVERITIES.include?(severity)

        key = severity.nil? ? "" : severity.to_s.downcase
        SEVERITY_ALIASES.fetch(key, default)
      end

      def initialize(source:, message:, severity: :error, location: nil,
                     line: nil, column: nil, test: nil, code: nil)
        @source = source.to_s.to_sym
        @severity = self.class.normalize_severity(severity)
        @message = message.to_s
        @location = location
        @line = line
        @column = column
        @test = test
        @code = code
      end

      def error?
        @severity == :error
      end

      def warning?
        @severity == :warning
      end

      def info?
        @severity == :info
      end

      # @return [Hash] structured representation
      def to_h
        {
          source: @source,
          severity: @severity,
          message: @message,
          location: @location,
          line: @line,
          column: @column,
          test: @test,
          code: @code,
        }
      end

      # @return [Boolean] value equality
      def ==(other)
        other.is_a?(ValidationIssue) && other.to_h == to_h
      end
      alias eql? ==

      # @return [Integer] value hash
      def hash
        [self.class, to_h].hash
      end
    end

    # The result of a policy's validation-result ingestion: the policy
    # name, the source formats that ran, and every ingested finding.
    class ValidationReport
      # @return [Symbol] policy name
      attr_reader :policy
      # @return [Array<Symbol>] formats/sources that ran
      attr_reader :sources
      # @return [Array<ValidationIssue>] findings in source order
      attr_reader :issues

      def initialize(policy:, sources:, issues:)
        @policy = policy
        @sources = sources
        @issues = issues
      end

      # @return [Boolean] true when no error-severity issue exists
      def valid?
        @issues.none?(&:error?)
      end

      # @return [Array<ValidationIssue>] error-severity issues
      def errors
        @issues.select(&:error?)
      end

      # @return [Array<ValidationIssue>] warning-severity issues
      def warnings
        @issues.select(&:warning?)
      end

      # @return [Array<ValidationIssue>] info-severity issues
      def infos
        @issues.select(&:info?)
      end

      # @return [Integer] exit code: 0 valid, 1 invalid
      def exit_code
        valid? ? 0 : 1
      end

      # @return [Hash] structured representation
      def to_h
        {
          policy: @policy,
          valid: valid?,
          exit_code: exit_code,
          sources: @sources,
          issues: @issues.map(&:to_h),
        }
      end

      def ==(other)
        other.is_a?(ValidationReport) && other.to_h == to_h
      end
      alias eql? ==

      def hash
        [self.class, to_h].hash
      end
    end
  end
end
