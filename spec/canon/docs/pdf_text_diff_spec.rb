# frozen_string_literal: true

require "spec_helper"
require "support/pdf_fixtures"

RSpec.describe "PDF text extraction document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/pdf-text-diff.adoc")
  end
  let(:doc) { File.read(doc_path) }

  it "exists and cites the PDF entry points and limits" do
    expect(File.exist?(doc_path)).to be(true)
    %w[
      moxml/canon#537 Canon::Pdf.extract Canon::Pdf.parse
      Canon::Pdf.document Canon::Pdf.diff Canon::Pdf::Document
      Canon::Pdf::Page Canon::Pdf::DiffResult
      DEFAULT_MAX_PDF_BYTES DEFAULT_MAX_STREAM_BYTES
      DEFAULT_MAX_TEXT_BYTES DEFAULT_MAX_PAGES TJ_SPACE_THRESHOLD
    ].each do |token|
      expect(doc).to include(token), "PDF token #{token} not documented"
    end
    expect(Canon::Pdf::DEFAULT_MAX_PDF_BYTES).to eq(50 * 1024 * 1024)
    expect(Canon::Pdf::DEFAULT_MAX_STREAM_BYTES).to eq(10 * 1024 * 1024)
    expect(Canon::Pdf::DEFAULT_MAX_TEXT_BYTES).to eq(10 * 1024 * 1024)
    expect(Canon::Pdf::DEFAULT_MAX_PAGES).to eq(10_000)
    expect(Canon::Pdf::ContentExtractor::TJ_SPACE_THRESHOLD).to eq(-200)
    expect(doc).to include("-200")
  end

  it "cites the PDF error hierarchy" do
    %w[
      Canon::PdfError Canon::MalformedPdfError Canon::EncryptedPdfError
      Canon::UnsupportedPdfError Canon::PdfSizeLimitError
    ].each do |token|
      expect(doc).to include(token), "PDF error #{token} not documented"
    end
    %i[PdfError MalformedPdfError EncryptedPdfError UnsupportedPdfError
       PdfSizeLimitError].each do |name|
      expect(Canon.const_defined?(name)).to be(true)
    end
  end

  it "cites the extraction scope, operators and font features" do
    %w[
      FlateDecode ObjStm Pages Contents Resources WinAnsiEncoding
      MacRomanEncoding StandardEncoding PDFDocEncoding Differences
      Type0 ToUnicode beginbfchar endbfchar beginbfrange endbfrange
      TJ
    ].each do |token|
      expect(doc).to include(token), "PDF token #{token} not documented"
    end
    %w[BT ET Tf Td TD Tm T* TL Tc Tw Tz Ts Tj].each do |operator|
      expect(doc).to include(operator), "PDF operator #{operator} missing"
    end
  end

  it "cites the word-level diff and fixture surface" do
    %w[
      Canon::Redline.word_diff Canon::Redline::Segment
      Canon::Redline::MarkSet word_diff mark_set redline_html
      equivalent? changed? insertions deletions html
      pdf_fixtures.rb pdf_spec.rb pdf_text_diff_spec.rb
    ].each do |token|
      expect(doc).to include(token), "PDF token #{token} not documented"
    end
  end

  it "exercises the PDF extraction laws the doc states" do
    pdf = PdfFixtures.simple_pdf(["Hello world", "Second line"])
    document = Canon::Pdf.extract(pdf)
    expect(document.page_count).to eq(1)
    expect(document.page(1).lines).to eq(["Hello world", "Second line"])
    expect(document.text).to eq("Hello world\nSecond line")
    compressed = PdfFixtures.simple_pdf(["Compressed line"], compress: true)
    expect(Canon::Pdf.extract(compressed).text).to eq("Compressed line")
    multi = PdfFixtures.build(pages: [
                                PdfFixtures.text_content(["Page one"]),
                                PdfFixtures.text_content(["Page two"]),
                              ])
    expect(Canon::Pdf.extract(multi).text).to eq("Page one\nPage two")
  end

  it "exercises the PDF word-diff and refusal laws the doc states" do
    before = PdfFixtures.simple_pdf(
      ["The quick brown fox jumps over the lazy dog."],
    )
    after = PdfFixtures.simple_pdf(
      ["The quick brown fox leaps over the lazy dog."],
    )
    result = Canon::Pdf.diff(before, after)
    expect(result.equivalent?).to be(false)
    expect(result.deletions).to eq(["jumps"])
    expect(result.insertions).to eq(["leaps"])
    expect(result.mark_set).to be_a(Canon::Redline::MarkSet)
    expect(result.html).to include("<del>jumps</del>", "<ins>leaps</ins>")
    expect(Canon::Pdf.diff(before, before).equivalent?).to be(true)
    encrypted = PdfFixtures.simple_pdf(
      ["Secret"], trailer_extra: " /Encrypt << /Filter /Standard >>"
    )
    expect { Canon::Pdf.extract(encrypted) }
      .to raise_error(Canon::EncryptedPdfError)
    expect { Canon::Pdf.extract("not a pdf") }
      .to raise_error(Canon::MalformedPdfError)
  end
end
