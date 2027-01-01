# frozen_string_literal: true

module Canon
  module Profiles
    module Einvoice
      # UBL 2.1 Invoice/CreditNote facet extractor. Every lookup is by
      # namespace URI + local name, so prefixes, sibling order,
      # formatting and declaration placement never affect the result.
      module Ubl
        CBC = [Einvoice::UBL_CBC_NS].freeze
        CAC = [Einvoice::UBL_CAC_NS].freeze

        module_function

        # Extracts header, parties, lines and totals facets from a UBL
        # root element.
        def facets(root, profile:)
          header = extract_header(root, profile)
          {
            header: header,
            parties: extract_parties(root),
            lines: extract_lines(root, profile),
            totals: extract_totals(root, header[:currency]),
          }
        end

        def extract_header(root, profile)
          {
            number: Query.text(root, [CBC, "ID"]),
            type_code: type_code(root, profile),
            issue_date: Query.text(root, [CBC, "IssueDate"]),
            due_date: Query.text(root, [CBC, "DueDate"]) ||
              Query.text(root, [CBC, "PaymentDueDate"]),
            currency: Query.text(root, [CBC, "DocumentCurrencyCode"]),
            tax_currency: Query.text(root, [CBC, "TaxCurrencyCode"]),
            buyer_reference: Query.text(root, [CBC, "BuyerReference"]) ||
              Query.text(root, [CAC, "BuyerAssignedReference"],
                         [CBC, "BuyerReference"]),
            customization_id: Query.text(root, [CBC, "CustomizationID"]),
            profile_id: Query.text(root, [CBC, "ProfileID"]),
            notes: Query.texts(root, CBC, "Note"),
          }
        end

        def type_code(root, profile)
          if profile == :ubl_credit_note
            Query.text(root, [CBC, "CreditNoteTypeCode"]) ||
              Query.text(root, [CBC, "InvoiceTypeCode"])
          else
            Query.text(root, [CBC, "InvoiceTypeCode"]) ||
              Query.text(root, [CBC, "CreditNoteTypeCode"])
          end
        end

        def extract_parties(root)
          {
            supplier: party(
              Query.child(
                Query.child(root, CAC, "AccountingSupplierParty"), CAC, "Party"
              ),
            ),
            customer: party(
              Query.child(
                Query.child(root, CAC, "AccountingCustomerParty"), CAC, "Party"
              ),
            ),
          }
        end

        def party(element)
          legal = Query.child(element, CAC, "PartyLegalEntity")
          address = Query.child(element, CAC, "PostalAddress")
          endpoint = Query.child(element, CBC, "EndpointID")
          {
            endpoint_scheme: Query.attr(endpoint, "schemeID"),
            endpoint_id: Query.text(endpoint),
            name: Query.text(legal, [CBC, "RegistrationName"]) ||
              Query.text(Query.child(element, CAC, "PartyName"),
                         [CBC, "Name"]),
            id: Query.text(element, [CAC, "PartyIdentification"],
                           [CBC, "ID"]),
            legal_id: Query.text(legal, [CBC, "CompanyID"]),
            country: Query.text(address, [CAC, "Country"],
                                [CBC, "IdentificationCode"]),
            street_name: Query.text(address, [CBC, "StreetName"]),
            city_name: Query.text(address, [CBC, "CityName"]),
            postal_zone: Query.text(address, [CBC, "PostalZone"]),
          }
        end

        def extract_lines(root, profile)
          if profile == :ubl_credit_note
            line_name = "CreditNoteLine"
            quantity_name = "CreditedQuantity"
          else
            line_name = "InvoiceLine"
            quantity_name = "InvoicedQuantity"
          end
          Query.children_named(root, CAC, line_name).map do |line|
            line_facets(line, quantity_name)
          end
        end

        def line_facets(line, quantity_name)
          quantity = Query.child(line, CBC, quantity_name) ||
            Query.child(line, CBC, "InvoicedQuantity") ||
            Query.child(line, CBC, "CreditedQuantity")
          item = Query.child(line, CAC, "Item")
          tax_category = Query.child(item, CAC, "ClassifiedTaxCategory")
          price = Query.child(line, CAC, "Price")
          {
            id: Query.text(line, [CBC, "ID"]),
            quantity: Query.text(quantity),
            unit_code: Query.attr(quantity, "unitCode"),
            amount: Query.text(line, [CBC, "LineExtensionAmount"]),
            item_name: Query.text(item, [CBC, "Name"]),
            item_description: Query.text(item, [CBC, "Description"]),
            seller_item_id: Query.text(
              item, [CAC, "SellersItemIdentification"], [CBC, "ID"]
            ),
            buyer_item_id: Query.text(
              item, [CAC, "BuyersItemIdentification"], [CBC, "ID"]
            ),
            standard_item_id: Query.text(
              item, [CAC, "StandardItemIdentification"], [CBC, "ID"]
            ),
            price: Query.text(price, [CBC, "PriceAmount"]),
            base_quantity: Query.text(price, [CBC, "BaseQuantity"]),
            tax_category: Query.text(tax_category, [CBC, "ID"]),
            tax_percent: Query.text(tax_category, [CBC, "Percent"]),
          }
        end

        def extract_totals(root, currency)
          total = Query.child(root, CAC, "LegalMonetaryTotal")
          {
            line_extension_amount: Query.text(total,
                                              [CBC, "LineExtensionAmount"]),
            tax_exclusive_amount: Query.text(total, [CBC, "TaxExclusiveAmount"]),
            tax_inclusive_amount: Query.text(total, [CBC, "TaxInclusiveAmount"]),
            allowance_total_amount: Query.text(total,
                                               [CBC, "AllowanceTotalAmount"]),
            charge_total_amount: Query.text(total, [CBC, "ChargeTotalAmount"]),
            prepaid_amount: Query.text(total, [CBC, "PrepaidAmount"]),
            payable_amount: Query.text(total, [CBC, "PayableAmount"]),
            payable_rounding_amount: Query.text(
              total, [CBC, "PayableRoundingAmount"]
            ),
            tax_amount: tax_amount(root, currency),
          }
        end

        def tax_amount(root, currency)
          amounts = Query.children_named(root, CAC, "TaxTotal").filter_map do |tax|
            Query.child(tax, CBC, "TaxAmount")
          end
          chosen = amounts.find do |amount|
            currency && Query.attr(amount, "currencyID") == currency
          end
          Query.text(chosen || amounts.first)
        end
      end
    end
  end
end
