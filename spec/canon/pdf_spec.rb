# frozen_string_literal: true

require "spec_helper"
require "pathname"
require "stringio"
require "tempfile"
require "support/pdf_fixtures"

RSpec.describe Canon::Pdf do
  def simple(lines, **options)
    PdfFixtures.simple_pdf(lines, **options)
  end

  def extract(input, **options)
    described_class.extract(input, **options)
  end

  def objstm_pdf(content)
    bodies = {
      10 => "<< /Type /Catalog /Pages 11 0 R >>",
      11 => "<< /Type /Pages /Kids [12 0 R] /Count 1 " \
            "/Resources << /Font << /F1 13 0 R >> >> >>",
      12 => "<< /Type /Page /Parent 11 0 R /Contents 14 0 R >>",
      13 => "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica " \
            "/Encoding /WinAnsiEncoding >>",
    }
    header = +""
    data = +"".b
    bodies.each do |num, body|
      header << "#{num} #{data.bytesize} "
      data << body.b << "\n"
    end
    header << "\n"
    raw = header.b + data
    stream = "<< /Type /ObjStm /N #{bodies.length} /First #{header.bytesize} " \
             "/Length #{raw.bytesize} >>\nstream\n".b +
      raw + "\nendstream".b
    PdfFixtures.serialize(
      objects: { 1 => stream, 14 => PdfFixtures.stream_object(content) },
      root: 10,
    )
  end

  def raw_stream_pdf(content, filter: nil, params: nil)
    data = content.to_s.b
    filter_attr = filter ? " /Filter /#{filter}" : ""
    params_attr = params ? " /DecodeParms #{params}" : ""
    stream = "<< /Length #{data.bytesize}#{filter_attr}#{params_attr} >>" \
             "\nstream\n".b + data + "\nendstream".b
    objects = {
      1 => "<< /Type /Catalog /Pages 2 0 R >>",
      2 => "<< /Type /Pages /Kids [3 0 R] /Count 1 " \
           "/Resources << /Font << /F1 5 0 R >> >> >>",
      3 => "<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>",
      4 => stream,
      5 => "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica " \
           "/Encoding /WinAnsiEncoding >>",
    }
    yield objects if block_given?
    PdfFixtures.serialize(objects: objects)
  end

  describe "document extraction" do
    it "extracts page lines and exposes the document model" do
      doc = extract(simple(["Hello world", "Second line"]))
      expect(doc.page_count).to eq(1)
      expect(doc.pages.length).to eq(1)
      expect(doc.page(1).number).to eq(1)
      expect(doc.page(1).lines).to eq(["Hello world", "Second line"])
      expect(doc.page(1).line_count).to eq(2)
      expect(doc.page(1).text).to eq("Hello world\nSecond line")
      expect(doc.page(1).empty?).to be(false)
      expect(doc.page(2)).to be_nil
      expect(doc.text).to eq("Hello world\nSecond line")
      expect(doc.empty?).to be(false)
    end

    it "extracts multiple pages and multiple content streams per page" do
      pages = [
        { contents: [
          "BT /F1 12 Tf 72 720 Td (First part) Tj ET",
          "BT /F1 12 Tf 72 700 Td (Second part) Tj ET",
        ] },
        PdfFixtures.text_content(["Page two"]),
      ]
      doc = extract(PdfFixtures.build(pages: pages))
      expect(doc.page_count).to eq(2)
      expect(doc.page(1).lines).to eq(["First part", "Second part"])
      expect(doc.page(2).lines).to eq(["Page two"])
      expect(doc.text).to eq("First part\nSecond part\nPage two")
      expect(doc.to_h[:page_count]).to eq(2)
      expect(doc.to_h[:pages].length).to eq(2)
    end

    it "is value-equal across repeated extracts and handles empty pages" do
      bytes = simple(["Stable text"])
      expect(extract(bytes)).to eq(described_class.parse(bytes))
      expect(extract(bytes).hash).to eq(described_class.parse(bytes).hash)
      empty = extract(PdfFixtures.build(pages: [""]))
      expect(empty.page_count).to eq(1)
      expect(empty.pages.first.lines).to eq([])
      expect(empty.text).to eq("")
      expect(empty.empty?).to be(true)
      expect(empty.page(0)).to be_nil
    end

    it "reads from strings, paths, Pathname and IO" do
      bytes = simple(["Input forms"])
      Tempfile.create(["pdf-fixture", ".pdf"]) do |file|
        file.binmode
        file.write(bytes)
        file.flush
        expect(extract(file.path).text).to eq("Input forms")
        expect(extract(Pathname.new(file.path)).text).to eq("Input forms")
      end
      expect(extract(StringIO.new(bytes)).text).to eq("Input forms")
      expect(described_class.parse(bytes).text).to eq("Input forms")
      expect(described_class.document(bytes).text).to eq("Input forms")
    end

    it "decodes page tree objects stored in an object stream" do
      content = "BT /F1 12 Tf 72 720 Td (From object stream) Tj ET"
      doc = extract(objstm_pdf(content))
      expect(doc.page_count).to eq(1)
      expect(doc.text).to eq("From object stream")
    end

    it "decodes FlateDecode content streams" do
      doc = extract(simple(["Compressed line one", "Compressed line two"],
                           compress: true))
      expect(doc.pages.first.lines)
        .to eq(["Compressed line one", "Compressed line two"])
    end

    it "supports text positioning operators and normalized lines" do
      content = <<~PDF
        BT
        /F1 12 Tf
        14 TL
        72 720 Td
        (Line one) Tj
        T*
        (Line   two) Tj
        (Line three) '
        ET
      PDF
      doc = extract(PdfFixtures.build(pages: [content]))
      expect(doc.pages.first.lines)
        .to eq(["Line one", "Line two", "Line three"])
    end

    it "supports TJ arrays with word-space threshold and consecutive strings" do
      content = <<~PDF
        BT /F1 12 Tf 72 720 Td
        [(Hello) -250 (world)] TJ
        0 -18 Td
        [(Hello) -50 (world)] TJ
        0 -18 Td
        (A) Tj (B) Tj
        ET
      PDF
      doc = extract(PdfFixtures.build(pages: [content]))
      expect(doc.pages.first.lines)
        .to eq(["Hello world", "Helloworld", "AB"])
    end

    it "decodes literal escapes, hex strings and inline image skips" do
      content = <<~PDF
        q BI /W 1 /H 1 /CS /G /BPC 8 ID #{0.chr} EI Q
        BT /F1 12 Tf 72 720 Td
        (Line \\(with\\) parens \\\\ end) Tj
        0 -18 Td <4869207468657265> Tj
        ET
      PDF
      doc = extract(PdfFixtures.build(pages: [content.b]))
      expect(doc.pages.first.lines)
        .to eq(["Line (with) parens \\ end", "Hi there"])
    end
  end

  describe "font decoding" do
    it "decodes WinAnsiEncoding high bytes and MacRomanEncoding" do
      winansi = "BT /F1 12 Tf 72 720 Td (caf\\351 \\200) Tj ET"
      doc = extract(PdfFixtures.build(pages: [winansi]))
      expect(doc.text).to eq("café €")
      mac = PdfFixtures.build(
        pages: ["BT /F1 12 Tf 72 720 Td (caf\\216) Tj ET"],
        fonts: { "F1" => { type: :simple, encoding: "MacRomanEncoding" } },
      )
      expect(extract(mac).text).to eq("café")
    end

    it "decodes Differences glyph names against a base encoding" do
      fonts = {
        "F1" => {
          type: :simple, base: "WinAnsiEncoding",
          differences: [65, "bullet", 66, "endash", 67, "quotedblleft"]
        },
      }
      pdf = PdfFixtures.build(
        pages: ["BT /F1 12 Tf 72 720 Td (ABC) Tj ET"], fonts: fonts,
      )
      expect(extract(pdf).text).to eq("•–“")
    end

    it "decodes simple fonts with ToUnicode bfchar and fallback encoding" do
      fonts = {
        "F1" => {
          type: :simple,
          to_unicode: PdfFixtures.to_unicode_cmap({ 65 => "Z" }),
        },
      }
      pdf = PdfFixtures.build(
        pages: ["BT /F1 12 Tf 72 720 Td (AB) Tj ET"], fonts: fonts,
      )
      expect(extract(pdf).text).to eq("ZB")
    end

    it "decodes ToUnicode bfrange entries for simple fonts" do
      fonts = {
        "F1" => {
          type: :simple,
          to_unicode: PdfFixtures.to_unicode_range_cmap(65, 67, 0x58),
        },
      }
      pdf = PdfFixtures.build(
        pages: ["BT /F1 12 Tf 72 720 Td (ABC) Tj ET"], fonts: fonts,
      )
      expect(extract(pdf).text).to eq("XYZ")
    end

    it "decodes composite Type0 fonts through 2-byte ToUnicode codes" do
      cmap = PdfFixtures.to_unicode_cmap({ 1 => "H", 2 => "i" },
                                         code_width: 2)
      fonts = { "F1" => { type: :type0, to_unicode: cmap } }
      pdf = PdfFixtures.build(
        pages: ["BT /F1 12 Tf 72 720 Td <00010002> Tj ET"], fonts: fonts,
      )
      expect(extract(pdf).text).to eq("Hi")
    end
  end

  describe "word-level diff" do
    let(:base_text) { ["The quick brown fox jumps over the lazy dog."] }
    let(:changed_text) { ["The quick brown fox leaps over the lazy dog."] }
    let(:base_pdf) { simple(base_text) }
    let(:changed_pdf) { simple(changed_text) }
    let(:result) { described_class.diff(base_pdf, changed_pdf) }

    it "reports deletions, insertions and deterministic segments" do
      expect(result.equivalent?).to be(false)
      expect(result.changed?).to be(true)
      expect(result.deletions).to eq(["jumps"])
      expect(result.insertions).to eq(["leaps"])
      expect(result.segments.map(&:to_h)).to eq(
        [
          { operation: :equal, text: "The quick brown fox " },
          { operation: :delete, text: "jumps" },
          { operation: :insert, text: "leaps" },
          { operation: :equal, text: " over the lazy dog." },
        ],
      )
      expect(result.html)
        .to eq("The quick brown fox <del>jumps</del>" \
               "<ins>leaps</ins> over the lazy dog.")
    end

    it "exposes the redline MarkSet and value equality" do
      expect(result.mark_set).to be_a(Canon::Redline::MarkSet)
      expect(result.mark_set.changed?).to be(true)
      expect(result.mark_set.to_html).to eq(result.html)
      expect(result).to eq(described_class.diff(base_pdf, changed_pdf))
      expect(result.hash).to eq(
        described_class.diff(base_pdf, changed_pdf).hash,
      )
      expect(result.before.text).to eq(base_text.first)
      expect(result.after.text).to eq(changed_text.first)
    end

    it "reports equivalent documents with no changes" do
      same = described_class.diff(base_pdf, base_pdf)
      expect(same.equivalent?).to be(true)
      expect(same.changed?).to be(false)
      expect(same.insertions).to eq([])
      expect(same.deletions).to eq([])
      expect(same.html).to eq(base_text.first)
      expect(same.segments.map(&:to_h))
        .to eq([{ operation: :equal, text: base_text.first }])
    end

    it "reverses insertions and deletions deterministically" do
      reversed = described_class.diff(changed_pdf, base_pdf)
      expect(reversed.deletions).to eq(["leaps"])
      expect(reversed.insertions).to eq(["jumps"])
      expect(reversed.html)
        .to eq("The quick brown fox <del>leaps</del>" \
               "<ins>jumps</ins> over the lazy dog.")
    end

    it "diffs multi-page text and exposes Document helpers" do
      first = extract(PdfFixtures.build(pages: [
                                          PdfFixtures.text_content(["Title"]),
                                          PdfFixtures.text_content(["Alpha beta gamma"]),
                                        ]))
      second = extract(PdfFixtures.build(pages: [
                                           PdfFixtures.text_content(["Title"]),
                                           PdfFixtures.text_content(["Alpha delta gamma"]),
                                         ]))
      result = first.word_diff(second)
      expect(result.deletions).to eq(["beta"])
      expect(result.insertions).to eq(["delta"])
      expect(first.diff(second)).to eq(result)
      expect(first.mark_set(second)).to eq(result.mark_set)
      expect(first.redline_html(second)).to eq(result.html)
      expect(described_class.diff(first, second)).to eq(result)
    end

    it "requires Document models for word diff" do
      doc = extract(base_pdf)
      expect { doc.word_diff("text") }
        .to raise_error(ArgumentError, /two Document/)
      expect { Canon::Pdf::DiffResult.new(before: doc, after: "x") }
        .to raise_error(ArgumentError, /two Document/)
    end
  end

  describe "malformed and unsupported documents" do
    it "refuses missing or malformed headers and missing EOF" do
      expect { extract("hello") }
        .to raise_error(Canon::MalformedPdfError, /missing PDF header/)
      expect { extract("%PDF-x.y\n%%EOF\n") }
        .to raise_error(Canon::MalformedPdfError, /malformed PDF header/)
      expect { extract("%PDF-1.4\nno eof") }
        .to raise_error(Canon::MalformedPdfError, /missing PDF %%EOF/)
      expect { extract(Object.new) }
        .to raise_error(Canon::PdfError, /unsupported PDF input/)
    end

    it "refuses encrypted PDF documents" do
      pdf = simple(["Secret"], trailer_extra: " /Encrypt << /Filter /Standard >>")
      expect { extract(pdf) }
        .to raise_error(Canon::EncryptedPdfError, /Encrypted PDF/)
    end

    it "refuses malformed objects, dictionaries and stream lengths" do
      malformed_dict = <<~PDF
        %PDF-1.4
        1 0 obj
        << /Type /Catalog /Pages 2 0 R
        endobj
        trailer
        << /Root 1 0 R >>
        %%EOF
      PDF
      expect { extract(malformed_dict) }
        .to raise_error(Canon::MalformedPdfError)
      bad_length = raw_stream_pdf("BT ET") do |objects|
        objects[4] = "<< /Length 9999 >>\nstream\nshort\nendstream"
      end
      expect { extract(bad_length) }
        .to raise_error(Canon::MalformedPdfError,
                        /Invalid PDF stream length/)
    end

    it "refuses missing catalogs, missing pages and page tree cycles" do
      no_root = "%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n" \
                "trailer\n<< /Size 2 >>\nstartxref\n0\n%%EOF\n"
      expect { extract(no_root) }
        .to raise_error(Canon::MalformedPdfError, /catalog not found/)
      no_pages = PdfFixtures.serialize(objects: {
                                         1 => "<< /Type /Catalog >>",
                                       })
      expect { extract(no_pages) }
        .to raise_error(Canon::MalformedPdfError, /no pages tree/)
      cycle = PdfFixtures.serialize(objects: {
                                      1 => "<< /Type /Catalog /Pages 2 0 R >>",
                                      2 => "<< /Type /Pages /Kids [2 0 R] /Count 1 >>",
                                    })
      expect { extract(cycle) }
        .to raise_error(Canon::MalformedPdfError, /page tree cycle/)
      bogus = PdfFixtures.serialize(objects: {
                                      1 => "<< /Type /Catalog /Pages 2 0 R >>",
                                      2 => "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                                      3 => "<< /Type /Bogus >>",
                                    })
      expect { extract(bogus) }
        .to raise_error(Canon::MalformedPdfError,
                        /Unexpected PDF page tree node type/)
    end

    it "refuses unsupported stream filters and predictors" do
      lzw = raw_stream_pdf("BT ET", filter: "LZWDecode")
      expect { extract(lzw) }
        .to raise_error(Canon::UnsupportedPdfError,
                        /Unsupported PDF filter: LZWDecode/)
      predictor = raw_stream_pdf(
        "BT ET", filter: "FlateDecode",
                 params: "<< /Predictor 12 >>"
      )
      expect { extract(predictor) }
        .to raise_error(Canon::UnsupportedPdfError,
                        /Unsupported PDF DecodeParms predictor/)
      bad_flate = raw_stream_pdf("not zlib data", filter: "FlateDecode")
      expect { extract(bad_flate) }
        .to raise_error(Canon::MalformedPdfError,
                        /Invalid FlateDecode stream/)
    end

    it "refuses malformed font dictionaries and encodings" do
      missing_font = PdfFixtures.build(
        pages: ["BT /F9 12 Tf 72 720 Td (x) Tj ET"],
      )
      expect { extract(missing_font) }
        .to raise_error(Canon::MalformedPdfError,
                        /font resource not found/)
      bad_encoding = PdfFixtures.build(
        pages: ["BT /F1 12 Tf 72 720 Td (x) Tj ET"],
        fonts: { "F1" => { type: :simple, encoding: "BogusEncoding" } },
      )
      expect { extract(bad_encoding) }
        .to raise_error(Canon::UnsupportedPdfError,
                        /Unsupported PDF font encoding/)
      type0 = PdfFixtures.build(
        pages: ["BT /F1 12 Tf 72 720 Td <0001> Tj ET"],
        fonts: { "F1" => { type: :type0 } },
      )
      expect { extract(type0) }
        .to raise_error(Canon::UnsupportedPdfError,
                        /Type0 font without a ToUnicode CMap/)
    end

    it "refuses malformed ToUnicode CMaps and glyph names" do
      bad_cmap = PdfFixtures.build(
        pages: ["BT /F1 12 Tf 72 720 Td (A) Tj ET"],
        fonts: {
          "F1" => {
            type: :simple,
            to_unicode: "<< /CIDInit >>\n1 beginbfchar\n<41> <0>\n" \
                        "endbfchar",
          },
        },
      )
      expect { extract(bad_cmap) }
        .to raise_error(Canon::MalformedPdfError,
                        /Invalid ToUnicode CMap target/)
      bad_glyph = PdfFixtures.build(
        pages: ["BT /F1 12 Tf 72 720 Td (A) Tj ET"],
        fonts: {
          "F1" => {
            type: :simple,
            differences: [65, "notarealglyph"],
          },
        },
      )
      expect { extract(bad_glyph) }
        .to raise_error(Canon::UnsupportedPdfError,
                        /Unsupported PDF glyph name/)
    end

    it "refuses malformed content stream operators and operands" do
      [
        "BT /F1 12 Tf 72 720 Td Tj ET",
        "BT /F1 12 Tf 72 720 Td [(ok) /Name] TJ ET",
        "BT /F9 Tf 72 720 Td (x) Tj ET",
        "BT /F1 12 Tf 72 720 Td (unterminated Tj ET",
        "BT /F1 12abc Tf 72 720 Td (x) Tj ET",
      ].each do |content|
        pdf = PdfFixtures.build(pages: [content])
        expect { extract(pdf) }
          .to raise_error(Canon::MalformedPdfError)
      end
    end
  end

  describe "limits" do
    it "enforces input, text, stream and page limits" do
      pdf = simple(["Hello world this is text"])
      expect { extract(pdf, max_pdf_bytes: 10) }
        .to raise_error(Canon::PdfSizeLimitError, /PDF input exceeds/)
      expect { extract(pdf, max_text_bytes: 5) }
        .to raise_error(Canon::PdfSizeLimitError, /extracted text exceeds/)
      two_pages = PdfFixtures.build(pages: [
                                      PdfFixtures.text_content(["a"]),
                                      PdfFixtures.text_content(["b"]),
                                    ])
      expect { extract(two_pages, max_pages: 1) }
        .to raise_error(Canon::PdfSizeLimitError, /page count exceeds/)
      huge = simple(["A" * 20_000], compress: true)
      expect { extract(huge, max_stream_bytes: 100) }
        .to raise_error(Canon::PdfSizeLimitError,
                        /Decoded PDF stream exceeds/)
    end

    it "validates limit arguments" do
      pdf = simple(["x"])
      [
        { max_pdf_bytes: 0 },
        { max_stream_bytes: "x" },
        { max_text_bytes: -1 },
        { max_pages: 1.5 },
      ].each do |limits|
        expect { extract(pdf, **limits) }
          .to raise_error(ArgumentError, /positive Integer/)
      end
    end
  end
end
