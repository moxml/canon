# frozen_string_literal: true

module Canon
  module Profiles
    module Einvoice
      # Polish KSeF FA(3) (Faktura) facet extractor. Every lookup is by
      # namespace URI and local name, so prefixes, sibling order,
      # formatting and declaration placement never affect the result.
      #
      # FA(3) is a central-clearance syntax outside EN 16931: it has no
      # BT-24 guideline identifier. The semantic facets map the FA(3)
      # fields onto the same header/party/line/totals contract:
      #
      # * header: `P_2` number, `RodzajFaktury` type code, `P_1` issue
      #   date, first `TerminPlatnosci/Termin` due date, `KodWaluty`
      #   currency; `customization_id`, `profile_id`, `tax_currency` and
      #   `buyer_reference` are nil (no FA(3) equivalent).
      # * parties: `Podmiot1` (supplier) and `Podmiot2` (customer);
      #   `DaneIdentyfikacyjne/NIP` (or `NrID`) maps to `id` and
      #   `legal_id`, `Nazwa` to `name`, `Adres/KodKraju`,
      #   `Adres/AdresL1`, `Adres/AdresL2` to country, street and city;
      #   there is no structured endpoint or postal-zone field.
      # * lines: `FaWiersz` rows — `NrWierszaFa` id, `P_8B` quantity,
      #   `P_8A` unit, `P_11` (fallback `P_11A`) amount, `P_7` item
      #   name, `P_9A` (fallback `P_9B`) unit price, `P_12` tax
      #   category (and `tax_percent` when `P_12` is numeric).
      # * totals: `P_13_n` net amounts sum to `line_extension_amount`
      #   and `tax_exclusive_amount`; `P_14_n` VAT amounts sum to
      #   `tax_amount`; `P_15` is `tax_inclusive_amount` and
      #   `payable_amount`; allowances, charges, prepaid and rounding
      #   are nil.
      module Ksef
        NS = [Einvoice::KSEF_FA3_NS].freeze

        module_function

        # Extracts header, parties, lines and totals facets from a KSeF
        # FA(3) `Faktura` root element.
        def facets(root)
          fa_element = Query.child(root, NS, "Fa")
          {
            header: extract_header(fa_element),
            parties: extract_parties(root),
            lines: extract_lines(fa_element),
            totals: extract_totals(fa_element),
          }
        end

        def extract_header(fa_element)
          {
            number: Query.text(fa_element, [NS, "P_2"]),
            type_code: Query.text(fa_element, [NS, "RodzajFaktury"]),
            issue_date: Query.text(fa_element, [NS, "P_1"]),
            due_date: due_date(fa_element),
            currency: Query.text(fa_element, [NS, "KodWaluty"]),
            tax_currency: nil,
            buyer_reference: nil,
            customization_id: nil,
            profile_id: nil,
            notes: [],
          }
        end

        def due_date(fa_element)
          Query.children_named(fa_element, NS, "TerminPlatnosci").each do |term|
            value = Query.text(term, [NS, "Termin"])
            return value if value
          end
          nil
        end

        def extract_parties(root)
          {
            supplier: party(Query.child(root, NS, "Podmiot1")),
            customer: party(Query.child(root, NS, "Podmiot2")),
          }
        end

        def party(element)
          identity = Query.child(element, NS, "DaneIdentyfikacyjne")
          address = Query.child(element, NS, "Adres")
          identifier = Query.text(identity, [NS, "NIP"]) ||
            Query.text(identity, [NS, "NrID"])
          {
            endpoint_scheme: nil,
            endpoint_id: nil,
            name: Query.text(identity, [NS, "Nazwa"]),
            id: identifier,
            legal_id: identifier,
            country: Query.text(address, [NS, "KodKraju"]),
            street_name: Query.text(address, [NS, "AdresL1"]),
            city_name: Query.text(address, [NS, "AdresL2"]),
            postal_zone: nil,
          }
        end

        def extract_lines(fa_element)
          Query.children_named(fa_element, NS, "FaWiersz").map do |line|
            line_facets(line)
          end
        end

        def line_facets(line)
          tax = Query.text(line, [NS, "P_12"])
          {
            id: Query.text(line, [NS, "NrWierszaFa"]),
            quantity: Query.text(line, [NS, "P_8B"]),
            unit_code: Query.text(line, [NS, "P_8A"]),
            amount: Query.text(line, [NS, "P_11"]) ||
              Query.text(line, [NS, "P_11A"]),
            item_name: Query.text(line, [NS, "P_7"]),
            item_description: nil,
            seller_item_id: nil,
            buyer_item_id: nil,
            standard_item_id: nil,
            price: Query.text(line, [NS, "P_9A"]) ||
              Query.text(line, [NS, "P_9B"]),
            base_quantity: nil,
            tax_category: tax,
            tax_percent: tax_percent(tax),
          }
        end

        def tax_percent(tax)
          return nil unless tax.is_a?(String)
          return tax if tax.match?(/\A\d+(?:\.\d+)?\z/)

          nil
        end

        def extract_totals(fa_element)
          net_total = sum_decimal(prefixed_values(fa_element, "P_13_"))
          vat_total = sum_decimal(prefixed_values(fa_element, "P_14_"))
          payable = Query.text(fa_element, [NS, "P_15"])
          {
            line_extension_amount: net_total,
            tax_exclusive_amount: net_total,
            tax_inclusive_amount: payable,
            allowance_total_amount: nil,
            charge_total_amount: nil,
            prepaid_amount: nil,
            payable_amount: payable,
            payable_rounding_amount: nil,
            tax_amount: vat_total,
          }
        end

        # Direct `Fa` children whose local name starts with +prefix+
        # (for example `P_13_` rate-partitioned net totals).
        def prefixed_values(fa_element, prefix)
          return [] if fa_element.nil?

          fa_element.children.filter_map do |child|
            next unless Query.element?(child)
            next unless child.namespace_uri == Einvoice::KSEF_FA3_NS
            next unless child.name.start_with?(prefix)

            value = child.text_content.to_s.strip
            value unless value.empty?
          end
        end

        def sum_decimal(values)
          return nil if values.empty?

          texts = values.map { |value| value.to_s.strip }
          total = texts.sum(Rational(0)) { |text| Rational(text) }
          scale = texts.map { |text| decimal_scale(text) }.max
          scaled_decimal_string(total, scale)
        rescue ArgumentError, TypeError, ZeroDivisionError
          nil
        end

        def decimal_scale(text)
          fraction = text.split(".", 2)[1]
          fraction ? fraction.length : 0
        end

        def scaled_decimal_string(value, scale)
          text = Comparison.decimal_string(value)
          return text if scale.zero?

          whole, fraction = text.split(".", 2)
          fraction = fraction.to_s
          return text if fraction.length >= scale

          "#{whole}.#{fraction.ljust(scale, '0')}"
        end

        def naglowek(root)
          Query.child(root, NS, "Naglowek")
        end

        def form_element(root)
          Query.child(naglowek(root), NS, "KodFormularza")
        end

        # `KodFormularza/@kodSystemowy` (`"FA (3)"`).
        def form_code(root)
          Query.attr(form_element(root), "kodSystemowy") ||
            Query.text(form_element(root))
        end

        # `KodFormularza/@wersjaSchemy` (`"1-0E"`).
        def schema_version(root)
          Query.attr(form_element(root), "wersjaSchemy")
        end

        # `WariantFormularza` (`"3"`).
        def variant(root)
          Query.text(naglowek(root), [NS, "WariantFormularza"])
        end
      end
    end
  end
end
