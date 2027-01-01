# frozen_string_literal: true

require "spec_helper"
require "openssl"
require "support/zip_builder"
require "support/package_fixtures"
require "support/docx_fixtures"
require "support/xlsx_fixtures"

# W6.3 review gate for docs/_references/package-formats.adoc: the law
# tokens asserted here read the implementation's own constants and
# methods, so a package-lane change without a doc update fails.
RSpec.describe "package-formats document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/package-formats.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists and cites the issue and format anchors" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("moxml/canon#457")
    expect(doc).to include("RFC 8785")
    expect(doc).to include("Canonical XML 1.1")
    expect(doc).to include("OOXML")
    expect(doc).to include("ODF")
    expect(doc).to include("EPUB")
    expect(doc).to include("ZIP64")
    expect(doc).to include("CP437")
  end

  it "cites the module entry points and the top-level wrappers" do
    %w[
      Canon::Package.digest Canon::Package.open Canon::Package.parts
      Canon::Package.detect Canon::Package.equivalent? Canon::Package.diff
      Canon.package_digest Canon.package_equivalent? Canon.package_diff
      Canon::Package::Archive Canon::Package::Part
      Canon::Package::DiffResult Canon::Package::PartDiff
      Canon::Package::Zip Canon::Package::Manifest Canon::Package::Parts
    ].each do |token|
      expect(doc).to include(token), "entry point #{token} not documented"
    end
  end

  it "cites the default algorithm and hazard limits from the implementation" do
    expect(doc).to include(Canon::Package::DEFAULT_ALGORITHM)
    expect(Canon::Package::DEFAULT_ALGORITHM).to eq("sha256")
    expect(doc).to include("Canon::Package::MAX_PART_COUNT")
    expect(Canon::Package::MAX_PART_COUNT).to eq(10_000)
    expect(doc).to include("10,000")
    expect(doc).to include("Canon::Package::MAX_UNCOMPRESSED_SIZE")
    expect(Canon::Package::MAX_UNCOMPRESSED_SIZE).to eq(64 * 1024 * 1024)
    expect(doc).to include("67,108,864")
    expect(doc).to include("64 MiB")
    expect(doc).to include("Canon::Package::MAX_COMPRESSION_RATIO")
    expect(Canon::Package::MAX_COMPRESSION_RATIO).to eq(200)
    expect(doc).to include("Canon::Package::MIN_RATIO_CHECK_SIZE")
    expect(Canon::Package::MIN_RATIO_CHECK_SIZE).to eq(4096)
    expect(doc).to include("4,096")
    %w[
      :package_part_count :package_uncompressed_size
      :package_compression_ratio
    ].each do |token|
      expect(doc).to include(token), "limit kind #{token} not documented"
    end
  end

  it "cites the error surface" do
    %w[
      Canon::PackageError Canon::Package::UnsupportedPackageError
      Canon::Package::MalformedPackageError
      Canon::Package::UnsupportedZipFeatureError
      Canon::Package::UnsafeEntryError Canon::Package::PartParseError
      Canon::Package::InvalidDocxError
      Canon::Package::InvalidWorkbookError
      Canon::SizeLimitExceededError Canon::CompareFormatMismatchError
    ].each do |token|
      expect(doc).to include(token), "error token #{token} not documented"
    end
  end

  it "cites the manifest, diff surface and field names" do
    %w[
      path format content_type size compressed_size digest algorithm
      subtype ignore manifest kind digest_a digest_b size_a size_b
      semantic differences added_parts removed_parts changed_parts
      parts_added parts_removed parts_changed changes details
      equivalent? :added :removed :changed :xml :html :raw
      :docx :xlsx :pptx :odt :ods :odp :epub :ooxml :odf
    ].each do |token|
      expect(doc).to include(token), "model token #{token} not documented"
    end
  end

  it "pins the reference digests the doc states" do
    ooxml = PackageFixtures.ooxml
    manifest = Canon::Package.digest(ooxml, manifest: true)
    expect(manifest[:digest]).to eq(
      "367f82ffa3660fe7dc253444ed50431192dbb57fbd6b38f82fdd6a99d22b88cb",
    )
    expect(doc).to include(manifest[:digest])
    triples = manifest[:parts].map do |part|
      [part[:path], part[:format].to_s, part[:digest]]
    end
    expect(manifest[:digest]).to eq(
      OpenSSL::Digest::SHA256.hexdigest(
        Canon::Json::JCS.serialize(triples),
      ),
    )
    odf = Canon::Package.digest(PackageFixtures.odf)
    expect(odf).to eq(
      "08519024035ec89390ee462ed9832ffa20f191c923b0677f647fe6db94144fd3",
    )
    expect(doc).to include(odf)
    epub = Canon::Package.digest(PackageFixtures.epub)
    expect(epub).to eq(
      "7f3afa92d416eac353497293ad153ee9019702f34ab338d4fbcce5c69268146a",
    )
    expect(doc).to include(epub)
  end

  it "exercises the determinism and diff laws the doc states" do
    reference = PackageFixtures.ooxml
    stored = ZipBuilder.build(
      PackageFixtures.ooxml_entries.map { |e| e.merge(compress: false) },
      dos_time: 0x4321, dos_date: 0x2B5A, comment: "comment",
    )
    reordered = ZipBuilder.build(PackageFixtures.ooxml_entries.reverse)
    expect(Canon::Package.digest(stored)).to eq(Canon::Package.digest(reference))
    expect(Canon::Package.digest(reordered))
      .to eq(Canon::Package.digest(reference))
    expect(Canon::Package.digest(PackageFixtures.ooxml(zip64: true)))
      .to eq(Canon::Package.digest(reference))

    changed = PackageFixtures.ooxml(
      overrides: {
        "word/document.xml" => PackageFixtures::OOXML_DOCUMENT
          .sub("Hello world", "Hello there"),
      },
    )
    result = Canon::Package.diff(reference, changed)
    expect(result.equivalent?).to be(false)
    expect(result.parts_changed).to eq(1)
    change = result.changed_parts.first
    expect(change.kind).to eq(:changed)
    expect(change.format).to eq(:xml)
    expect(change.semantic).to be_a(Canon::Comparison::ComparisonResult)
    expect(change.differences).not_to be_empty

    formatted = PackageFixtures.ooxml(
      overrides: {
        "word/document.xml" =>
          Canon.format_xml(PackageFixtures::OOXML_DOCUMENT),
      },
    )
    expect(Canon::Package.diff(reference, formatted)).to be_equivalent
  end

  it "cites DOCX tracked-changes tokens" do
    %w[
      moxml/canon#533 Canon::Package::Docx Canon::Package::ZipWriter
      Canon::Package.docx_tracked_changes Docx.tracked_changes
      Docx.accept Docx.reject Docx.resolve_tracked_xml
      Docx.document_xml Docx.paragraphs TrackedChanges
      w:ins w:del w:delText w:author w:date w:id w:p w:r w:t
      w:pPr w:pStyle w:rPr DEFAULT_AUTHOR DEFAULT_DATE
      paragraphs_before paragraphs_after inserted_paragraphs
      deleted_paragraphs changed_paragraphs insertions deletions
      document_xml accepted_document_xml rejected_document_xml
      to_docx summary python-docx docx_fixtures.rb
      docx_spec.rb zip_writer_spec.rb
    ].each do |token|
      expect(doc).to include(token), "DOCX token #{token} not documented"
    end
    expect(doc).to include("2000-01-01T00:00:00Z")
  end

  it "exercises the DOCX tracked-changes laws the doc states" do
    before = DocxFixtures.before_docx
    after = DocxFixtures.after_docx
    tracked = Canon::Package.docx_tracked_changes(
      before, after, author: "A. Reviewer",
                     date: "2027-01-15T00:00:00Z"
    )
    expect(tracked.document_xml).to include(
      "<w:ins", "<w:del", "w:delText", 'w:author="A. Reviewer"'
    )
    expect(tracked.summary).to include(
      inserted_paragraphs: 1, deleted_paragraphs: 1,
      changed_paragraphs: 2
    )
    expect(tracked.accepted_document_xml).not_to include("<w:ins", "<w:del")
    docx = Canon::Package::Docx
    expect(docx.paragraphs(tracked.accept).map(&:text)).to eq(
      DocxFixtures::AFTER_PARAGRAPHS.map { |p| p[:text] },
    )
    expect(docx.paragraphs(tracked.reject).map(&:text)).to eq(
      DocxFixtures::BEFORE_PARAGRAPHS.map { |p| p[:text] },
    )
    expect(Canon::Package.open(tracked.to_docx).subtype).to eq(:docx)
    expect(docx.accept(tracked.to_docx)).to eq(tracked.accept)
  end

  it "cites DOCX tracked-change input tokens" do
    %w[
      moxml/canon#534 Canon::Package::Docx.tracked_entries
      Canon::Package.docx_tracked_entries
      Canon::Package::Docx.tracked_change_summary
      Canon::Package::Docx::TrackedChange
      TrackedChange revision_id paragraph_index paragraph_mark
      moves_from moves_to paragraph_marks w:moveFrom w:moveTo
      :insert :delete :move_from :move_to :run :paragraph_mark
      insert? delete? move_from? move_to? moved?
      Canon::Commands::TrackedCommand canon\ tracked
      docx_tracked_input_spec.rb tracked_command_spec.rb
    ].each do |token|
      expect(doc).to include(token), "tracked token #{token} not documented"
    end
  end

  it "exercises the DOCX tracked-change input laws the doc states" do
    tracked = Canon::Package::Docx.tracked_changes(
      DocxFixtures.before_docx, DocxFixtures.after_docx,
      author: "A. Reviewer", date: "2027-01-15T00:00:00Z"
    )
    entries = Canon::Package.docx_tracked_entries(tracked.to_docx)
    expect(entries.length).to eq(7)
    expect(entries.first.path)
      .to eq("/w:document/w:body/w:p[3]/w:ins[1]")
    expect(entries.first).to be_insert
    expect(entries.first.text)
      .to eq(" and in accordance with the agreed schedule")
    expect(entries.map(&:kind)).to include(:insert, :delete)
    expect(entries.select(&:paragraph_mark?).length).to eq(2)
    expect(Canon::Package::Docx.tracked_change_summary(entries)).to eq(
      total: 7,
      insertions: 4,
      deletions: 3,
      moves_from: 0,
      moves_to: 0,
      paragraph_marks: 2,
    )

  end

  it "cites XLSX workbook model and cell-diff tokens" do
    %w[
      moxml/canon#535 Canon::Package::Xlsx
      Canon::Package.xlsx_workbook Canon::Package.xlsx_diff
      Canon::Package::Xlsx::Workbook Canon::Package::Xlsx::Sheet
      Canon::Package::Xlsx::Cell Canon::Package::Xlsx::Style
      Canon::Package::Xlsx::Difference Canon::Package::Xlsx::DiffResult
      cellXfs shared_strings xlsx_fixtures.rb xlsx_spec.rb
    ].each do |token|
      expect(doc).to include(token), "XLSX token #{token} not documented"
    end
  end

  it "cites XLSX cell types, fields and diff paths" do
    %w[
      :number :shared_string :inline_string :string :boolean :error :date
      :sheet :cell :value :formula :style :type :state
      :added :removed :changed Sheet!A1 Sheet!A1/value Sheet!A1/formula
      Sheet!A1/style Sheet!A1/type summary by_sheet sheet_differences
      cell_differences sheets_added sheets_removed sheets_changed
      cells_added cells_removed cells_changed equivalent?
      num_fmt_id font_id fill_id border_id horizontal vertical wrap_text
    ].each do |token|
      expect(doc).to include(token), "XLSX token #{token} not documented"
    end
  end

  it "exercises the XLSX cell-diff laws the doc states" do
    workbook = Canon::Package.xlsx_workbook(XlsxFixtures.base)
    expect(workbook.sheet_names).to eq(["Summary", "Notes"])
    expect(workbook.sheet("Summary").cell("C2").value).to eq("Hours worked")
    result = Canon::Package.xlsx_diff(XlsxFixtures.base, XlsxFixtures.changed)
    expect(result.equivalent?).to be(false)
    expect(result.cells_changed)
      .to eq(["Summary!A1", "Summary!B2", "Summary!B3", "Summary!C3"])
    expect(result.cells_added).to eq(["Summary!E3"])
    expect(result.cells_removed).to eq(["Summary!D3"])
    expect(result.summary).to include(cells_changed: 4, differences: 7)
    added = Canon::Package.xlsx_diff(XlsxFixtures.base,
                                     XlsxFixtures.sheet_added)
    expect(added.sheets_added).to eq(["Appendix"])
    expect(added.by_sheet.keys).to eq(["Appendix"])
    same = Canon::Package.xlsx_diff(XlsxFixtures.base, XlsxFixtures.base)
    expect(same.equivalent?).to be(true)
  end

  it "cites package part-diff depth tokens" do
    %w[
      moxml/canon#536 Canon::Package::PartFamilies
      Canon::Package::PartDetail Canon::Package::PartDetails
      PartFamilies.family_for PartFamilies::FAMILIES family_counts
      by_family target_mode part_name Canon::Json::JCS
      part_diff_depth_spec.rb
    ].each do |token|
      expect(doc).to include(token), "part-diff token #{token} not documented"
    end
  end

  it "cites package part-diff families and detail paths" do
    %w[
      :content_types :relationships :media :font :embedded :document
      :styles :metadata :other #/Relationship[@Id='<id>']
      #/Default[@Extension='<extension>']
      #/Override[@PartName='<part-name>'] /target_mode /content_type
    ].each do |token|
      expect(doc).to include(token), "part-diff token #{token} not documented"
    end
  end

  it "exercises the package part-diff depth laws the doc states" do
    reference = PackageFixtures.ooxml
    changed_rels = PackageFixtures::OOXML_DOCUMENT_RELS
      .sub('Target="styles.xml"', 'Target="styles-v2.xml"')
    changed = PackageFixtures.ooxml(
      overrides: {
        "word/_rels/document.xml.rels" => changed_rels,
        "word/media/image1.png" => "\x89PNG\r\n\x1A\nchanged".b,
      },
    )
    result = Canon::Package.diff(reference, changed)
    rel = result.changed_parts.find do |part|
      part.path == "word/_rels/document.xml.rels"
    end
    expect(rel.family).to eq(:relationships)
    expect(rel.details.map(&:path)).to eq(
      ["word/_rels/document.xml.rels#/Relationship[@Id='rId1']/target"],
    )
    media = result.changed_parts.find { |part| part.family == :media }
    expect(media.details.first.to_h).to include(
      path: "word/media/image1.png", kind: :changed,
      before: { size: media.size_a, digest: media.digest_a },
      after: { size: media.size_b, digest: media.digest_b }
    )
    expect(result.by_family[:relationships]).to eq([rel])
    expect(result.family_counts).to eq(
      content_types: { added: 0, removed: 0, changed: 0, total: 0 },
      relationships: { added: 0, removed: 0, changed: 1, total: 1 },
      media: { added: 0, removed: 0, changed: 1, total: 1 },
      font: { added: 0, removed: 0, changed: 0, total: 0 },
      embedded: { added: 0, removed: 0, changed: 0, total: 0 },
      document: { added: 0, removed: 0, changed: 0, total: 0 },
      styles: { added: 0, removed: 0, changed: 0, total: 0 },
      metadata: { added: 0, removed: 0, changed: 0, total: 0 },
      other: { added: 0, removed: 0, changed: 0, total: 0 },
    )
  end

  it "exercises the error and limit laws the doc states" do
    unsafe = ZipBuilder.build(
      PackageFixtures.ooxml_entries + [{ name: "../evil.xml", data: "<x/>" }],
    )
    expect { Canon::Package.open(unsafe) }
      .to raise_error(Canon::Package::UnsafeEntryError)
    expect { Canon::Package.open("not a zip") }
      .to raise_error(Canon::Package::MalformedPackageError)
    expect { Canon::Package.open(ZipBuilder.build([])) }
      .to raise_error(Canon::Package::UnsupportedPackageError)
    expect { Canon::Package.open(PackageFixtures.ooxml, max_part_count: 1) }
      .to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:package_part_count)
      }
    expect do
      Canon::Package.diff(PackageFixtures.ooxml, PackageFixtures.odf)
    end.to raise_error(Canon::CompareFormatMismatchError)
  end
end
