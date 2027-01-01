# frozen_string_literal: true

require "spec_helper"
require "open3"
require "tmpdir"
require "support/docx_fixtures"
require "support/package_fixtures"

RSpec.describe "Canon::Package::Docx tracked changes (moxml/canon#533)" do
  let(:docx) { Canon::Package::Docx }
  let(:author) { "A. Reviewer" }
  let(:date) { "2027-01-15T00:00:00Z" }

  def tracked
    @tracked ||= docx.tracked_changes(
      DocxFixtures.before_docx, DocxFixtures.after_docx,
      author: author, date: date
    )
  end

  def paragraph_hashes(paragraphs)
    paragraphs.map(&:to_h)
  end

  def python_docx_interpreter
    _out, _err, status = Open3.capture3("python3", "-c", "import docx")
    status.success? ? "python3" : nil
  rescue Errno::ENOENT
    nil
  end

  describe "tracked document XML" do
    it "renders w:ins and w:del with author, date and sequential ids" do
      xml = tracked.document_xml
      expect(xml).to start_with(
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<w:document xmlns:w=\"#{docx::W_NS}\"><w:body>",
      )
      tags = xml.scan(/<w:(?:ins|del) [^>]*>/)
      expect(tags).to all(include(%(w:author="A. Reviewer")))
      expect(tags).to all(include(%(w:date="2027-01-15T00:00:00Z")))
      expect(xml.scan(/w:id="(\d+)"/).flatten)
        .to eq(%w[1 2 3 4 5 6 7])
      expect(xml).to end_with("</w:body></w:document>\n")
    end

    it "summarizes the tracked revisions" do
      expect(tracked.summary).to eq(
        paragraphs_before: 6,
        paragraphs_after: 6,
        inserted_paragraphs: 1,
        deleted_paragraphs: 1,
        changed_paragraphs: 2,
        insertions: 4,
        deletions: 3,
      )
      expect(tracked.to_h).to include(
        author: author, date: date, summary: tracked.summary,
      )
    end

    it "is deterministic across repeated renders" do
      first = tracked
      second = docx.tracked_changes(
        DocxFixtures.before_docx, DocxFixtures.after_docx,
        author: author, date: date
      )
      expect(first.document_xml).to eq(second.document_xml)
      expect(first.to_docx).to eq(second.to_docx)
      expect(first.accept).to eq(second.accept)
      expect(first.reject).to eq(second.reject)
      expect(first).to eq(second)
      expect(first.hash).to eq(second.hash)
      expect(tracked.document_xml).to include(
        %(w:ins w:id="1" w:author="A. Reviewer" ),
      )
      expect(docx.tracked_changes(
        DocxFixtures.before_docx, DocxFixtures.after_docx
      ).document_xml).to include(
        %(w:ins w:id="1" w:author="Canon" ) +
        %(w:date="2000-01-01T00:00:00Z"),
      )
    end

    it "pins the tracked paragraph XML shape" do
      xml = tracked.document_xml
      expect(xml).to include(
        "<w:p><w:r><w:t xml:space=\"preserve\">The Services shall be performed with reasonable skill and care</w:t></w:r><w:ins w:id=\"1\" w:author=\"A. Reviewer\" w:date=\"2027-01-15T00:00:00Z\"><w:r><w:t xml:space=\"preserve\"> and in accordance with the agreed schedule</w:t></w:r></w:ins><w:r><w:t xml:space=\"preserve\">.</w:t></w:r></w:p>",
      )
      expect(xml).to include(
        "<w:p><w:r><w:t xml:space=\"preserve\">The fee is payable within </w:t></w:r><w:del w:id=\"2\" w:author=\"A. Reviewer\" w:date=\"2027-01-15T00:00:00Z\"><w:r><w:delText xml:space=\"preserve\">30</w:delText></w:r></w:del><w:ins w:id=\"3\" w:author=\"A. Reviewer\" w:date=\"2027-01-15T00:00:00Z\"><w:r><w:t xml:space=\"preserve\">45</w:t></w:r></w:ins><w:r><w:t xml:space=\"preserve\"> days of invoice.</w:t></w:r></w:p>",
      )
      expect(xml).to include(
        "<w:p><w:pPr><w:rPr><w:del w:id=\"4\" w:author=\"A. Reviewer\" w:date=\"2027-01-15T00:00:00Z\"/></w:rPr></w:pPr><w:del w:id=\"5\" w:author=\"A. Reviewer\" w:date=\"2027-01-15T00:00:00Z\"><w:r><w:delText xml:space=\"preserve\">Schedule A is attached.</w:delText></w:r></w:del></w:p>",
      )
      expect(xml).to include(
        "<w:p><w:pPr><w:rPr><w:ins w:id=\"6\" w:author=\"A. Reviewer\" w:date=\"2027-01-15T00:00:00Z\"/></w:rPr></w:pPr><w:ins w:id=\"7\" w:author=\"A. Reviewer\" w:date=\"2027-01-15T00:00:00Z\"><w:r><w:t xml:space=\"preserve\">Governing law: England and Wales.</w:t></w:r></w:ins></w:p>",
      )
      expect(xml).to include(
        %(<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r>) +
        %(<w:t xml:space="preserve">Master Services Agreement</w:t></w:r></w:p>),
      )
    end
  end

  describe "DOCX package output" do
    it "writes a valid DOCX package that Canon::Package opens" do
      bytes = tracked.to_docx
      archive = Canon::Package.open(bytes)
      expect(archive.format).to eq(:ooxml)
      expect(archive.subtype).to eq(:docx)
      expect(archive.include?("word/document.xml")).to be(true)
      expect(archive.include?("word/styles.xml")).to be(true)
      expect(docx.document_xml(bytes)).to eq(tracked.document_xml)
      expect(bytes).to eq(tracked.to_docx)
      expect(Canon::Package.digest(bytes))
        .to eq(Canon::Package.digest(tracked.to_docx))
    end

    it "keeps the after package's non-document parts" do
      tracked_xml = docx.document_xml(tracked.to_docx)
      after_xml = docx.document_xml(DocxFixtures.after_docx)
      expect(tracked_xml).not_to eq(after_xml)
      archive = Canon::Package.open(tracked.to_docx)
      after = Canon::Package.open(DocxFixtures.after_docx)
      expect(archive.content("word/styles.xml"))
        .to eq(after.content("word/styles.xml"))
      expect(archive.content("[Content_Types].xml"))
        .to eq(after.content("[Content_Types].xml"))
      expect(archive.content("_rels/.rels"))
        .to eq(after.content("_rels/.rels"))
    end
  end

  describe "accept and reject semantics" do
    it "accepts revisions to the after document" do
      accepted = tracked.accept
      expect(paragraph_hashes(docx.paragraphs(accepted)))
        .to eq(DocxFixtures::AFTER_PARAGRAPHS.map do |paragraph|
          { text: paragraph[:text], style: paragraph[:style] }
        end)
      xml = docx.document_xml(accepted)
      expect(xml).not_to include("<w:ins", "<w:del", "w:delText")
      expect(xml).to include(%(<w:pStyle w:val="Heading1"/>))
      expect(docx.accept(tracked.to_docx)).to eq(accepted)
      expect(docx.accept(accepted)).to eq(accepted)
    end

    it "rejects revisions to the before document" do
      rejected = tracked.reject
      expect(paragraph_hashes(docx.paragraphs(rejected)))
        .to eq(DocxFixtures::BEFORE_PARAGRAPHS.map do |paragraph|
          { text: paragraph[:text], style: paragraph[:style] }
        end)
      xml = docx.document_xml(rejected)
      expect(xml).not_to include("<w:ins", "<w:del", "w:delText")
      expect(xml).to include(%(<w:pStyle w:val="Heading1"/>))
      expect(docx.reject(tracked.to_docx)).to eq(rejected)
      expect(docx.reject(rejected)).to eq(rejected)
    end

    it "resolves tracked XML directly and validates the mode" do
      expect(docx.resolve_tracked_xml(tracked.document_xml, mode: :accept))
        .to eq(tracked.accepted_document_xml)
      expect(docx.resolve_tracked_xml(tracked.document_xml, mode: :reject))
        .to eq(tracked.rejected_document_xml)
      expect { docx.resolve_tracked_xml(tracked.document_xml, mode: :bogus) }
        .to raise_error(ArgumentError, /mode must be/)
    end
  end

  describe "edge cases" do
    it "handles insertion-only and deletion-only paragraphs" do
      before = DocxFixtures.docx_from_xml(
        DocxFixtures.document_xml([{ text: "First paragraph." }]),
      )
      after = DocxFixtures.docx_from_xml(
        DocxFixtures.document_xml(
          [{ text: "First paragraph." },
           { style: "Heading1", text: "Inserted paragraph." }],
        ),
      )
      insert = docx.tracked_changes(before, after)
      expect(insert.summary).to include(
        inserted_paragraphs: 1, deleted_paragraphs: 0,
        insertions: 2, deletions: 0
      )
      expect(insert.document_xml).to include(
        "<w:p><w:pPr><w:pStyle w:val=\"Heading1\"/><w:rPr><w:ins w:id=\"1\" w:author=\"Canon\" w:date=\"2000-01-01T00:00:00Z\"/></w:rPr></w:pPr><w:ins w:id=\"2\" ",
      )
      expect(paragraph_hashes(docx.paragraphs(insert.accept)))
        .to eq([{ text: "First paragraph.", style: nil },
                { text: "Inserted paragraph.", style: "Heading1" }])
      expect(paragraph_hashes(docx.paragraphs(insert.reject)))
        .to eq([{ text: "First paragraph.", style: nil }])

      remove = docx.tracked_changes(after, before)
      expect(remove.summary).to include(
        inserted_paragraphs: 0, deleted_paragraphs: 1,
        insertions: 0, deletions: 2
      )
      expect(paragraph_hashes(docx.paragraphs(remove.reject)))
        .to eq([{ text: "First paragraph.", style: nil },
                { text: "Inserted paragraph.", style: "Heading1" }])
      expect(paragraph_hashes(docx.paragraphs(remove.accept)))
        .to eq([{ text: "First paragraph.", style: nil }])
    end

    it "escapes XML in revision attributes and document text" do
      author = %(A & "B" <C>)
      date = "2027-01-15T00:00:00Z"
      before = DocxFixtures.docx_from_xml(
        DocxFixtures.document_xml([{ text: "Payment <30> & late." }]),
      )
      after = DocxFixtures.docx_from_xml(
        DocxFixtures.document_xml([{ text: "Payment <45> & late." }]),
      )
      tracked = docx.tracked_changes(before, after, author: author, date: date)
      xml = tracked.document_xml
      expect(xml).to include(
        %(w:author="A &amp; &quot;B&quot; &lt;C&gt;"),
      )
      expect(xml).to include(
        %(<w:delText xml:space="preserve">30</w:delText>),
      )
      expect(docx.paragraphs(xml).first.text).to eq("Payment <45> & late.")
      expect(docx.paragraphs(tracked.accepted_document_xml).first.text)
        .to eq("Payment <45> & late.")
      expect(docx.paragraphs(tracked.rejected_document_xml).first.text)
        .to eq("Payment <30> & late.")
      expect { Canon::XmlParsing.parse(xml) }.not_to raise_error
    end

    it "produces no revision markup for identical documents" do
      before = DocxFixtures.before_docx
      tracked = docx.tracked_changes(before, before)
      expect(tracked.summary).to include(
        insertions: 0, deletions: 0, changed_paragraphs: 0,
        inserted_paragraphs: 0, deleted_paragraphs: 0
      )
      expect(tracked.document_xml).not_to include("<w:ins", "<w:del")
      expect(paragraph_hashes(docx.paragraphs(tracked.accept)))
        .to eq(DocxFixtures::BEFORE_PARAGRAPHS.map do |paragraph|
          { text: paragraph[:text], style: paragraph[:style] }
        end)
    end
  end

  describe "external DOCX compatibility" do
    it "opens tracked, accepted and rejected packages in python-docx" do
      python = python_docx_interpreter
      skip "python-docx is not installed" unless python

      Dir.mktmpdir do |dir|
        paths = {
          tracked: File.join(dir, "tracked.docx"),
          accepted: File.join(dir, "accepted.docx"),
          rejected: File.join(dir, "rejected.docx"),
        }
        File.binwrite(paths[:tracked], tracked.to_docx)
        File.binwrite(paths[:accepted], tracked.accept)
        File.binwrite(paths[:rejected], tracked.reject)
        script = <<~PY
          import sys, docx
          for path in sys.argv[1:]:
              document = docx.Document(path)
              print("|".join(p.text for p in document.paragraphs))
        PY
        out, err, status = Open3.capture3(
          python, "-c", script, *paths.values
        )
        expect(status.success?).to be(true), err
        lines = out.lines.map(&:chomp)
        expect(lines[0]).to include("Master Services Agreement")
        expect(lines[1]).to eq(
          DocxFixtures::AFTER_PARAGRAPHS.map { |p| p[:text] }.join("|"),
        )
        expect(lines[2]).to eq(
          DocxFixtures::BEFORE_PARAGRAPHS.map { |p| p[:text] }.join("|"),
        )
      end
    end
  end

  describe "refusals" do
    it "refuses non-DOCX packages and malformed document parts" do
      odf = PackageFixtures.odf
      expect { docx.tracked_changes(odf, DocxFixtures.after_docx) }
        .to raise_error(Canon::Package::InvalidDocxError, /Expected a DOCX package/)
      expect { docx.document_xml(odf) }
        .to raise_error(Canon::Package::InvalidDocxError)
      missing = ZipBuilder.build([
                                   { name: "[Content_Types].xml", data: DocxFixtures::CONTENT_TYPES,
                                     compress: true },
                                   { name: "_rels/.rels", data: DocxFixtures::ROOT_RELS,
                                     compress: true },
                                   { name: "word/styles.xml", data: DocxFixtures::STYLES,
                                     compress: true },
                                 ])
      expect { docx.document_xml(missing) }
        .to raise_error(Canon::Package::InvalidDocxError)
      malformed = DocxFixtures.docx_from_xml("<w:document><<<")
      expect { docx.paragraphs(malformed) }
        .to raise_error(Canon::Package::PartParseError)
      wrong_root = DocxFixtures.docx_from_xml(
        "<?xml version=\"1.0\"?><w:notdocument xmlns:w=\"#{docx::W_NS}\"><w:body/></w:notdocument>",
      )
      expect { docx.paragraphs(wrong_root) }
        .to raise_error(Canon::Package::InvalidDocxError, /Not a WordprocessingML/)
    end

    it "requires base package parts to write a DOCX" do
      standalone = docx::TrackedChanges.new(
        before_document_xml: DocxFixtures.before_document_xml,
        after_document_xml: DocxFixtures.after_document_xml,
      )
      expect(standalone.document_xml).to include("<w:ins")
      expect { standalone.to_docx }
        .to raise_error(Canon::Package::InvalidDocxError, /no base package parts/)
      expect { standalone.accept }
        .to raise_error(Canon::Package::InvalidDocxError)
    end
  end
end
