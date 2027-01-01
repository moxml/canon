# frozen_string_literal: true

module Canon
  class Cli
    # SARIF 2.1.0 log builder for `canon diff --output-format sarif`
    # (moxml/canon#453), for upload to GitHub code scanning and other
    # SARIF consumers.
    #
    # One run is emitted. Every finding carries a rule id, a severity
    # level (`error` for normative differences and missing files,
    # `warning` for informative differences, `note` for formatting-only
    # differences), a message, and the artifact location of the compared
    # documents plus the canonical node path as a logical location.
    class SarifReport
      SCHEMA_URL = "https://json.schemastore.org/sarif-2.1.0.json"
      SARIF_VERSION = "2.1.0"
      INFORMATION_URI = "https://github.com/moxml/canon"
      TOOL_NAME = "canon"
      RULE_PREFIX = "canon/"

      # Rules the recursive renderer emits besides the dimension rules
      # (`canon/<dimension>`).
      STATIC_RULES = {
        "canon/raw-difference" => "Raw file bytes differ",
        "canon/file-only-in-left" => "File exists only in the left tree",
        "canon/file-only-in-right" => "File exists only in the right tree",
      }.freeze

      # Severity tier -> SARIF result level.
      SEVERITY_LEVELS = {
        "normative" => "error",
        "informative" => "warning",
        "formatting" => "note",
      }.freeze

      # SARIF level precedence for a rule's default level.
      LEVEL_RANK = { "note" => 1, "warning" => 2, "error" => 3 }.freeze

      class << self
        # The rule id for a diff dimension.
        #
        # @param dimension [String, Symbol] the dimension name
        # @return [String] `canon/<dimension with dashes>`
        def dimension_rule_id(dimension)
          "#{RULE_PREFIX}#{dimension.to_s.tr('_', '-')}"
        end

        # The SARIF level for a diff severity tier.
        #
        # @param severity [String, Symbol] normative/informative/formatting
        # @return [String] error/warning/note
        def level_for(severity)
          SEVERITY_LEVELS.fetch(severity.to_s, "error")
        end

        # Build the findings for one comparison result.
        #
        # @param result [Canon::Comparison::ComparisonResult] the comparison
        # @param uri [String] the artifact path the findings attach to
        # @return [Array<Hash>] findings for {SarifReport.new}
        def findings_for(result, uri:)
          DiffDocument.entries(result).map do |entry|
            {
              rule_id: dimension_rule_id(entry[:dimension]),
              level: level_for(entry[:severity]),
              message: message_for(entry),
              uri: uri,
              logical_location: entry[:path],
              properties: properties_for(entry),
            }
          end
        end

        # Build one finding.
        #
        # @param rule_id [String] the rule id (see {dimension_rule_id})
        # @param level [String] error/warning/note
        # @param message [String] the result message
        # @param uri [String] the artifact path
        # @param logical_location [String, nil] canonical node path
        # @param properties [Hash] extra result properties
        # @return [Hash] a finding for {SarifReport.new}
        def finding(rule_id:, level:, message:, uri:,
                    logical_location: nil, properties: {})
          {
            rule_id: rule_id,
            level: level,
            message: message,
            uri: uri,
            logical_location: logical_location,
            properties: properties,
          }
        end

        # Percent-encode a path into a URI reference for SARIF
        # `artifactLocation.uri` (spaces and non-ASCII become %XX,
        # backslashes become "/").
        #
        # @param path [String] a filesystem path or relative path
        # @return [String] the URI reference
        def artifact_uri(path)
          path.to_s.tr("\\", "/").split("/", -1).map do |segment|
            segment.gsub(/[^A-Za-z0-9\-._~!$&'()*+,;=:@]/) do |char|
              char.bytes.map { |byte| format("%%%02X", byte) }.join
            end
          end.join("/")
        end

        def message_for(entry)
          text = entry[:message].to_s
          text.empty? ? "Documents differ" : text
        end

        def properties_for(entry)
          props = {
            "dimension" => entry[:dimension],
            "severity" => entry[:severity],
          }
          props["path"] = entry[:path] unless entry[:path].nil?
          props["before"] = entry[:before] unless entry[:before].nil?
          props["after"] = entry[:after] unless entry[:after].nil?
          if entry[:schema]
            props["schema"] = entry[:schema].transform_keys(&:to_s)
          end
          props
        end
      end

      # @param findings [Array<Hash>] findings built by {findings_for} /
      #   {finding}
      # @param properties [Hash] optional run properties
      # @param tool_version [String] the driver version (Canon version)
      def initialize(findings, properties: {}, tool_version: Canon::VERSION)
        @findings = findings
        @properties = properties
        @tool_version = tool_version
      end

      # The SARIF log as data.
      #
      # @return [Hash] the SARIF 2.1.0 log
      def to_h
        {
          "$schema" => SCHEMA_URL,
          "version" => SARIF_VERSION,
          "runs" => [run],
        }
      end

      # The SARIF log as pretty-printed JSON text.
      #
      # @return [String] the JSON text (no trailing newline)
      def render
        Canon::JsonParsing.pretty_generate(to_h)
      end

      private

      def run
        result = {
          "tool" => { "driver" => driver },
          "results" => @findings.map { |finding| result_hash(finding) },
        }
        result["properties"] = @properties unless @properties.empty?
        result
      end

      def driver
        {
          "name" => TOOL_NAME,
          "informationUri" => INFORMATION_URI,
          "version" => @tool_version,
          "rules" => rules,
        }
      end

      def rules
        @findings.map { |finding| finding[:rule_id] }.uniq.map do |rule_id|
          {
            "id" => rule_id,
            "name" => rule_name(rule_id),
            "shortDescription" => { "text" => rule_description(rule_id) },
            "defaultConfiguration" => { "level" => rule_level(rule_id) },
          }
        end
      end

      def rule_name(rule_id)
        rule_id.delete_prefix(RULE_PREFIX).split("-").map(&:capitalize).join
      end

      def rule_description(rule_id)
        STATIC_RULES[rule_id] ||
          "Documents differ in #{rule_dimension(rule_id).tr('-', ' ')}"
      end

      def rule_dimension(rule_id)
        rule_id.delete_prefix(RULE_PREFIX)
      end

      def rule_level(rule_id)
        @findings.select { |finding| finding[:rule_id] == rule_id }
          .map { |finding| finding[:level] }
          .max_by { |level| LEVEL_RANK.fetch(level, 0) } || "error"
      end

      def result_hash(finding)
        location = {
          "physicalLocation" => {
            "artifactLocation" => {
              "uri" => self.class.artifact_uri(finding[:uri]),
            },
          },
        }
        if finding[:logical_location] && !finding[:logical_location].to_s.empty?
          location["logicalLocations"] = [
            { "fullyQualifiedName" => finding[:logical_location].to_s },
          ]
        end
        entry = {
          "ruleId" => finding[:rule_id],
          "level" => finding[:level],
          "message" => { "text" => finding[:message].to_s },
          "locations" => [location],
        }
        properties = finding[:properties]
        entry["properties"] = properties if properties && !properties.empty?
        entry
      end
    end
  end
end
