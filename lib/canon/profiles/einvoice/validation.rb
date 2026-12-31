# frozen_string_literal: true

require "open3"
require "shellwords"

module Canon
  module Profiles
    module Einvoice
      # One normalized validation finding, regardless of which external
      # source produced it (well-formedness, Schematron SVRL, XSD,
      # a validator callable, or an external validator command).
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

        # @return [Symbol] :xml, :schematron, :xsd, :custom or :command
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
        # @return [String, nil] Schematron test expression, when known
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
                     xsd_result: nil, validators: [], command: nil)
          sources = [:xml]
          issues = []
          document = parse_document(input, profile, issues)
          unless schematron_result.nil?
            sources << :schematron
            issues.concat(ingest_schematron(schematron_result,
                                            source: :schematron))
          end
          unless xsd_result.nil?
            sources << :xsd
            issues.concat(ingest_xsd(xsd_result))
          end
          callables = normalize_validators(validators)
          unless callables.empty?
            sources << :custom
            issues.concat(run_validators(callables, document)) if document
          end
          unless command.nil?
            sources << :command
            xml_text = document ? document.xml : input
            issues.concat(run_command(command, xml_text))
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

        def run_validators(callables, document)
          callables.flat_map do |callable|
            normalize_custom_result(callable.call(document))
          end
        end

        def normalize_custom_result(result, source: :custom)
          case result
          when nil, true then []
          when false
            [issue_from_message("validator returned false", source)]
          when ValidationIssue then [result]
          when Array
            result.flat_map do |item|
              normalize_custom_result(item, source: source)
            end
          when Hash then ingest_custom_hash(result, source)
          when String then [issue_from_message(result, source)]
          else
            raise InvalidValidationResultError,
                  "Unsupported validator result: #{result.class}"
          end
        end

        def ingest_custom_hash(hash, source)
          issues = hash_value(hash, :issues, :errors)
          return ingest_issue_list(issues, source) unless issues.nil?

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

        def ingest_schematron(result, source: :schematron)
          case result
          when ValidationIssue then [result]
          when String
            if result.strip.start_with?("<")
              ingest_svrl(result, source: source)
            else
              [issue_from_message(result, source)]
            end
          when Hash then ingest_schematron_hash(result, source)
          when Array
            result.flat_map do |item|
              ingest_schematron(item, source: source)
            end
          else
            raise InvalidValidationResultError,
                  "Unsupported Schematron result: #{result.class}"
          end
        end

        def ingest_schematron_hash(hash, source)
          issues = []
          %i[failed_asserts failed_assertions].each do |key|
            list = hash_value(hash, key)
            next if list.nil?

            issues.concat(ingest_issue_list(list, source,
                                            default_severity: :error))
          end
          reports = hash_value(hash, :reports)
          unless reports.nil?
            issues.concat(ingest_issue_list(reports, source,
                                            default_severity: :info))
          end
          list = hash_value(hash, :issues, :errors)
          issues.concat(ingest_issue_list(list, source)) unless list.nil?
          return issues unless issues.empty?

          return [] if hash.empty? || hash_value(hash, :valid) == true
          if issue_hash?(hash)
            return [issue_from_hash(hash, source: source)]
          end

          raise InvalidValidationResultError,
                "Unsupported Schematron result hash keys: " \
                "#{hash.keys.map(&:to_s).sort.join(', ')}"
        end

        def ingest_xsd(result)
          case result
          when true then []
          when false, nil
            [issue_from_message("XSD validation failed", :xsd)]
          when String then xsd_string(result)
          when Hash then xsd_hash(result)
          when Array
            result.flat_map do |item|
              issues_from_item(item, source: :xsd)
            end
          else
            raise InvalidValidationResultError,
                  "Unsupported XSD result: #{result.class}"
          end
        end

        def xsd_string(text)
          text.to_s.split("\n").map(&:strip).reject(&:empty?).map do |line|
            line_number = xsd_line_number(line)
            ValidationIssue.new(source: :xsd, severity: :error,
                                message: line, line: line_number)
          end
        end

        def xsd_line_number(line)
          match = line.match(/:(\d+):/)
          match ? match[1].to_i : nil
        end

        def xsd_hash(hash)
          valid = hash_value(hash, :valid, :ok)
          errors = hash_value(hash, :errors, :issues, :messages)
          issues = errors.nil? ? [] : ingest_issue_list(errors, :xsd)
          if valid == false && issues.empty?
            issues << issue_from_message("XSD validation failed", :xsd)
          end
          if valid.nil? && errors.nil? && issue_hash?(hash)
            issues << issue_from_hash(hash, source: :xsd)
          end
          return issues if valid == true || valid == false || !errors.nil? ||
            issue_hash?(hash) || hash.empty?

          raise InvalidValidationResultError,
                "Unsupported XSD result hash keys: " \
                "#{hash.keys.map(&:to_s).sort.join(', ')}"
        end

        def ingest_issue_list(list, source, default_severity: :error)
          items = list.is_a?(Array) ? list : [list]
          items.flat_map do |item|
            issues_from_item(item, source: source,
                                   default_severity: default_severity)
          end
        end

        def issues_from_item(item, source:, default_severity: :error)
          case item
          when ValidationIssue then [item]
          when String
            if item.strip.start_with?("<")
              ingest_svrl(item, source: source)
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

        def ingest_svrl(xml, source:)
          tree = parse_svrl_tree(xml)
          root = Einvoice.first_element(tree)
          unless svrl_document?(root)
            raise InvalidValidationResultError,
                  "Schematron result is not SVRL (expected a " \
                  "schematron-output root)"
          end
          issues = []
          each_element(root) do |element|
            case element.name
            when "failed-assert"
              issues << svrl_issue(element, source, :failed)
            when "successful-report"
              issues << svrl_issue(element, source, :report)
            end
          end
          issues
        end

        def parse_svrl_tree(xml)
          tree = Canon::Xml::DataModel.from_xml(xml, preserve_whitespace: false)
          if tree.parse_errors.any?
            raise InvalidValidationResultError,
                  "Invalid Schematron SVRL result: " \
                  "#{tree.parse_errors.join('; ')}"
          end
          tree
        rescue InvalidValidationResultError
          raise
        rescue StandardError => e
          raise InvalidValidationResultError,
                "Invalid Schematron SVRL result: #{e.message}"
        end

        def svrl_document?(root)
          return false if root.nil?
          return true if root.name == "schematron-output" ||
            root.namespace_uri == SVRL_NS

          each_element(root).any? do |element|
            SVRL_ASSERT_ELEMENTS.include?(element.name)
          end
        end

        def svrl_issue(element, source, kind)
          role = Query.attr(element, "role")
          default = kind == :failed ? :error : :info
          severity = if role.nil?
                       default
                     else
                       ValidationIssue.normalize_severity(role, default: default)
                     end
          ValidationIssue.new(
            source: source,
            severity: severity,
            message: svrl_message(element),
            location: Query.attr(element, "location"),
            test: Query.attr(element, "test"),
            code: Query.attr(element, "id"),
          )
        end

        def svrl_message(element)
          text_element = each_element(element).find do |child|
            child.name == "text"
          end
          raw = text_element ? text_element.text_content.to_s : ""
          message = raw.gsub(/\s+/, " ").strip
          return message unless message.empty?

          Query.attr(element, "test") ||
            Query.attr(element, "location") || "(no message)"
        end

        def each_element(node, &block)
          return enum_for(:each_element, node) unless block

          if node.is_a?(Canon::Xml::Nodes::ElementNode)
            yield node
            node.children.each { |child| each_element(child, &block) }
          end
        end

        def svrl_output?(text)
          trimmed = text.to_s.strip
          return false unless trimmed.start_with?("<")

          tree = Canon::Xml::DataModel.from_xml(trimmed, preserve_whitespace: false)
          svrl_document?(Einvoice.first_element(tree))
        rescue StandardError
          false
        end

        def run_command(command, xml)
          argv = command_argv(command)
          raise InvalidValidationResultError, "Validator command is empty" if
            argv.empty?

          stdout, stderr, status = Open3.capture3(
            *argv, stdin_data: xml.to_s
          )
          issues = []
          if svrl_output?(stdout)
            issues.concat(ingest_svrl(stdout, source: :command))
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
