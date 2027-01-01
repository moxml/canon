# frozen_string_literal: true

require "spec_helper"
require "support/package_fixtures"
require "support/xlsx_fixtures"

RSpec.describe Canon::Package::Xlsx do
  def parsed
    @parsed ||= described_class.parse(XlsxFixtures.base)
  end

  def diff_between(first, second)
    described_class.diff(first, second)
  end

  def empty_worksheet
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?><worksheet xmlns=\"#{XlsxFixtures::MAIN_NS}\"><sheetData/></worksheet>"
  end

  def worksheet_with(cells_xml)
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <worksheet xmlns="#{XlsxFixtures::MAIN_NS}"><sheetData>#{cells_xml}</sheetData></worksheet>
    XML
  end

  def style_hash(num_fmt: 0, font: 0, fill: 0, border: 0,
                 horizontal: nil, vertical: nil, wrap: false)
    {
      num_fmt_id: num_fmt, font_id: font, fill_id: fill, border_id: border,
      horizontal: horizontal, vertical: vertical, wrap_text: wrap
    }
  end

  describe "workbook model" do
    it "parses sheets in workbook order with paths and states" do
      expect(parsed.sheet_names).to eq(["Summary", "Notes"])
      summary = parsed.sheet("Summary")
      expect(summary.name).to eq("Summary")
      expect(summary.state).to eq("visible")
      expect(summary.path).to eq("xl/worksheets/sheet1.xml")
      expect(summary.cell_count).to eq(10)
      notes = parsed.sheet("Notes")
      expect(notes.state).to eq("hidden")
      expect(notes.path).to eq("xl/worksheets/sheet2.xml")
      expect(parsed.sheet("Missing")).to be_nil
    end

    it "resolves shared strings, rich text, inline strings and styles" do
      expect(parsed.shared_strings).to eq(
        ["Item", "Amount", "Widget", "Total", "Service", "Hours worked"],
      )
      summary = parsed.sheet("Summary")
      expect(summary.cell("A1").value).to eq("Item")
      expect(summary.cell("A1").type).to eq(:shared_string)
      expect(summary.cell("A1").style.to_h).to eq(style_hash(font: 1))
      expect(summary.cell("C2").value).to eq("Hours worked")
      expect(summary.cell("C1").type).to eq(:inline_string)
      expect(summary.cell("C1").value).to eq("Note")
      expect(summary.cell("C1").style.to_h).to eq(
        style_hash(horizontal: "center", vertical: "top", wrap: true),
      )
      expect(parsed.styles.length).to eq(4)
      expect(parsed.styles[2].num_fmt_id).to eq(4)
    end

    it "parses canonical numbers, formulas, booleans and errors" do
      summary = parsed.sheet("Summary")
      expect(summary.cell("B2").type).to eq(:number)
      expect(summary.cell("B2").value).to eq("100")
      expect(summary.cell("B2").style.num_fmt_id).to eq(4)
      expect(summary.cell("B3").formula).to eq("SUM(B2:B2)")
      expect(summary.cell("B3").value).to eq("100")
      expect(summary.cell("C3").type).to eq(:boolean)
      expect(summary.cell("C3").value).to be(true)
      expect(summary.cell("D3").type).to eq(:error)
      expect(summary.cell("D3").value).to eq("#DIV/0!")
      expect(parsed.sheet("Notes").cell("B2").value).to eq("2.5")
    end

    it "exposes cell geometry, lookup and value equality" do
      summary = parsed.sheet("Summary")
      cell = summary.cell("A1")
      expect(cell.ref).to eq("A1")
      expect(cell.row).to eq(1)
      expect(cell.column).to eq(1)
      expect(cell.column_name).to eq("A")
      expect(summary.cell("a1")).to eq(cell)
      expect(cell.to_h).to include(
        ref: "A1", row: 1, column: 1, type: :shared_string,
        value: "Item", formula: nil
      )
      expect(described_class::Cell.parse_ref("AA10")).to eq([10, 27])
      expect(described_class::Cell.column_name(27)).to eq("AA")
      expect(parsed).to eq(described_class.parse(XlsxFixtures.base))
      expect(parsed.hash).to eq(described_class.parse(XlsxFixtures.base).hash)
      expect(parsed.to_h.keys).to eq(%i[sheets shared_strings styles])
      expect(parsed.to_h[:sheets].first[:cells].length).to eq(10)
    end

    it "canonicalizes numeric lexical forms to exact decimal strings" do
      forms = ["1e3", ".5", "002.50", "-0.0", "1.5e-2", "100.0", "100"]
      sheets = [
        {
          name: "N",
          cells: forms.each_with_index.map do |value, index|
            { ref: "A#{index + 1}", kind: :number, value: value }
          end,
        },
      ]
      workbook = described_class.parse(XlsxFixtures.build(sheets: sheets))
      expect(workbook.sheet("N").cells.map(&:value)).to eq(
        ["1000", "0.5", "2.5", "0", "0.015", "100", "100"],
      )
    end

    it "derives missing row and cell references from document order" do
      raw = worksheet_with(
        %(<row><c><v>1</v></c><c><v>2</v></c></row><row><c><v>3</v></c></row>),
      )
      workbook = described_class.parse(
        XlsxFixtures.build(
          worksheet_xmls: { 1 => raw, 2 => empty_worksheet },
        ),
      )
      cells = workbook.sheet("Summary").cells
      expect(cells.map(&:ref)).to eq(["A1", "B1", "A2"])
      expect(cells.map(&:value)).to eq(["1", "2", "3"])
      expect(cells.last.row).to eq(2)
    end

    it "rejects invalid cell references and column indexes" do
      expect { described_class::Cell.parse_ref("1A") }
        .to raise_error(ArgumentError)
      expect { described_class::Cell.column_name(0) }
        .to raise_error(ArgumentError)
    end
  end

  describe "semantic cell diff" do
    let(:result) do
      diff_between(XlsxFixtures.base, XlsxFixtures.changed)
    end

    it "reports value, formula and style changes as field entries" do
      changes = result.differences.first(5).map(&:to_h)
      expect(changes).to eq(
        [
          {
            path: "Summary!A1/style", kind: :changed, scope: :cell,
            sheet: "Summary", cell: "A1", field: :style,
            before: style_hash(font: 1), after: style_hash(num_fmt: 4)
          },
          {
            path: "Summary!B2/value", kind: :changed, scope: :cell,
            sheet: "Summary", cell: "B2", field: :value,
            before: "100", after: "120"
          },
          {
            path: "Summary!B3/value", kind: :changed, scope: :cell,
            sheet: "Summary", cell: "B3", field: :value,
            before: "100", after: "120"
          },
          {
            path: "Summary!B3/formula", kind: :changed, scope: :cell,
            sheet: "Summary", cell: "B3", field: :formula,
            before: "SUM(B2:B2)", after: "SUM(B2:B4)"
          },
          {
            path: "Summary!C3/value", kind: :changed, scope: :cell,
            sheet: "Summary", cell: "C3", field: :value,
            before: true, after: false
          },
        ],
      )
    end

    it "reports added and removed cells with full cell payloads" do
      removed, added = result.differences.last(2)
      expect(removed.to_h).to include(
        path: "Summary!D3", kind: :removed, scope: :cell,
        sheet: "Summary", cell: "D3", field: nil, after: nil
      )
      expect(removed.before).to include(
        ref: "D3", type: :error, value: "#DIV/0!",
      )
      expect(added.to_h).to include(
        path: "Summary!E3", kind: :added, scope: :cell,
        sheet: "Summary", cell: "E3", field: nil, before: nil
      )
      expect(added.after).to include(
        ref: "E3", type: :shared_string, value: "Service",
      )
    end

    it "summarizes changes deterministically by sheet and kind" do
      expect(result.equivalent?).to be(false)
      expect(result.summary).to eq(
        sheets_added: 0, sheets_removed: 0, sheets_changed: 0,
        cells_added: 1, cells_removed: 1, cells_changed: 4,
        differences: 7
      )
      expect(result.cells_added).to eq(["Summary!E3"])
      expect(result.cells_removed).to eq(["Summary!D3"])
      expect(result.cells_changed)
        .to eq(["Summary!A1", "Summary!B2", "Summary!B3", "Summary!C3"])
      expect(result.sheets_added).to eq([])
      expect(result.sheet_differences).to eq([])
      expect(result.cell_differences.length).to eq(7)
      expect(result.by_sheet.keys).to eq(["Summary"])
      expect(result.by_sheet["Summary"].length).to eq(7)
    end

    it "is value-equal across repeated diffs and equivalent for same workbooks" do
      expect(result).to eq(diff_between(XlsxFixtures.base, XlsxFixtures.changed))
      expect(result.hash).to eq(
        diff_between(XlsxFixtures.base, XlsxFixtures.changed).hash,
      )
      expect(result.to_h[:equivalent]).to be(false)
      expect(result.to_h[:differences].length).to eq(7)
      same = diff_between(XlsxFixtures.base, XlsxFixtures.base)
      expect(same.equivalent?).to be(true)
      expect(same.differences).to eq([])
      expect(same.summary.values).to all(eq(0))
    end

    it "canonicalizes numerically equal values and compares inline cells" do
      a = XlsxFixtures.build(sheets: [
                               { name: "S", cells: [{ ref: "A1", kind: :number, value: "100.0" }] },
                             ])
      b = XlsxFixtures.build(sheets: [
                               { name: "S", cells: [{ ref: "A1", kind: :number, value: "100" }] },
                             ])
      expect(diff_between(a, b).equivalent?).to be(true)
    end
  end

  describe "sheet-level diff" do
    it "reports added sheets with their summary and no cell entries" do
      result = diff_between(XlsxFixtures.base, XlsxFixtures.sheet_added)
      expect(result.differences.map(&:to_h)).to eq(
        [
          {
            path: "Appendix", kind: :added, scope: :sheet,
            sheet: "Appendix", cell: nil, field: nil, before: nil,
            after: {
              name: "Appendix", state: "visible",
              path: "xl/worksheets/sheet3.xml", cell_count: 1
            }
          },
        ],
      )
      expect(result.sheets_added).to eq(["Appendix"])
      expect(result.summary[:sheets_added]).to eq(1)
      expect(result.summary[:cells_added]).to eq(0)
    end

    it "reports removed sheets with their summary" do
      result = diff_between(XlsxFixtures.base, XlsxFixtures.sheet_removed)
      expect(result.differences.map(&:to_h)).to eq(
        [
          {
            path: "Notes", kind: :removed, scope: :sheet,
            sheet: "Notes", cell: nil, field: nil,
            before: {
              name: "Notes", state: "hidden",
              path: "xl/worksheets/sheet2.xml", cell_count: 2
            },
            after: nil
          },
        ],
      )
      expect(result.sheets_removed).to eq(["Notes"])
      expect(result.summary[:sheets_removed]).to eq(1)
    end

    it "reports sheet state changes with a stable field path" do
      sheets = XlsxFixtures::BASE_SHEETS.map do |sheet|
        sheet[:name] == "Notes" ? sheet.merge(state: "visible") : sheet
      end
      changed_state = XlsxFixtures.build(sheets: sheets)
      result = diff_between(XlsxFixtures.base, changed_state)
      expect(result.differences.map(&:to_h)).to eq(
        [
          {
            path: "Notes/state", kind: :changed, scope: :sheet,
            sheet: "Notes", cell: nil, field: :state,
            before: "hidden", after: "visible"
          },
        ],
      )
      expect(result.sheets_changed).to eq(["Notes"])
    end
  end

  describe "malformed workbook refusals" do
    it "refuses non-XLSX packages" do
      expect { described_class.parse(PackageFixtures.ooxml) }
        .to raise_error(Canon::Package::InvalidWorkbookError, /not an XLSX/)
      expect { described_class.parse("not a zip") }
        .to raise_error(Canon::Package::MalformedPackageError)
    end

    it "refuses malformed or missing workbook parts" do
      bad_xml = XlsxFixtures.build(workbook_xml: "<workbook")
      expect { described_class.parse(bad_xml) }
        .to raise_error(Canon::Package::PartParseError)
      missing = XlsxFixtures.build(drop: ["xl/workbook.xml"])
      expect { described_class.parse(missing) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /missing workbook part/)
      wrong_root = XlsxFixtures.build(
        workbook_xml: %(<notWorkbook xmlns="#{XlsxFixtures::MAIN_NS}"/>),
      )
      expect { described_class.parse(wrong_root) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /unexpected root element/)
      wrong_ns = XlsxFixtures.build(
        workbook_xml: %(<workbook xmlns="urn:wrong"/>),
      )
      expect { described_class.parse(wrong_ns) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /unexpected root element/)
    end

    it "refuses duplicate sheet names and invalid sheet states" do
      duplicate = XlsxFixtures.build(sheets: [
                                       { name: "Dup", cells: [] },
                                       { name: "dup", cells: [] },
                                     ])
      expect { described_class.parse(duplicate) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /duplicate sheet name/)
      bad_state = XlsxFixtures.build(sheets: [
                                       { name: "Hidden", state: "mystery", cells: [] },
                                     ])
      expect { described_class.parse(bad_state) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /invalid state/)
    end

    it "refuses unresolved relationships and missing sheet parts" do
      empty_rels = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="#{XlsxFixtures::PKG_REL_NS}"/>
      XML
      no_rel = XlsxFixtures.build(rels_xml: empty_rels)
      expect { described_class.parse(no_rel) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /relationship "rId1" not found/)
      missing_sheet = XlsxFixtures.build(
        drop: ["xl/worksheets/sheet1.xml"],
      )
      expect { described_class.parse(missing_sheet) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /sheet "Summary" part/)
    end

    it "refuses malformed relationships XML and duplicate relationship ids" do
      duplicate_rels = XlsxFixtures.build(rels_xml: <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="#{XlsxFixtures::PKG_REL_NS}">
          <Relationship Id="rId1" Type="x" Target="worksheets/sheet1.xml"/>
          <Relationship Id="rId1" Type="x" Target="worksheets/sheet1.xml"/>
        </Relationships>
      XML
      expect { described_class.parse(duplicate_rels) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /duplicate relationship Id/)
      malformed_rels = XlsxFixtures.build(rels_xml: "<Relationships")
      expect { described_class.parse(malformed_rels) }
        .to raise_error(Canon::Package::PartParseError)
    end

    it "refuses malformed cells, unknown types and invalid references" do
      bad_ref = XlsxFixtures.build(worksheet_xmls: {
                                     1 => worksheet_with(
                                       %(<row r="1"><c r="1A"><v>1</v></c></row>),
                                     ),
                                     2 => empty_worksheet,
                                   })
      expect { described_class.parse(bad_ref) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /invalid cell reference/)
      bad_type = XlsxFixtures.build(worksheet_xmls: {
                                      1 => worksheet_with(%(<row r="1"><c r="A1" t="bogus"/></row>)),
                                      2 => empty_worksheet,
                                    })
      expect { described_class.parse(bad_type) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /unknown cell type/)
      duplicate_cell = XlsxFixtures.build(worksheet_xmls: {
                                            1 => worksheet_with(
                                              %(<row r="1"><c r="A1"><v>1</v></c><c r="A1"><v>2</v></c></row>),
                                            ),
                                            2 => empty_worksheet,
                                          })
      expect { described_class.parse(duplicate_cell) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /duplicate cell/)
    end

    it "refuses out-of-range shared strings, bad numbers and bad styles" do
      bad_shared = XlsxFixtures.build(worksheet_xmls: {
                                        1 => worksheet_with(
                                          %(<row r="1"><c r="A1" t="s"><v>99</v></c></row>),
                                        ),
                                        2 => empty_worksheet,
                                      })
      expect { described_class.parse(bad_shared) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /shared string index 99 out of range/)
      bad_number = XlsxFixtures.build(worksheet_xmls: {
                                        1 => worksheet_with(
                                          %(<row r="1"><c r="A1"><v>abc</v></c></row>),
                                        ),
                                        2 => empty_worksheet,
                                      })
      expect { described_class.parse(bad_number) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /invalid numeric value/)
      bad_style = XlsxFixtures.build(worksheet_xmls: {
                                       1 => worksheet_with(
                                         %(<row r="1"><c r="A1" s="99"><v>1</v></c></row>),
                                       ),
                                       2 => empty_worksheet,
                                     })
      expect { described_class.parse(bad_style) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /cell style 99 undefined/)
    end

    it "refuses malformed shared-string and style parts" do
      bad_shared = XlsxFixtures.build(shared_strings_xml: "<sst")
      expect { described_class.parse(bad_shared) }
        .to raise_error(Canon::Package::PartParseError)
      bad_styles = XlsxFixtures.build(styles_xml: "<styleSheet")
      expect { described_class.parse(bad_styles) }
        .to raise_error(Canon::Package::PartParseError)
    end

    it "refuses out-of-range numeric literals" do
      huge = XlsxFixtures.build(worksheet_xmls: {
                                  1 => worksheet_with(
                                    %(<row r="1"><c r="A1"><v>1e400</v></c></row>),
                                  ),
                                  2 => empty_worksheet,
                                })
      expect { described_class.parse(huge) }
        .to raise_error(Canon::Package::InvalidWorkbookError,
                        /numeric value out of range/)
    end
  end

  describe "value objects and facade" do
    it "exposes Package wrappers and Workbook#diff" do
      workbook = Canon::Package.xlsx_workbook(XlsxFixtures.base)
      expect(workbook).to be_a(described_class::Workbook)
      result = Canon::Package.xlsx_diff(
        XlsxFixtures.base, XlsxFixtures.changed
      )
      expect(result).to be_a(described_class::DiffResult)
      expect(result).to eq(
        workbook.diff(described_class.parse(XlsxFixtures.changed)),
      )
    end

    it "validates Difference and DiffResult values" do
      difference = described_class::Difference.new(
        path: "S!A1/value", kind: :changed, scope: :cell,
        sheet: "S", cell: "A1", field: :value, before: "1", after: "2"
      )
      expect(difference.to_h).to eq(
        path: "S!A1/value", kind: :changed, scope: :cell,
        sheet: "S", cell: "A1", field: :value, before: "1", after: "2"
      )
      expect(difference).to eq(difference.dup)
      expect do
        described_class::Difference.new(
          path: "S", kind: :bogus, scope: :sheet, sheet: "S",
        )
      end.to raise_error(ArgumentError, /Unknown difference kind/)
      expect do
        described_class::Difference.new(
          path: "S", kind: :added, scope: :bogus, sheet: "S",
        )
      end.to raise_error(ArgumentError, /Unknown difference scope/)
      expect do
        described_class::Difference.new(
          path: "S", kind: :added, scope: :cell, sheet: "S",
        )
      end.to raise_error(ArgumentError, /cell reference/)
      result = described_class::DiffResult.new(differences: [difference])
      expect(result).to eq(described_class::DiffResult.new(
                             differences: [difference],
                           ))
      expect(result.hash).to eq(
        described_class::DiffResult.new(differences: [difference]).hash,
      )
    end

    it "requires Workbook instances for Differ.diff" do
      expect { described_class::Differ.diff(Object.new, parsed) }
        .to raise_error(ArgumentError, /two Workbook/)
    end
  end
end
