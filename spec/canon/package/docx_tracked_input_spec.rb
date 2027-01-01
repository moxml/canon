# frozen_string_literal: true

require "spec_helper"
require "support/docx_fixtures"
require "support/package_fixtures"

RSpec.describe "Canon::Package::Docx tracked changes input (moxml/canon#534)" do
  let(:docx) { Canon::Package::Docx }
  let(:author) { "A. Reviewer" }
  let(:date) { "2027-01-15T00:00:00Z" }

  def tracked_docx
    @tracked_docx ||= docx.tracked_changes(
      DocxFixtures.before_docx, DocxFixtures.after_docx,
      author: author, date: date
    ).to_docx
  end

  def entries
    docx.tracked_entries(tracked_docx)
  end

  def xml_docx(document_xml)
    DocxFixtures.docx_from_xml(document_xml)
  end

  describe "tracked entry parsing" do
    it "reads w:ins and w:del runs and paragraph marks in order" do
      parsed = entries
      expect(parsed.length).to eq(7)
      expect(parsed.map(&:kind)).to eq(
        %i[insert delete insert delete delete insert insert],
      )
      expect(parsed.map(&:text)).to eq(
        [" and in accordance with the agreed schedule", "30", "45", nil,
         "Schedule A is attached.", nil,
         "Governing law: England and Wales."],
      )
      expect(parsed.map(&:revision_id)).to eq([1, 2, 3, 4, 5, 6, 7])
      expect(parsed.map(&:author).uniq).to eq([author])
      expect(parsed.map(&:date).uniq).to eq([date])
      expect(parsed.map(&:path)).to eq(
        [
          "/w:document/w:body/w:p[3]/w:ins[1]",
          "/w:document/w:body/w:p[4]/w:del[1]",
          "/w:document/w:body/w:p[4]/w:ins[1]",
          "/w:document/w:body/w:p[5]/w:pPr/w:rPr/w:del[1]",
          "/w:document/w:body/w:p[5]/w:del[1]",
          "/w:document/w:body/w:p[7]/w:pPr/w:rPr/w:ins[1]",
          "/w:document/w:body/w:p[7]/w:ins[1]",
        ],
      )
      marks = parsed.select(&:paragraph_mark?)
      expect(marks.map(&:kind)).to eq(%i[delete insert])
      expect(marks.map(&:path)).to eq(
        [
          "/w:document/w:body/w:p[5]/w:pPr/w:rPr/w:del[1]",
          "/w:document/w:body/w:p[7]/w:pPr/w:rPr/w:ins[1]",
        ],
      )
      expect(marks.map(&:text)).to eq([nil, nil])
    end

    it "exposes stable structured entry hashes and value equality" do
      first = entries
      second = docx.tracked_entries(tracked_docx)
      expect(first).to eq(second)
      expect(first.map(&:to_h)).to eq(second.map(&:to_h))
      expect(first.first.to_h).to eq(
        path: "/w:document/w:body/w:p[3]/w:ins[1]",
        kind: :insert,
        text: " and in accordance with the agreed schedule",
        author: author,
        date: date,
        revision_id: 1,
        paragraph_index: 3,
        scope: :run,
        name: nil,
      )
      expect(first.first).to be_insert
      expect(first.first).not_to be_delete
      expect(first.first).not_to be_moved
      expect(first.first).not_to be_paragraph_mark
      expect(Canon::Package.docx_tracked_entries(tracked_docx))
        .to eq(first)
    end

    it "summarizes the parsed tracked changes" do
      expect(docx.tracked_change_summary(entries)).to eq(
        total: 7,
        insertions: 4,
        deletions: 3,
        moves_from: 0,
        moves_to: 0,
        paragraph_marks: 2,
      )
      expect(docx.tracked_change_summary([])).to eq(
        total: 0,
        insertions: 0,
        deletions: 0,
        moves_from: 0,
        moves_to: 0,
        paragraph_marks: 0,
      )
    end

    it "returns no entries for a document without revisions" do
      clean = DocxFixtures.before_docx
      expect(docx.tracked_entries(clean)).to eq([])
      expect(docx.tracked_change_summary(docx.tracked_entries(clean))[:total])
        .to eq(0)
    end

    it "numbers repeated revisions of the same kind within a paragraph" do
      xml = DocxFixtures.document_xml([])
        .sub(
          "<w:body></w:body>",
          "<w:body><w:p>" \
          "<w:ins w:id=\"1\" w:author=\"One\" " \
          "w:date=\"2027-01-01T00:00:00Z\"><w:r><w:t>A</w:t></w:r></w:ins>" \
          "<w:ins w:id=\"2\" w:author=\"Two\" " \
          "w:date=\"2027-01-02T00:00:00Z\"><w:r><w:t>B</w:t></w:r></w:ins>" \
          "</w:p></w:body>",
        )
      parsed = docx.tracked_entries(xml_docx(xml))
      expect(parsed.map(&:path)).to eq(
        [
          "/w:document/w:body/w:p[1]/w:ins[1]",
          "/w:document/w:body/w:p[1]/w:ins[2]",
        ],
      )
      expect(parsed.map(&:text)).to eq(%w[A B])
      expect(parsed.map(&:author)).to eq(%w[One Two])
      expect(parsed.map(&:revision_id)).to eq([1, 2])
    end
  end

  describe "moves" do
    it "parses w:moveFrom and w:moveTo revisions with metadata" do
      xml = DocxFixtures.document_xml([])
        .sub(
          "<w:body></w:body>",
          "<w:body><w:p>" \
          "<w:moveFrom w:id=\"10\" w:author=\"Mover\" " \
          "w:date=\"2027-02-01T00:00:00Z\" w:name=\"move1\">" \
          "<w:r><w:t>Old location</w:t></w:r></w:moveFrom>" \
          "</w:p><w:p>" \
          "<w:moveTo w:id=\"11\" w:author=\"Mover\" " \
          "w:date=\"2027-02-01T00:00:00Z\" w:name=\"move1\">" \
          "<w:r><w:t>New location</w:t></w:r></w:moveTo>" \
          "</w:p></w:body>",
        )
      parsed = docx.tracked_entries(xml_docx(xml))
      expect(parsed.map(&:kind)).to eq(%i[move_from move_to])
      expect(parsed.map(&:text)).to eq(["Old location", "New location"])
      expect(parsed.map(&:path)).to eq(
        [
          "/w:document/w:body/w:p[1]/w:moveFrom[1]",
          "/w:document/w:body/w:p[2]/w:moveTo[1]",
        ],
      )
      expect(parsed.map(&:name)).to eq(%w[move1 move1])
      expect(parsed.map(&:author)).to eq(["Mover", "Mover"])
      expect(parsed.map(&:revision_id)).to eq([10, 11])
      expect(parsed.first).to be_move_from
      expect(parsed.first).to be_moved
      expect(parsed.last).to be_move_to
      expect(parsed.last).to be_moved
      expect(docx.tracked_change_summary(parsed)).to include(
        moves_from: 1, moves_to: 1, paragraph_marks: 0,
      )
    end
  end

  describe "refusals" do
    it "refuses non-DOCX packages and malformed document parts" do
      odf = PackageFixtures.odf
      expect { docx.tracked_entries(odf) }
        .to raise_error(Canon::Package::InvalidDocxError)
      malformed = DocxFixtures.docx_from_xml("<w:document><<<")
      expect { docx.tracked_entries(malformed) }
        .to raise_error(Canon::Package::PartParseError)
      broken = "\x00\x01not a zip"
      expect { docx.tracked_entries(broken) }
        .to raise_error(Canon::Package::MalformedPackageError)
    end

    it "validates TrackedChange values" do
      expect { docx::TrackedChange.new(path: "/x", kind: :bogus) }
        .to raise_error(ArgumentError, /kind/)
      expect do
        docx::TrackedChange.new(path: "/x", kind: :insert, scope: :bogus)
      end.to raise_error(ArgumentError, /scope/)
      entry = docx::TrackedChange.new(
        path: "/w:document/w:body/w:p[1]/w:ins[1]", kind: :insert,
        text: "A", author: "One", date: "2027-01-01T00:00:00Z",
        revision_id: 1, paragraph_index: 1
      )
      expect(entry.to_h).to include(path: entry.path, kind: :insert)
      expect(entry).to eq(entry.dup)
    end
  end
end
