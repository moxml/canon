# frozen_string_literal: true

module Canon
  module Profiles
    module Einvoice
      # UN/CEFACT CII D16B (CrossIndustryInvoice) facet extractor, as used
      # by EN 16931 CII, Factur-X/ZUGFeRD 2.x and XRechnung CII. Every
      # lookup is by namespace URI + local name, so prefixes, sibling
      # order, formatting and declaration placement never affect the
      # result.
      module Cii
        RSM = [Einvoice::CII_NS].freeze
        RAM = [Einvoice::CII_RAM_NS, Einvoice::CII_RAM_LEGACY_NS].freeze
        UDT = [Einvoice::CII_UDT_NS].freeze

        module_function

        # Extracts header, parties, lines and totals facets from a CII
        # root element.
        def facets(root)
          context = Query.child(root, RSM, "ExchangedDocumentContext")
          exchanged = Query.child(root, RSM, "ExchangedDocument")
          transaction = Query.child(root, RSM, "SupplyChainTradeTransaction")
          agreement = Query.child(transaction, RAM,
                                  "ApplicableHeaderTradeAgreement")
          settlement = Query.child(transaction, RAM,
                                   "ApplicableHeaderTradeSettlement")
          header = extract_header(context, exchanged, agreement, settlement)
          {
            header: header,
            parties: extract_parties(agreement),
            lines: extract_lines(transaction),
            totals: extract_totals(settlement, header[:currency]),
          }
        end

        def extract_header(context, exchanged, agreement, settlement)
          {
            number: Query.text(exchanged, [RAM, "ID"]),
            type_code: Query.text(exchanged, [RAM, "TypeCode"]),
            issue_date: date_time(exchanged, "IssueDateTime"),
            due_date: due_date(settlement),
            currency: Query.text(settlement, [RAM, "InvoiceCurrencyCode"]),
            tax_currency: Query.text(settlement, [RAM, "TaxCurrencyCode"]),
            buyer_reference: Query.text(agreement, [RAM, "BuyerReference"]) ||
              Query.text(agreement, [RAM, "BuyerReferenceID"]),
            customization_id: Query.text(
              context, [RAM, "GuidelineSpecifiedDocumentContextParameter"],
              [RAM, "ID"]
            ),
            profile_id: Query.text(
              context,
              [RAM, "BusinessProcessSpecifiedDocumentContextParameter"],
              [RAM, "ID"],
            ),
            notes: Query.children_named(exchanged, RAM, "IncludedNote")
              .filter_map { |note| Query.text(note, [RAM, "Content"]) },
          }
        end

        def date_time(element, container)
          Query.text(element, [RAM, container], [UDT, "DateTimeString"])
        end

        def due_date(settlement)
          terms = Query.children_named(settlement, RAM,
                                       "SpecifiedTradePaymentTerms")
          terms.each do |term|
            value = date_time(term, "DueDateDateTime")
            return value if value
          end
          nil
        end

        def extract_parties(agreement)
          {
            supplier: party(Query.child(agreement, RAM, "SellerTradeParty")),
            customer: party(Query.child(agreement, RAM, "BuyerTradeParty")),
          }
        end

        def party(element)
          address = Query.child(element, RAM, "PostalTradeAddress")
          endpoint_element = Query.child(
            Query.child(element, RAM, "URIUniversalCommunication"),
            RAM, "URIID"
          )
          {
            endpoint_scheme: Query.attr(endpoint_element, "schemeID"),
            endpoint_id: Query.text(endpoint_element),
            name: Query.text(element, [RAM, "Name"]),
            id: Query.text(element, [RAM, "ID"]),
            legal_id: Query.text(
              Query.child(element, RAM, "SpecifiedLegalOrganization"),
              [RAM, "ID"],
            ),
            country: Query.text(address, [RAM, "CountryID"]),
            street_name: Query.text(address, [RAM, "LineOne"]),
            city_name: Query.text(address, [RAM, "CityName"]),
            postal_zone: Query.text(address, [RAM, "PostcodeCode"]),
          }
        end

        def extract_lines(transaction)
          Query.children_named(transaction, RAM,
                               "IncludedSupplyChainTradeLineItem")
            .map { |line| line_facets(line) }
        end

        def line_facets(line)
          product = Query.child(line, RAM, "SpecifiedTradeProduct")
          delivery = Query.child(line, RAM, "SpecifiedLineTradeDelivery")
          quantity = Query.child(delivery, RAM, "BilledQuantity")
          settlement = Query.child(line, RAM, "SpecifiedLineTradeSettlement")
          tax = Query.child(settlement, RAM, "ApplicableTradeTax")
          net_price = Query.child(
            Query.child(line, RAM, "SpecifiedLineTradeAgreement"),
            RAM, "NetPriceProductTradePrice"
          )
          {
            id: Query.text(
              Query.child(line, RAM, "AssociatedDocumentLineDocument"),
              [RAM, "LineID"],
            ),
            quantity: Query.text(quantity),
            unit_code: Query.attr(quantity, "unitCode"),
            amount: Query.text(
              settlement,
              [RAM, "SpecifiedTradeSettlementLineMonetarySummation"],
              [RAM, "LineTotalAmount"],
            ),
            item_name: Query.text(product, [RAM, "Name"]),
            item_description: Query.text(product, [RAM, "Description"]),
            seller_item_id: Query.text(product, [RAM, "SellerAssignedID"]),
            buyer_item_id: Query.text(product, [RAM, "BuyerAssignedID"]),
            standard_item_id: Query.text(product, [RAM, "GlobalID"]),
            price: Query.text(net_price, [RAM, "ChargeAmount"]),
            base_quantity: Query.text(net_price, [RAM, "BasisQuantity"]),
            tax_category: Query.text(tax, [RAM, "CategoryCode"]),
            tax_percent: Query.text(tax, [RAM, "RateApplicablePercent"]),
          }
        end

        def extract_totals(settlement, currency)
          summation = Query.child(
            settlement, RAM,
            "SpecifiedTradeSettlementHeaderMonetarySummation"
          )
          {
            line_extension_amount: Query.text(summation,
                                              [RAM, "LineTotalAmount"]),
            tax_exclusive_amount: Query.text(summation,
                                             [RAM, "TaxBasisTotalAmount"]),
            tax_inclusive_amount: Query.text(summation,
                                             [RAM, "GrandTotalAmount"]),
            allowance_total_amount: Query.text(summation,
                                               [RAM, "AllowanceTotalAmount"]),
            charge_total_amount: Query.text(summation,
                                            [RAM, "ChargeTotalAmount"]),
            prepaid_amount: Query.text(summation, [RAM, "TotalPrepaidAmount"]),
            payable_amount: Query.text(summation, [RAM, "DuePayableAmount"]),
            payable_rounding_amount: Query.text(summation, [RAM, "RoundingAmount"]),
            tax_amount: tax_amount(summation, currency),
          }
        end

        def tax_amount(summation, currency)
          amounts = Query.children_named(summation, RAM, "TaxTotalAmount")
          chosen = amounts.find do |amount|
            currency && Query.attr(amount, "currencyID") == currency
          end
          Query.text(chosen || amounts.first)
        end
      end
    end
  end
end
