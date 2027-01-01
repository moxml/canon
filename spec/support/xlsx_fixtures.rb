# frozen_string_literal: true

require "support/zip_builder"

# Synthetic XLSX workbook fixtures for the cell-level model and diff
# specs (moxml/canon#535). Every workbook is built in memory with
# {ZipBuilder} from plain Ruby model hashes — no binary fixtures, no
# external tools, fully deterministic.
module XlsxFixtures
  MAIN_NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
  REL_NS =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
  PKG_REL_NS =
    "http://schemas.openxmlformats.org/package/2006/relationships"
  CONTENT_TYPES_NS =
    "http://schemas.openxmlformats.org/package/2006/content-types"
  CT_PREFIX =
    "application/vnd.openxmlformats-officedocument.spreadsheetml"

  SHARED_STRINGS = [
    "Item",
    "Amount",
    "Widget",
    "Total",
    "Service",
    ["Hours ", "worked"],
  ].freeze

  STYLES = [
    { num_fmt_id: 0, font_id: 0, fill_id: 0, border_id: 0 },
    { num_fmt_id: 0, font_id: 1, fill_id: 0, border_id: 0 },
    { num_fmt_id: 4, font_id: 0, fill_id: 0, border_id: 0 },
    {
      num_fmt_id: 0, font_id: 0, fill_id: 0, border_id: 0,
      horizontal: "center", vertical: "top", wrap_text: true
    },
  ].freeze

  BASE_SHEETS = [
    {
      name: "Summary",
      cells: [
        { ref: "A1", kind: :shared, value: "Item", style: 1 },
        { ref: "B1", kind: :shared, value: "Amount", style: 1 },
        { ref: "C1", kind: :inline_string, value: "Note", style: 3 },
        { ref: "A2", kind: :shared, value: "Widget" },
        { ref: "B2", kind: :number, value: "100", style: 2 },
        { ref: "C2", kind: :shared, value: ["Hours ", "worked"] },
        { ref: "A3", kind: :shared, value: "Total" },
        {
          ref: "B3", kind: :number, value: "100", style: 2,
          formula: "SUM(B2:B2)"
        },
        { ref: "C3", kind: :boolean, value: true },
        { ref: "D3", kind: :error, value: "#DIV/0!" },
      ],
    },
    {
      name: "Notes",
      state: "hidden",
      cells: [
        { ref: "A1", kind: :inline_string, value: "Draft notes" },
        { ref: "B2", kind: :number, value: "2.50" },
      ],
    },
  ].freeze

  CHANGED_SHEETS = [
    {
      name: "Summary",
      cells: [
        { ref: "A1", kind: :shared, value: "Item", style: 2 },
        { ref: "B1", kind: :shared, value: "Amount", style: 1 },
        { ref: "C1", kind: :inline_string, value: "Note", style: 3 },
        { ref: "A2", kind: :shared, value: "Widget" },
        { ref: "B2", kind: :number, value: "120", style: 2 },
        { ref: "C2", kind: :shared, value: ["Hours ", "worked"] },
        { ref: "A3", kind: :shared, value: "Total" },
        {
          ref: "B3", kind: :number, value: "120", style: 2,
          formula: "SUM(B2:B4)"
        },
        { ref: "C3", kind: :boolean, value: false },
        { ref: "E3", kind: :shared, value: "Service" },
      ],
    },
    { name: "Notes", state: "hidden", cells: BASE_SHEETS[1][:cells] },
  ].freeze

  SHEET_ADDED_SHEETS = [
    *BASE_SHEETS,
    {
      name: "Appendix",
      cells: [
        { ref: "A1", kind: :shared, value: "Service", style: 1 },
      ],
    },
  ].freeze

  SHEET_REMOVED_SHEETS = [BASE_SHEETS.first].freeze

  module_function

  def base(**options)
    build(**options)
  end

  def changed(**options)
    build(sheets: CHANGED_SHEETS, **options)
  end

  def sheet_added(**options)
    build(sheets: SHEET_ADDED_SHEETS, **options)
  end

  def sheet_removed(**options)
    build(sheets: SHEET_REMOVED_SHEETS, **options)
  end

  def build(**options)
    sheets = options.fetch(:sheets, BASE_SHEETS)
    shared_strings = options.fetch(:shared_strings, SHARED_STRINGS)
    styles = options.fetch(:styles, STYLES)
    entries = entries_for(
      sheets: sheets, shared_strings: shared_strings, styles: styles,
      workbook_xml: options[:workbook_xml],
      rels_xml: options[:rels_xml],
      content_types_xml: options[:content_types_xml],
      shared_strings_xml: options[:shared_strings_xml],
      styles_xml: options[:styles_xml],
      worksheet_xmls: options.fetch(:worksheet_xmls, {})
    )
    drop = options.fetch(:drop, [])
    extra = options.fetch(:extra, [])
    entries = entries.reject { |entry| drop.include?(entry[:name]) }
    ZipBuilder.build(entries + extra)
  end

  def entries_for(sheets:, shared_strings:, styles:, workbook_xml:,
                  rels_xml:, content_types_xml:, shared_strings_xml:,
                  styles_xml:, worksheet_xmls:)
    entries = [
      {
        name: "[Content_Types].xml",
        data: content_types_xml || content_types_doc(sheets.length),
      },
      { name: "_rels/.rels", data: root_rels_doc },
      { name: "xl/workbook.xml", data: workbook_xml || workbook_doc(sheets) },
      {
        name: "xl/_rels/workbook.xml.rels",
        data: rels_xml || rels_doc(sheets.length),
      },
      {
        name: "xl/sharedStrings.xml",
        data: shared_strings_xml || shared_strings_doc(shared_strings),
      },
      { name: "xl/styles.xml", data: styles_xml || styles_doc(styles) },
    ]
    sheets.each_with_index do |sheet, index|
      entries << {
        name: "xl/worksheets/sheet#{index + 1}.xml",
        data: worksheet_xmls[index + 1] ||
          worksheet_doc(sheet[:cells] || [], shared_strings: shared_strings),
      }
    end
    entries
  end

  def workbook_doc(sheets)
    nodes = sheets.each_with_index.map do |sheet, index|
      state = sheet[:state]
      state_attr = state ? %( state="#{escape(state)}") : ""
      %(<sheet name="#{escape(sheet[:name])}" sheetId="#{index + 1}" ) +
        %(r:id="rId#{index + 1}"#{state_attr}/>)
    end
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <workbook xmlns="#{MAIN_NS}" xmlns:r="#{REL_NS}"><sheets>#{nodes.join}</sheets></workbook>
    XML
  end

  def rels_doc(sheet_count)
    rels = (1..sheet_count).map do |index|
      { id: "rId#{index}", type: "worksheet",
        target: "worksheets/sheet#{index}.xml" }
    end
    rels << { id: "rIdShared", type: "sharedStrings",
              target: "sharedStrings.xml" }
    rels << { id: "rIdStyles", type: "styles", target: "styles.xml" }
    nodes = rels.map do |rel|
      %(<Relationship Id="#{rel[:id]}" ) +
        %(Type="#{REL_NS}/#{rel[:type]}" Target="#{rel[:target]}"/>)
    end
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Relationships xmlns="#{PKG_REL_NS}">#{nodes.join}</Relationships>
    XML
  end

  def root_rels_doc
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Relationships xmlns="#{PKG_REL_NS}"><Relationship Id="rId1" Type="#{REL_NS}/officeDocument" Target="xl/workbook.xml"/></Relationships>
    XML
  end

  def content_types_doc(sheet_count)
    defaults = [
      { extension: "rels",
        content_type: "application/vnd.openxmlformats-package." \
                      "relationships+xml" },
      { extension: "xml", content_type: "application/xml" },
    ]
    overrides = [
      { part: "/xl/workbook.xml",
        content_type: "#{CT_PREFIX}.sheet.main+xml" },
      { part: "/xl/sharedStrings.xml",
        content_type: "#{CT_PREFIX}.sharedStrings+xml" },
      { part: "/xl/styles.xml",
        content_type: "#{CT_PREFIX}.styles+xml" },
    ]
    (1..sheet_count).each do |index|
      overrides << {
        part: "/xl/worksheets/sheet#{index}.xml",
        content_type: "#{CT_PREFIX}.worksheet+xml",
      }
    end
    defaults_xml = defaults.map do |entry|
      %(<Default Extension="#{entry[:extension]}" ) +
        %(ContentType="#{entry[:content_type]}"/>)
    end
    overrides_xml = overrides.map do |entry|
      %(<Override PartName="#{entry[:part]}" ) +
        %(ContentType="#{entry[:content_type]}"/>)
    end
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Types xmlns="#{CONTENT_TYPES_NS}">#{defaults_xml.join}#{overrides_xml.join}</Types>
    XML
  end

  def shared_strings_doc(strings)
    nodes = strings.map do |item|
      if item.is_a?(Array)
        runs = item.map { |run| %(<r><t>#{escape(run)}</t></r>) }.join
        "<si>#{runs}</si>"
      else
        "<si><t>#{escape(item)}</t></si>"
      end
    end
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <sst xmlns="#{MAIN_NS}" count="#{nodes.length}" uniqueCount="#{nodes.length}">#{nodes.join}</sst>
    XML
  end

  def styles_doc(styles)
    xfs = styles.map do |style|
      attrs = {
        numFmtId: style.fetch(:num_fmt_id, 0),
        fontId: style.fetch(:font_id, 0),
        fillId: style.fetch(:fill_id, 0),
        borderId: style.fetch(:border_id, 0),
      }
      attr_xml = attrs.map { |k, v| %(#{k}="#{v}") }.join(" ")
      alignment = alignment_xml(style)
      if alignment
        %(<xf #{attr_xml}>#{alignment}</xf>)
      else
        %(<xf #{attr_xml}/>)
      end
    end
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <styleSheet xmlns="#{MAIN_NS}"><cellXfs count="#{xfs.length}">#{xfs.join}</cellXfs></styleSheet>
    XML
  end

  def alignment_xml(style)
    attrs = []
    attrs << %(horizontal="#{escape(style[:horizontal])}") if style[:horizontal]
    attrs << %(vertical="#{escape(style[:vertical])}") if style[:vertical]
    attrs << %(wrapText="#{style[:wrap_text] ? 1 : 0}") if style.key?(:wrap_text)
    return nil if attrs.empty?

    "<alignment #{attrs.join(' ')}/>"
  end

  def worksheet_doc(cells, shared_strings:)
    sorted = cells.sort_by do |cell|
      ref = cell[:ref]
      col = ref[/\A[A-Z]+/]
      row = ref[/[0-9]+\z/].to_i
      [row, col_bytes(col)]
    end
    rows = sorted.group_by { |cell| cell[:ref][/[0-9]+\z/].to_i }
    rows_xml = rows.map do |row_index, row_cells|
      cells_xml = row_cells.map do |cell|
        cell_xml(cell, shared_strings)
      end
      %(<row r="#{row_index}">#{cells_xml.join}</row>)
    end
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <worksheet xmlns="#{MAIN_NS}"><sheetData>#{rows_xml.join}</sheetData></worksheet>
    XML
  end

  def col_bytes(letters)
    letters.each_byte.reduce(0) do |acc, byte|
      (acc * 26) + (byte - 64)
    end
  end

  def cell_xml(cell, shared_strings)
    attrs = [%(r="#{escape(cell[:ref])}")]
    attrs << %(s="#{cell[:style]}") if cell.key?(:style)
    kind = cell[:kind] || :number
    body = +""
    if cell[:formula]
      body << "<f>#{escape(cell[:formula])}</f>"
    end
    attrs << %(t="#{type_attribute(kind)}") if type_attribute(kind)
    body << cell_body(cell, kind, shared_strings)
    %(<c #{attrs.join(' ')}>#{body}</c>)
  end

  TYPE_ATTRIBUTES = {
    shared: "s",
    inline_string: "inlineStr",
    string: "str",
    boolean: "b",
    error: "e",
    date: "d",
  }.freeze

  def type_attribute(kind)
    TYPE_ATTRIBUTES[kind]
  end

  def cell_body(cell, kind, shared_strings)
    case kind
    when :inline_string
      "<is><t>#{escape(cell[:value])}</t></is>"
    when :shared
      index = cell.key?(:index) ? cell[:index] : shared_strings.index(cell[:value])
      raise ArgumentError, "unknown shared string #{cell[:value].inspect}" if index.nil?

      "<v>#{index}</v>"
    when :boolean
      "<v>#{cell[:value] ? 1 : 0}</v>"
    else
      value = cell[:value]
      value.nil? ? "" : "<v>#{escape(value.to_s)}</v>"
    end
  end

  def escape(value)
    value.to_s
      .gsub("&", "&amp;")
      .gsub("<", "&lt;")
      .gsub(">", "&gt;")
      .gsub('"', "&quot;")
      .gsub("'", "&apos;")
  end
end
