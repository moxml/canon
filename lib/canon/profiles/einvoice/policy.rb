# frozen_string_literal: true

# rubocop:disable Naming/VariableNumber -- EN 16931 editions are named 2017/2026

module Canon
  module Profiles
    module Einvoice
      # Builds and registers the EN 16931 e-invoicing reference policy
      # (Canon::Policy name `:einvoice`). The policy packages the
      # domain rules that canon's core deliberately does not decide:
      # line/party identity selectors, change classification labels and
      # severities, and the EN 16931/Factur-X/national schema versions
      # with their directions. Comparison delegates its value equality
      # and path filtering to the registered policy; validation-result
      # ingestion uses the policy's built-in SVRL/XSD ingesters.
      module PolicyDefinition
        NAME = :einvoice

        module_function

        def build
          return Canon::Policy.fetch(NAME) if Canon::Policy.registered?(NAME)

          policy = Canon::Policy.new(
            NAME,
            label: "EN 16931 e-invoicing reference profile",
            description: "Partial application policy over the EN 16931 " \
                         "syntaxes (UBL/CII/Factur-X/Peppol/XRechnung/KSeF). " \
                         "No tax-law rule engine is bundled.",
          ) do |p|
            register_identities(p)
            register_classifiers(p)
            register_schema_versions(p)
          end
          Canon::Policy.register(policy)
        rescue Canon::Policy::DuplicatePolicyError
          Canon::Policy.fetch(NAME)
        end

        def register_identities(policy)
          policy.identity(:line_id) { |line| line[:id] }
          policy.identity(:party_identity) do |party|
            if party.nil?
              nil
            elsif party[:endpoint_id]
              [:endpoint_id, party[:endpoint_id]]
            elsif party[:name]
              [:name, party[:name]]
            end
          end
        end

        def register_classifiers(policy)
          policy.classifier do |change|
            classify_change(change)
          end
          policy.set_default_classification(
            label: "invoice change",
            severity: :info,
            explanation: "Unclassified change under the reference profile.",
          )
        end

        def classify_change(change)
          facet = change.context[:facet]
          field = change.context[:field]
          case facet
          when :party then classify_party(field)
          when :line then classify_line(change.kind, field)
          when :header
            {
              label: "header field changed",
              severity: :warning,
              explanation: "An invoice header field changed.",
            }
          when :totals
            {
              label: "monetary total changed",
              severity: :warning,
              explanation: "A monetary total changed outside the tolerance.",
            }
          end
        end

        def classify_party(field)
          if field == :role
            {
              label: "party role swapped",
              severity: :warning,
              explanation: "Supplier and customer roles were aligned " \
                           "by party identity.",
            }
          else
            {
              label: "party field changed",
              severity: :info,
              explanation: "A party field changed.",
            }
          end
        end

        def classify_line(kind, field)
          case kind
          when :added
            {
              label: "line added",
              severity: :info,
              explanation: "A line item appears only in the second invoice.",
            }
          when :removed
            {
              label: "line removed",
              severity: :warning,
              explanation: "A line item appears only in the first invoice.",
            }
          else
            classify_line_field(field)
          end
        end

        def classify_line_field(field)
          if %i[amount price].include?(field)
            {
              label: "monetary amount changed",
              severity: :warning,
              explanation: "A line monetary value changed outside the " \
                           "tolerance.",
            }
          else
            {
              label: "line field changed",
              severity: :info,
              explanation: "A line item field changed.",
            }
          end
        end

        def register_schema_versions(policy)
          policy.schema_version(:en16931_2017, direction: :both,
                                               label: "EN 16931:2017")
          policy.schema_version(:en16931_2026, direction: :both,
                                               label: "EN 16931:2026")
          policy.schema_version(:facturx, direction: :both,
                                          label: "Factur-X 1.x / ZUGFeRD 2.x")
          policy.schema_version(:xrechnung, direction: :both,
                                            label: "XRechnung 3.0.2")
          policy.schema_version(:peppol_bis, direction: :both,
                                             label: "Peppol BIS Billing 3.x")
          policy.schema_version(:ksef_fa3, direction: :both,
                                           label: "KSeF FA(3) 1-0E")
        end
      end
    end
  end
end

# rubocop:enable Naming/VariableNumber
