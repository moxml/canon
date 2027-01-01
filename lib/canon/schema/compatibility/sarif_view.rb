# frozen_string_literal: true

module Canon
  module Schema
    module Compatibility
      # SARIF 2.1.0 projection of a schema compatibility result,
      # reusing {Canon::Cli::SarifReport}.
      module SarifView
        RULE_PREFIX = "canon/schema-compatibility/"

        module_function

        # @param result [Canon::Schema::Compatibility::Result]
        # @param source_uri [String, nil] artifact URI for the new schema
        # @return [Hash] SARIF 2.1.0 log data
        def render(result, source_uri: nil)
          findings = result.changes.map do |change|
            finding_for(change, result, source_uri)
          end
          report = Canon::Cli::SarifReport.new(
            findings,
            properties: {
              "schemaDialect" => result.dialect,
              "backward" => result.backward_verdict.to_s,
              "forward" => result.forward_verdict.to_s,
              "equivalent" => result.equivalent?,
            },
          )
          report.to_h
        end

        def finding_for(change, result, source_uri)
          Canon::Cli::SarifReport.finding(
            rule_id: "#{RULE_PREFIX}#{change.kind.to_s.tr('_', '-')}",
            level: level_for(change),
            message: message_for(change),
            uri: source_uri.to_s,
            logical_location: change.path,
            properties: {
              "kind" => change.kind.to_s,
              "impact" => change.impact.to_s,
              "path" => change.path,
              "schemaPath" => change.schema_path,
              "keyword" => change.keyword&.to_s,
              "before" => change.before,
              "after" => change.after,
              "dialect" => result.dialect,
            }.compact,
          )
        end

        def level_for(change)
          if change.neutral?
            "note"
          elsif change.unknown?
            "warning"
          else
            "error"
          end
        end

        def message_for(change)
          base = change.message.to_s
          base = "#{change.kind} at #{change.path}" if base.empty?
          base
        end
      end
    end
  end
end
