# frozen_string_literal: true

require "open3"
require "shellwords"

module Canon
  module Profiles
    module Einvoice
      # Shared with the policy layer: the same normalized finding
      # class is used by Canon::Policy validation ingestion and the
      # e-invoicing validation hooks.
      ValidationIssue = Canon::Policy::ValidationIssue

      # The result of {Einvoice.validate}: the well-formedness check plus
      # every ingested validation finding.
      #
      # `sources` lists every check that ran, in order: `:xml`
      # (well-formedness, always), then `:schematron`, `:xsd`, `:custom`
      # and/or `:command` when supplied. `valid?` is true when no issue
      # has severity `:error` (warnings and infos do not invalidate).
      # `exit_code` is 0 when valid, 1 otherwise.
      class ValidationReport
        # @return [Symbol, nil] concrete invoice profile, nil if malformed
        attr_reader :profile
        # @return [Array<Symbol>] checks that ran
        attr_reader :sources
        # @return [Array<ValidationIssue>] all findings in source order
        attr_reader :issues

        def initialize(profile:, sources:, issues:)
          @profile = profile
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

        # @return [Integer] CI exit code: 0 valid, 1 invalid
        def exit_code
          valid? ? 0 : 1
        end

        # @return [Hash] structured representation
        def to_h
          {
            profile: @profile,
            valid: valid?,
            exit_code: exit_code,
            sources: @sources,
            issues: @issues.map(&:to_h),
          }
        end

        # @return [Boolean] value equality
        def ==(other)
          other.is_a?(ValidationReport) && other.to_h == to_h
        end
        alias eql? ==

        # @return [Integer] value hash
        def hash
          [self.class, to_h].hash
        end
      end

      # Validation-result ingestion for {Einvoice.validate}.
      #
      # Accepted external shapes:
      #
      # * `schematron_result:` — SVRL XML (a `schematron-output` root, or
      #   a fragment containing `failed-assert`/`successful-report`
      #   elements: `location`, `test`, `role`, `id` attributes and a
      #   `text` child), or a Hash/Array of structured issues
      #   (`failed_asserts`, `reports`, `issues`/`errors`, or a single
      #   issue hash with `message`/`text`, `severity`/`role`, `location`,
      #   `line`, `column`, `test`, `code`).
      # * `xsd_result:` — `true`/`false`, a Hash (`valid:`, `errors:`/
      #   `issues:`/`messages:`) or issue hash, an Array of issues, or a
      #   String of xmllint-style error lines.
      # * `validators:` — Proc/Method callables receiving the parsed
      #   {Document} and returning nil/true/[], false, a String, a Hash,
      #   a {ValidationIssue}, or an Array of those.
      # * `command:` — an argv Array or command-line String run with the
      #   XML on stdin. An SVRL stdout stream is ingested; a non-zero exit
      #   with non-SVRL output produces error issues from stderr/stdout
      #   lines.
      module Validation
        # SVRL namespace.
        SVRL_NS = "http://purl.oclc.org/dsdl/svrl"

        # Element names that make an XML result SVRL.
        SVRL_ASSERT_ELEMENTS = %w[failed-assert successful-report].freeze

        module_function

        # Runs validation and returns a {ValidationReport}. Malformed XML
        # becomes an `:xml` error issue rather than raising (profile
        # mismatches still raise).
        def validate(input, profile: :auto, schematron_result: nil,
                     xsd_result: nil, validators: [], command: nil,
                     policy: nil)
          active_policy = Einvoice.resolve_policy(policy)
          sources = [:xml]
          issues = []
          document = parse_document(input, profile, issues)
          unless schematron_result.nil?
            sources << :schematron
            issues.concat(ingest_schematron(schematron_result,
                                            source: :schematron,
                                            policy: active_policy))
          end
          unless xsd_result.nil?
            sources << :xsd
            issues.concat(ingest_xsd(xsd_result, policy: active_policy))
          end
          callables = normalize_validators(validators)
          unless callables.empty?
            sources << :custom
            if document
              issues.concat(run_validators(callables, document,
                                           policy: active_policy))
            end
          end
          unless command.nil?
            sources << :command
            xml_text = document ? document.xml : input
            issues.concat(run_command(command, xml_text,
                                      policy: active_policy))
          end
          ValidationReport.new(profile: document&.profile,
                               sources: sources, issues: issues)
        end

        def parse_document(input, profile, issues)
          return input if input.is_a?(Document)

          Document.parse(input, profile: profile)
        rescue Canon::ValidationError => e
          issues << ValidationIssue.new(
            source: :xml, severity: :error, message: e.message,
            line: e.line, column: e.column
          )
          nil
        end

        def normalize_validators(validators)
          return [] if validators.nil?

          list = validators.is_a?(Array) ? validators.compact : [validators]
          list.each do |callable|
            next if callable.is_a?(Proc) || callable.is_a?(Method)

            raise InvalidValidationResultError,
                  "Validator must be a callable (Proc or Method), got " \
                  "#{callable.class}"
          end
          list
        end

        def run_validators(callables, document, policy:)
          callables.flat_map do |callable|
            normalize_custom_result(callable.call(document), policy: policy)
          end
        end

        def normalize_custom_result(result, source: :custom, policy: nil)
          active_policy = Einvoice.resolve_policy(policy)
          case result
          when nil, true then []
          when false
            [issue_from_message("validator returned false", source)]
          when ValidationIssue then [result]
          when Array
            result.flat_map do |item|
              normalize_custom_result(item, source: source,
                                            policy: active_policy)
            end
          when Hash
            ingest_custom_hash(result, source, policy: active_policy)
          when String
            [issue_from_message(result, source)]
          else
            raise InvalidValidationResultError,
                  "Unsupported validator result: #{result.class}"
          end
        end

        def ingest_custom_hash(hash, source, policy:)
          issues = hash_value(hash, :issues, :errors)
          unless issues.nil?
            return ingest_issue_list(issues, source, policy: policy)
          end

          valid = hash_value(hash, :valid)
          if valid == false
            return [issue_from_message("validator returned valid: false",
                                       source)]
          end
          return [] if hash.empty? || valid == true

          unless issue_hash?(hash)
            raise InvalidValidationResultError,
                  "Unsupported validator result hash keys: " \
                  "#{hash.keys.map(&:to_s).sort.join(', ')}"
          end

          [issue_from_hash(hash, source: source)]
        end

        # Delegates SVRL ingestion to the active policy's :svrl ingester,
        # mapping policy ingestion failures to the e-invoicing error.
        def ingest_schematron(result, source: :schematron, policy: nil)
          active_policy = Einvoice.resolve_policy(policy)
          active_policy.ingest_validation(:svrl, result, source: source)
        rescue Canon::Policy::InvalidValidationError => e
          raise InvalidValidationResultError, e.message
        end

        # Delegates XSD result ingestion to the active policy's :xsd
        # ingester, mapping policy ingestion failures to the e-invoicing
        # error.
        def ingest_xsd(result, policy: nil)
          active_policy = Einvoice.resolve_policy(policy)
          active_policy.ingest_validation(:xsd, result, source: :xsd)
        rescue Canon::Policy::InvalidValidationError => e
          raise InvalidValidationResultError, e.message
        end

        def ingest_issue_list(list, source, default_severity: :error,
                              policy: nil)
          items = list.is_a?(Array) ? list : [list]
          items.flat_map do |item|
            issues_from_item(item, source: source,
                                   default_severity: default_severity,
                                   policy: policy)
          end
        end

        def issues_from_item(item, source:, default_severity: :error,
                             policy: nil)
          case item
          when ValidationIssue then [item]
          when String
            if item.strip.start_with?("<")
              ingest_svrl(item, source: source, policy: policy)
            else
              [issue_from_message(item, source, default_severity)]
            end
          when Hash
            [issue_from_hash(item, source: source,
                                   default_severity: default_severity)]
          else
            raise InvalidValidationResultError,
                  "Unsupported validation issue: #{item.class}"
          end
        end

        def issue_from_message(message, source, severity = :error)
          ValidationIssue.new(source: source, severity: severity,
                              message: message)
        end

        def issue_from_hash(hash, source:, default_severity: :error)
          severity = hash_value(hash, :severity, :role, :level) ||
            default_severity
          location = hash_value(hash, :location, :path, :context, :xpath)
          test = hash_value(hash, :test)
          message = hash_value(hash, :message, :text, :description, :detail)
          if message.nil? || message.to_s.strip.empty?
            message = test || location || "(no message)"
          end
          ValidationIssue.new(
            source: hash_value(hash, :source) || source,
            severity: severity,
            message: message.to_s,
            location: location,
            line: hash_value(hash, :line),
            column: hash_value(hash, :column),
            test: test,
            code: hash_value(hash, :code, :id),
          )
        end

        def issue_hash?(hash)
          !hash_value(hash, :message, :text, :test, :severity, :role,
                      :location, :line, :column).nil?
        end

        def hash_value(hash, *keys)
          keys.each do |key|
            return hash[key] if hash.key?(key)

            string_key = key.to_s
            return hash[string_key] if hash.key?(string_key)
          end
          nil
        end

        def ingest_svrl(xml, source:, policy: nil)
          ingest_schematron(xml, source: source, policy: policy)
        end

        def svrl_output?(text)
          Canon::Policy::ValidationIngestion.svrl_output?(text)
        end

        def run_command(command, xml, policy: nil)
          argv = command_argv(command)
          raise InvalidValidationResultError, "Validator command is empty" if
            argv.empty?

          stdout, stderr, status = Open3.capture3(
            *argv, stdin_data: xml.to_s
          )
          issues = []
          if svrl_output?(stdout)
            issues.concat(ingest_svrl(stdout, source: :command,
                                              policy: policy))
            if !status.success? &&
                issues.none? { |issue| issue.source == :command && issue.error? }
              issues.concat(command_failure_issues(stderr, status))
            end
          elsif !status.success?
            issues.concat(command_failure_issues(
                            [stderr, stdout].reject { |t| t.to_s.empty? }.join("\n"),
                            status,
                          ))
          end
          issues
        rescue SystemCallError => e
          raise InvalidValidationResultError,
                "Validator command could not be started: #{argv&.first} " \
                "(#{e.message})"
        end

        def command_argv(command)
          case command
          when Array then command.map(&:to_s)
          when String then Shellwords.split(command)
          when Proc, Method
            raise InvalidValidationResultError,
                  "Callable validators belong in validators:, not command:"
          else
            raise InvalidValidationResultError,
                  "Unsupported validator command: #{command.class}"
          end
        end

        def command_failure_issues(text, status)
          lines = text.to_s.split("\n").map(&:strip).reject(&:empty?)
          if lines.empty?
            return [ValidationIssue.new(
              source: :command, severity: :error,
              message: "validator command failed with exit status " \
                       "#{status.exitstatus}"
            )]
          end
          lines.map do |line|
            ValidationIssue.new(source: :command, severity: :error,
                                message: line)
          end
        end
      end
    end
  end
end
