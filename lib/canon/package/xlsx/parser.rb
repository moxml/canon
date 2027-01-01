# frozen_string_literal: true

module Canon
  module Package
    module Xlsx
      # Parses an XLSX package archive into the cell-level {Workbook}
      # model. Malformed packages, wrong roots/namespaces and missing
      # sheet parts raise {Canon::Package::InvalidWorkbookError};
      # undecodable or unparseable XML parts raise
      # {Canon::Package::PartParseError}.
      module Parser
        CELL_TYPES = {
          "n" => :number,
          "s" => :shared_string,
          "inlineStr" => :inline_string,
          "str" => :string,
          "b" => :boolean,
          "e" => :error,
          "d" => :date,
        }.freeze

        SHEET_STATES = %w[visible hidden veryHidden].freeze

        module_function

        # @param archive [Canon::Package::Archive] the opened package
        # @return [Workbook] the parsed workbook
        def parse(archive)
          validate_archive!(archive)
          workbook_root = parse_root(
            read_part(archive, WORKBOOK_PATH, required: true),
            WORKBOOK_PATH, "workbook", MAIN_NS
          )
          shared_strings = parse_shared_strings(archive)
          styles = parse_styles(archive)
          relationships = parse_workbook_rels(archive)
          sheets = parse_sheets(archive, workbook_root, relationships,
                                shared_strings, styles)
          Workbook.new(sheets: sheets, shared_strings: shared_strings,
                       styles: styles)
        end

        def validate_archive!(archive)
          return if archive.format == :ooxml && archive.subtype == :xlsx

          raise InvalidWorkbookError, "not an XLSX workbook package"
        end

        def read_part(archive, path, required: false)
          unless archive.include?(path)
            if required
              raise InvalidWorkbookError,
                    "missing workbook part #{path.inspect}"
            end

            return nil
          end
          archive.content(path)
        end

        # --- XML helpers ---

        def parse_root(content, path, root_name, namespace)
          text = Parts.decode_text(content.b, path)
          document = Canon::XmlParsing.parse(text)
          root = document.root
          unless root && element_name?(root, root_name, namespace)
            raise InvalidWorkbookError,
                  "unexpected root element in workbook part #{path.inspect}"
          end

          root
        rescue PackageError
          raise
        rescue StandardError => e
          raise PartParseError,
                "cannot parse workbook part #{path.inspect}: " \
                "#{e.class}: #{e.message}"
        end

        def element_name?(node, name, namespace)
          Canon::XmlParsing.element?(node) &&
            Canon::XmlParsing.name(node) == name &&
            Canon::XmlParsing.namespace_uri(node).to_s == namespace
        end

        def child_elements(node, name = nil, namespace = nil)
          Canon::XmlParsing.children(node).select do |child|
            next false unless Canon::XmlParsing.element?(child)

            (name.nil? || Canon::XmlParsing.name(child) == name) &&
              (namespace.nil? ||
                Canon::XmlParsing.namespace_uri(child).to_s == namespace)
          end
        end

        def attribute(element, name)
          Canon::XmlParsing.attributes(element).each do |attr|
            attr_name = attr.name.to_s
            next unless attr_name == name || attr_name.end_with?(":#{name}")

            return attr.value.to_s
          end
          nil
        end

        def text_content(node)
          Canon::XmlParsing.text_content(node).to_s
        end

        # --- Relationships ---

        def parse_workbook_rels(archive)
          content = read_part(archive, WORKBOOK_RELS_PATH)
          return {} if content.nil?

          root = parse_root(content, WORKBOOK_RELS_PATH, "Relationships",
                            PKG_REL_NS)
          entries = {}
          child_elements(root, "Relationship", PKG_REL_NS).each do |node|
            id = attribute(node, "Id")
            target = attribute(node, "Target")
            if id.nil? || id.empty? || target.nil? || target.empty?
              raise InvalidWorkbookError,
                    "malformed relationship in #{WORKBOOK_RELS_PATH.inspect}"
            end
            if entries.key?(id)
              raise InvalidWorkbookError,
                    "duplicate relationship Id #{id.inspect} in " \
                    "#{WORKBOOK_RELS_PATH.inspect}"
            end

            entries[id] = resolve_target(WORKBOOK_PATH, target)
          end
          entries
        end

        def resolve_target(source_path, target)
          base = File.dirname(source_path)
          parts = if target.start_with?("/")
                    target.sub(%r{\A/+}, "").split("/")
                  else
                    base.split("/") + target.split("/")
                  end
          normalize_path(parts, target)
        end

        def normalize_path(parts, target)
          normalized = []
          parts.each do |segment|
            next if segment.empty? || segment == "."

            if segment == ".."
              if normalized.empty?
                raise InvalidWorkbookError,
                      "relationship target escapes package: " \
                      "#{target.inspect}"
              end
              normalized.pop
            else
              normalized << segment
            end
          end
          normalized.join("/")
        end

        # --- Shared strings ---

        def parse_shared_strings(archive)
          content = read_part(archive, SHARED_STRINGS_PATH)
          return [] if content.nil?

          root = parse_root(content, SHARED_STRINGS_PATH, "sst", MAIN_NS)
          child_elements(root, "si", MAIN_NS).map do |node|
            rich_text(node).freeze
          end
        end

        def rich_text(node)
          child_elements(node).map do |child|
            if element_name?(child, "t", MAIN_NS)
              text_content(child)
            elsif element_name?(child, "r", MAIN_NS)
              child_elements(child, "t", MAIN_NS)
                .map { |t| text_content(t) }.join
            else
              ""
            end
          end.join
        end

        # --- Styles ---

        def parse_styles(archive)
          content = read_part(archive, STYLES_PATH)
          return [] if content.nil?

          root = parse_root(content, STYLES_PATH, "styleSheet", MAIN_NS)
          cell_xfs = child_elements(root, "cellXfs", MAIN_NS).first
          return [] if cell_xfs.nil?

          child_elements(cell_xfs, "xf", MAIN_NS).map do |node|
            parse_style(node)
          end
        end

        def parse_style(node)
          alignment = child_elements(node, "alignment", MAIN_NS).first
          horizontal = alignment ? attribute(alignment, "horizontal") : nil
          vertical = alignment ? attribute(alignment, "vertical") : nil
          wrap_text = false
          if alignment
            wrap_text = boolean_attribute(alignment, "wrapText", false)
          end
          Style.new(
            num_fmt_id: integer_attribute(node, "numFmtId", 0),
            font_id: integer_attribute(node, "fontId", 0),
            fill_id: integer_attribute(node, "fillId", 0),
            border_id: integer_attribute(node, "borderId", 0),
            horizontal: horizontal,
            vertical: vertical,
            wrap_text: wrap_text,
          )
        end

        def integer_attribute(element, name, default)
          raw = attribute(element, name)
          return default if raw.nil? || raw.empty?

          unless raw.match?(/\A[0-9]+\z/)
            raise InvalidWorkbookError,
                  "invalid #{name} attribute #{raw.inspect} in styles"
          end

          Integer(raw, 10)
        end

        def boolean_attribute(element, name, default)
          raw = attribute(element, name)
          return default if raw.nil? || raw.empty?

          case raw
          when "1", "true" then true
          when "0", "false" then false
          else
            raise InvalidWorkbookError,
                  "invalid #{name} attribute #{raw.inspect} in styles"
          end
        end

        # --- Workbook sheets ---

        def parse_sheets(archive, workbook_root, relationships,
                         shared_strings, styles)
          sheets_node = child_elements(workbook_root, "sheets", MAIN_NS)
            .first
          raise InvalidWorkbookError, "workbook has no sheets" if sheets_node.nil?

          sheet_nodes = child_elements(sheets_node, "sheet", MAIN_NS)
          raise InvalidWorkbookError, "workbook has no sheets" if sheet_nodes.empty?

          seen_names = {}
          sheet_nodes.map do |sheet_node|
            parse_sheet(archive, sheet_node, relationships, shared_strings,
                        styles, seen_names)
          end
        end

        def parse_sheet(archive, sheet_node, relationships, shared_strings,
                        styles, seen_names)
          name = attribute(sheet_node, "name")
          if name.nil? || name.empty?
            raise InvalidWorkbookError, "workbook sheet missing name"
          end

          key = name.downcase
          if seen_names.key?(key)
            raise InvalidWorkbookError, "duplicate sheet name #{name.inspect}"
          end

          seen_names[key] = true
          state = attribute(sheet_node, "state") || "visible"
          unless SHEET_STATES.include?(state)
            raise InvalidWorkbookError,
                  "sheet #{name.inspect} has invalid state #{state.inspect}"
          end
          target = resolve_sheet_target(archive, sheet_node, name,
                                        relationships)
          root = parse_root(archive.content(target), target, "worksheet",
                            MAIN_NS)
          cells = parse_cells(root, name, shared_strings, styles, target)
          Sheet.new(name: name, state: state, path: target, cells: cells)
        end

        def resolve_sheet_target(archive, sheet_node, name, relationships)
          rel_id = attribute(sheet_node, "id")
          if rel_id.nil? || rel_id.empty?
            raise InvalidWorkbookError,
                  "sheet #{name.inspect} missing relationship id"
          end
          target = relationships[rel_id]
          if target.nil?
            raise InvalidWorkbookError,
                  "sheet #{name.inspect} relationship #{rel_id.inspect} " \
                  "not found"
          end
          unless archive.include?(target)
            raise InvalidWorkbookError,
                  "sheet #{name.inspect} part #{target.inspect} missing"
          end

          target
        end

        # --- Worksheet cells ---

        def parse_cells(root, sheet_name, shared_strings, styles, path)
          sheet_data = child_elements(root, "sheetData", MAIN_NS).first
          return [] if sheet_data.nil?

          cells = {}
          row_index = 0
          child_elements(sheet_data, "row", MAIN_NS).each do |row_node|
            row_index = parse_row_index(row_node, row_index, sheet_name, path)
            next_col = 0
            child_elements(row_node, "c", MAIN_NS).each do |cell_node|
              next_col, ref = cell_reference(cell_node, row_index, next_col,
                                             sheet_name, path)
              if cells.key?(ref)
                raise InvalidWorkbookError,
                      "duplicate cell #{ref.inspect} in sheet " \
                      "#{sheet_name.inspect}"
              end
              cells[ref] = parse_cell(cell_node, ref, row_index, next_col,
                                      shared_strings, styles, path)
            end
          end
          cells.values
        end

        def parse_row_index(row_node, previous, sheet_name, path)
          raw = attribute(row_node, "r")
          return previous + 1 if raw.nil? || raw.empty?

          index = integer_value(raw, "row number", sheet_name, path)
          if index.nil? || index < 1
            raise InvalidWorkbookError,
                  "invalid row number #{raw.inspect} in sheet " \
                  "#{sheet_name.inspect} (#{path.inspect})"
          end
          index
        end

        def cell_reference(cell_node, row_index, next_col, sheet_name, path)
          ref = attribute(cell_node, "r")
          if ref.nil? || ref.empty?
            column = next_col + 1
            return [column,
                    "#{Cell.column_name(column)}#{row_index}"]
          end

          ref = ref.upcase
          begin
            row, column = Cell.parse_ref(ref)
          rescue ArgumentError
            raise InvalidWorkbookError,
                  "invalid cell reference #{ref.inspect} in sheet " \
                  "#{sheet_name.inspect} (#{path.inspect})"
          end
          if row != row_index
            raise InvalidWorkbookError,
                  "cell #{ref.inspect} row does not match row #{row_index} " \
                  "in sheet #{sheet_name.inspect} (#{path.inspect})"
          end
          [column, ref]
        end

        def parse_cell(cell_node, ref, row, column, shared_strings, styles,
                       path)
          type_attr = attribute(cell_node, "t")
          type_token = type_attr.nil? || type_attr.empty? ? "n" : type_attr
          type = CELL_TYPES[type_token]
          if type.nil?
            raise InvalidWorkbookError,
                  "unknown cell type #{type_token.inspect} at #{ref} in " \
                  "#{path.inspect}"
          end

          style = resolve_style(cell_node, styles, ref, path)
          formula = parse_formula(cell_node)
          value = parse_cell_value(cell_node, type_token, shared_strings,
                                   ref, path)
          Cell.new(ref: ref, row: row, column: column, type: type,
                   value: value, formula: formula, style: style)
        end

        def resolve_style(cell_node, styles, ref, path)
          raw = attribute(cell_node, "s")
          style_id = if raw.nil? || raw.empty?
                       0
                     else
                       integer_value(raw, "style index", ref, path)
                     end
          if style_id.nil? || style_id.negative?
            raise InvalidWorkbookError,
                  "invalid style index #{raw.inspect} at #{ref} in " \
                  "#{path.inspect}"
          end
          if styles.empty?
            return Style::DEFAULT if style_id.zero?

            raise InvalidWorkbookError,
                  "cell style #{style_id} undefined at #{ref} in " \
                  "#{path.inspect}"
          end

          style = styles[style_id]
          if style.nil?
            raise InvalidWorkbookError,
                  "cell style #{style_id} undefined at #{ref} in " \
                  "#{path.inspect}"
          end
          style
        end

        def parse_formula(cell_node)
          node = child_elements(cell_node, "f", MAIN_NS).first
          return nil if node.nil?

          text = text_content(node).strip
          text.empty? ? nil : text
        end

        def parse_cell_value(cell_node, type_token, shared_strings, ref, path)
          case type_token
          when "s" then shared_string_value(cell_node, shared_strings, ref,
                                            path)
          when "inlineStr" then inline_string_value(cell_node)
          when "str" then string_value(cell_node)
          when "b" then boolean_value(cell_node, ref, path)
          when "e", "d" then string_value(cell_node)
          else numeric_value(cell_node, ref, path)
          end
        end

        def value_node(cell_node)
          child_elements(cell_node, "v", MAIN_NS).first
        end

        def string_value(cell_node)
          node = value_node(cell_node)
          node.nil? ? nil : text_content(node)
        end

        def inline_string_value(cell_node)
          node = child_elements(cell_node, "is", MAIN_NS).first
          node.nil? ? nil : rich_text(node)
        end

        def shared_string_value(cell_node, shared_strings, ref, path)
          node = value_node(cell_node)
          raw = node.nil? ? "" : text_content(node).strip
          unless raw.match?(/\A[0-9]+\z/)
            raise InvalidWorkbookError,
                  "invalid shared string index #{raw.inspect} at #{ref} in " \
                  "#{path.inspect}"
          end

          index = Integer(raw, 10)
          if index >= shared_strings.length
            raise InvalidWorkbookError,
                  "shared string index #{index} out of range at #{ref} in " \
                  "#{path.inspect}"
          end
          shared_strings[index]
        end

        def boolean_value(cell_node, ref, path)
          node = value_node(cell_node)
          raw = node.nil? ? "" : text_content(node).strip
          return nil if raw.empty?

          case raw
          when "1", "true" then true
          when "0", "false" then false
          else
            raise InvalidWorkbookError,
                  "invalid boolean value #{raw.inspect} at #{ref} in " \
                  "#{path.inspect}"
          end
        end

        def numeric_value(cell_node, ref, path)
          raw = string_value(cell_node)
          return nil if raw.nil? || raw.strip.empty?

          canonical_number(raw.strip, ref, path)
        end

        NUMBER_PATTERN =
          /\A([+-]?)(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?\z/

        def canonical_number(text, ref, path)
          match = NUMBER_PATTERN.match(text)
          int_part = match ? match[2] : ""
          frac_part = match ? match[3].to_s : ""
          if match.nil? || (int_part.empty? && frac_part.empty?)
            invalid_number!(text, ref, path)
          end

          exponent = parse_number_exponent(match[4], text, ref, path)
          digits = int_part + frac_part
          decimal_pos = int_part.length + exponent
          stripped = digits.sub(/\A0+/, "")
          decimal_pos -= digits.length - stripped.length
          return "0" if stripped.empty?

          if decimal_pos > 400 || decimal_pos < -400
            out_of_range_number!(text, ref, path)
          end

          normalized = format_decimal(stripped, decimal_pos)
          match[1] == "-" ? "-#{normalized}" : normalized
        end

        def parse_number_exponent(raw, text, ref, path)
          return 0 if raw.nil?

          if raw.length > 4
            out_of_range_number!(text, ref, path)
          end

          Integer(raw, 10)
        end

        def format_decimal(digits, decimal_pos)
          normalized = if decimal_pos <= 0
                         "0.#{'0' * -decimal_pos}#{digits}"
                       elsif decimal_pos >= digits.length
                         digits + ("0" * (decimal_pos - digits.length))
                       else
                         "#{digits[0, decimal_pos]}.#{digits[decimal_pos..]}"
                       end
          if normalized.include?(".")
            normalized = normalized.sub(/0+\z/, "").delete_suffix(".")
          end
          normalized
        end

        def invalid_number!(text, ref, path)
          raise InvalidWorkbookError,
                "invalid numeric value #{text.inspect} at #{ref} in " \
                "#{path.inspect}"
        end

        def out_of_range_number!(text, ref, path)
          raise InvalidWorkbookError,
                "numeric value out of range #{text.inspect} at #{ref} in " \
                "#{path.inspect}"
        end

        def integer_value(raw, label, sheet_or_ref, path)
          unless raw.match?(/\A[0-9]+\z/)
            raise InvalidWorkbookError,
                  "invalid #{label} #{raw.inspect} in #{sheet_or_ref} " \
                  "(#{path.inspect})"
          end

          Integer(raw, 10)
        end
      end
    end
  end
end
