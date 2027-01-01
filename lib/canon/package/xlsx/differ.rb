# frozen_string_literal: true

module Canon
  module Package
    module Xlsx
      # Compares two parsed {Workbook} models by sheet name and cell
      # reference, producing ordered {Difference} entries.
      module Differ
        module_function

        # @param first [Workbook] the first workbook
        # @param second [Workbook] the second workbook
        # @return [DiffResult] the structured differences
        def diff(first, second)
          validate_workbooks!(first, second)
          differences =
            sheet_differences(first, second) +
            cell_differences(first, second)
          DiffResult.new(differences: differences)
        end

        def validate_workbooks!(first, second)
          return if first.is_a?(Workbook) && second.is_a?(Workbook)

          raise ArgumentError, "xlsx diff requires two Workbook instances"
        end

        def sheet_differences(first, second)
          names_a = first.sheet_names
          names_b = second.sheet_names
          removed = (names_a - names_b).map do |name|
            Difference.new(
              path: name, kind: :removed, scope: :sheet, sheet: name,
              before: first.sheet(name).summary
            )
          end
          added = (names_b - names_a).map do |name|
            Difference.new(
              path: name, kind: :added, scope: :sheet, sheet: name,
              after: second.sheet(name).summary
            )
          end
          states = (names_a & names_b).filter_map do |name|
            sheet_a = first.sheet(name)
            sheet_b = second.sheet(name)
            next if sheet_a.state == sheet_b.state

            Difference.new(
              path: "#{name}/state", kind: :changed, scope: :sheet,
              sheet: name, field: :state,
              before: sheet_a.state, after: sheet_b.state
            )
          end
          removed + added + states
        end

        def cell_differences(first, second)
          names = first.sheet_names & second.sheet_names
          names.flat_map do |name|
            sheet_cell_differences(
              name, first.sheet(name), second.sheet(name)
            )
          end
        end

        def sheet_cell_differences(name, sheet_a, sheet_b)
          cells_a = sheet_a.cells.to_h { |cell| [cell.ref, cell] }
          cells_b = sheet_b.cells.to_h { |cell| [cell.ref, cell] }
          refs = (cells_a.keys | cells_b.keys).sort_by do |ref|
            cell = cells_a[ref] || cells_b[ref]
            [cell.row, cell.column]
          end
          refs.flat_map do |ref|
            cell_a = cells_a[ref]
            cell_b = cells_b[ref]
            if cell_a.nil?
              [cell_entry_difference(name, ref, :added, nil, cell_b)]
            elsif cell_b.nil?
              [cell_entry_difference(name, ref, :removed, cell_a, nil)]
            else
              changed_cell_differences(name, ref, cell_a, cell_b)
            end
          end
        end

        def cell_entry_difference(sheet, ref, kind, cell_a, cell_b)
          Difference.new(
            path: "#{sheet}!#{ref}", kind: kind, scope: :cell,
            sheet: sheet, cell: ref,
            before: cell_a&.to_h, after: cell_b&.to_h
          )
        end

        def changed_cell_differences(sheet, ref, cell_a, cell_b)
          field_pairs(cell_a, cell_b).filter_map do |field, before, after|
            next if before == after

            Difference.new(
              path: "#{sheet}!#{ref}/#{field}", kind: :changed,
              scope: :cell, sheet: sheet, cell: ref, field: field,
              before: before, after: after
            )
          end
        end

        def field_pairs(cell_a, cell_b)
          [
            [:value, cell_a.value, cell_b.value],
            [:formula, cell_a.formula, cell_b.formula],
            [:style, cell_a.style.to_h, cell_b.style.to_h],
            [:type, cell_a.type, cell_b.type],
          ]
        end
      end
    end
  end
end
