# frozen_string_literal: true

require "spec_helper"
require "zlib"
require "support/facturx_pdf_builder"

RSpec.describe "Canon::Profiles::Einvoice::FacturxPdf" do
  let(:einvoice) { Canon::Profiles::Einvoice }
  let(:facturx_pdf) { FacturxPdfBuilder }
  let(:fixture_dir) do
    File.expand_path("../../../fixtures/einvoice", __dir__)
  end

  def fixture_bytes(name)
    File.binread(File.join(fixture_dir, name))
  end

  def fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  def facturx_hybrid
    fixture_bytes("facturx-hybrid.pdf")
  end

  def zugferd_hybrid
    fixture_bytes("zugferd-hybrid.pdf")
  end

  describe "hybrid PDF extraction" do
    it "extracts the embedded Factur-X XML byte-for-byte" do
      embedded = einvoice.pdf_attachment(facturx_hybrid)
      expected = fixture_bytes("cii-facturx-1.10-extended.xml")
      expect(embedded.xml).to eq(expected)
      expect(embedded.bytesize).to eq(expected.bytesize)
      expect(embedded.filename).to eq("factur-x.xml")
      expect(embedded.mime_type).to eq("text/xml")
      expect(embedded.relationship).to eq("Alternative")
      expect(embedded.description).to eq("Synthetic Factur-X invoice")
      expect(einvoice.extract_pdf_xml(facturx_hybrid)).to eq(expected)
    end

    it "exposes attachment metadata and value equality" do
      first = einvoice.pdf_attachment(facturx_hybrid)
      second = einvoice.pdf_attachment(facturx_hybrid)
      expect(first).to eq(second)
      expect(first.hash).to eq(second.hash)
      expect(first.to_h).to eq(
        filename: "factur-x.xml",
        mime_type: "text/xml",
        relationship: "Alternative",
        description: "Synthetic Factur-X invoice",
        bytesize: fixture_bytes("cii-facturx-1.10-extended.xml").bytesize,
      )
      expect(first).not_to eq(einvoice.pdf_attachment(zugferd_hybrid))
    end

    it "parses the extracted Factur-X XML as a document" do
      doc = einvoice.document_from_pdf(facturx_hybrid)
      expect(doc.profile).to eq(:cii)
      expect(doc.metadata).to include(
        facturx: true, facturx_level: "extended",
        facturx_family: :facturx, number: "FX-2027-0110"
      )
      expect(doc.digest)
        .to eq(einvoice.digest(fixture("cii-facturx-1.10-extended.xml")))
      expect(einvoice.document_from_pdf(facturx_hybrid, profile: :cii)
        .profile).to eq(:cii)
      expect do
        einvoice.document_from_pdf(facturx_hybrid,
                                   profile: :ubl_invoice)
      end
        .to raise_error(einvoice::ProfileMismatchError)
    end

    it "extracts an uncompressed ZUGFeRD attachment with UTF-16 filename" do
      embedded = einvoice.pdf_attachment(zugferd_hybrid)
      expected = fixture_bytes("cii-zugferd-2.6-extended.xml")
      expect(embedded.xml).to eq(expected)
      expect(embedded.filename).to eq("zugferd-invoice.xml")
      expect(embedded.mime_type).to eq("text/xml")
      expect(embedded.relationship).to eq("Alternative")
      expect(embedded.description).to be_nil
      expect(einvoice.extract_pdf_xml(zugferd_hybrid)).to eq(expected)
      doc = einvoice.document_from_pdf(zugferd_hybrid)
      expect(doc.facturx_family).to eq(:zugferd)
      expect(doc.facturx_level).to eq("extended")
    end

    it "decodes an indirect stream length and a filter array" do
      xml = "<Invoice/>"
      compressed = Zlib::Deflate.deflate(xml)
      pdf = facturx_pdf.build({
                                1 => "<< /Type /Catalog /AF [2 0 R] >>",
                                2 => "<< /Type /Filespec /F (factur-x.xml) " \
                                     "/UF (factur-x.xml) /EF << /F 3 0 R >> >>",
                                3 => "<< /Type /EmbeddedFile /Subtype /text#2Fxml " \
                                     "/Filter [/FlateDecode] /Length 6 0 R >>\n" \
                                     "stream\n".b + compressed + "\nendstream".b,
                                6 => compressed.bytesize.to_s,
                              })
      expect(einvoice.extract_pdf_xml(pdf)).to eq(xml.b)
    end

    it "extracts a FileSpec stored inside an object stream" do
      xml = fixture("cii-facturx.xml")
      stream = facturx_pdf.stream_object(
        xml, dict_prefix: "/Subtype /text#2Fxml ", compress: true
      )
      filespec = "<< /Type /Filespec /F (factur-x.xml) " \
                 "/UF (factur-x.xml) /EF << /F 5 0 R >> >>"
      header = "4 0 "
      first = header.bytesize
      objstm_body = header + filespec
      compressed = Zlib::Deflate.deflate(objstm_body)
      objstm = "<< /Type /ObjStm /N 1 /First #{first} " \
               "/Filter /FlateDecode /Length #{compressed.bytesize} >>\n" \
               "stream\n".b + compressed + "\nendstream".b
      pdf = facturx_pdf.build({
                                1 => "<< /Type /Catalog /Pages 2 0 R /AF [4 0 R] >>",
                                2 => "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                                3 => "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] >>",
                                5 => stream,
                                10 => objstm,
                              })
      expect(einvoice.extract_pdf_xml(pdf)).to eq(xml.b)
    end
  end

  describe "attachment selection" do
    it "prefers the standard Factur-X filename over other XML parts" do
      xml = "<Invoice/>"
      pdf = facturx_pdf.build({
                                1 => "<< /Type /Catalog /AF [4 0 R 6 0 R] >>",
                                4 => "<< /Type /Filespec /F (factur-x.xml) " \
                                     "/UF (factur-x.xml) /EF << /F 5 0 R >> >>",
                                5 => facturx_pdf.stream_object(
                                  xml, dict_prefix: "/Subtype /text#2Fxml "
                                ),
                                6 => "<< /Type /Filespec /F (other.xml) " \
                                     "/UF (other.xml) /EF << /F 7 0 R >> >>",
                                7 => facturx_pdf.stream_object(
                                  "<Other/>", dict_prefix: "/Subtype /text#2Fxml "
                                ),
                              })
      expect(einvoice.extract_pdf_xml(pdf)).to eq(xml.b)
    end

    it "selects one non-standard XML attachment and refuses ambiguous ones" do
      xml = "<Invoice/>"
      single = facturx_pdf.simple_pdf(xml: xml, filename: "invoice.xml",
                                      compress: false)
      expect(einvoice.extract_pdf_xml(single)).to eq(xml.b)

      ambiguous = facturx_pdf.build({
                                      1 => "<< /Type /Catalog /AF [4 0 R 6 0 R] >>",
                                      4 => "<< /Type /Filespec /F (a.xml) /EF << /F 5 0 R >> >>",
                                      5 => facturx_pdf.stream_object(
                                        xml, dict_prefix: "/Subtype /text#2Fxml "
                                      ),
                                      6 => "<< /Type /Filespec /F (b.xml) /EF << /F 7 0 R >> >>",
                                      7 => facturx_pdf.stream_object(
                                        xml, dict_prefix: "/Subtype /text#2Fxml "
                                      ),
                                    })
      expect { einvoice.pdf_attachment(ambiguous) }
        .to raise_error(einvoice::AmbiguousPdfAttachmentError, /a\.xml/)
    end

    it "refuses PDFs with no XML attachment" do
      pdf = facturx_pdf.build({
                                1 => "<< /Type /Catalog /Pages 2 0 R >>",
                                2 => "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                                3 => "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] >>",
                              })
      expect { einvoice.pdf_attachment(pdf) }
        .to raise_error(einvoice::MissingEmbeddedXmlError, /No embedded XML/)
    end
  end

  describe "malformed and unsafe inputs" do
    it "validates input type, header and EOF markers" do
      expect { einvoice.pdf_attachment(123) }.to raise_error(TypeError)
      expect { einvoice.pdf_attachment("") }.to raise_error(
        einvoice::InvalidPdfError, /missing %PDF header/
      )
      expect { einvoice.pdf_attachment("%PDF-1.7\n") }.to raise_error(
        einvoice::InvalidPdfError, /missing %%EOF marker/
      )
      truncated = facturx_hybrid.byteslice(0, facturx_hybrid.bytesize / 2)
      expect { einvoice.pdf_attachment(truncated) }.to raise_error(
        einvoice::InvalidPdfError,
      )
    end

    it "refuses malformed object syntax and encrypted PDFs" do
      malformed = "%PDF-1.7\n1 0 obj\n<< /Type /Catalog\n%%EOF\n".b
      expect { einvoice.pdf_attachment(malformed) }.to raise_error(
        einvoice::InvalidPdfError, /Unterminated PDF dictionary/
      )
      encrypted = facturx_pdf.build(
        { 1 => "<< /Type /Catalog >>" },
        trailer_extra: " /Encrypt 6 0 R",
      )
      expect { einvoice.pdf_attachment(encrypted) }.to raise_error(
        einvoice::InvalidPdfError, /Encrypted PDF/
      )
    end

    it "refuses unsupported filters and invalid FlateDecode streams" do
      pdf = facturx_pdf.build({
                                1 => "<< /Type /Catalog /AF [2 0 R] >>",
                                2 => "<< /Type /Filespec /F (a.xml) /EF << /F 3 0 R >> >>",
                                3 => "<< /Type /EmbeddedFile /Subtype /text#2Fxml " \
                                     "/Filter /ASCII85Decode /Length 4 >>\nstream\nabcd\n" \
                                     "endstream".b,
                              })
      expect { einvoice.pdf_attachment(pdf) }.to raise_error(
        einvoice::InvalidPdfError, /Unsupported PDF filter: ASCII85Decode/
      )
      bad_flate = facturx_pdf.build({
                                      1 => "<< /Type /Catalog /AF [2 0 R] >>",
                                      2 => "<< /Type /Filespec /F (a.xml) /EF << /F 3 0 R >> >>",
                                      3 => "<< /Type /EmbeddedFile /Subtype /text#2Fxml " \
                                           "/Filter /FlateDecode /Length 4 >>\nstream\nabcd\n" \
                                           "endstream".b,
                                    })
      expect { einvoice.pdf_attachment(bad_flate) }.to raise_error(
        einvoice::InvalidPdfError, /Invalid FlateDecode/
      )
    end

    it "enforces PDF and decoded XML size limits" do
      expect { einvoice.pdf_attachment(facturx_hybrid, max_pdf_bytes: 100) }
        .to raise_error(einvoice::PdfSizeLimitError, /exceeds 100/)
      expect { einvoice.pdf_attachment(facturx_hybrid, max_xml_bytes: 100) }
        .to raise_error(einvoice::PdfSizeLimitError, /exceeds 100/)
      bomb_xml = "<a>#{' ' * 200_000}</a>"
      bomb_pdf = facturx_pdf.simple_pdf(xml: bomb_xml, compress: true)
      expect { einvoice.pdf_attachment(bomb_pdf, max_xml_bytes: 1024) }
        .to raise_error(einvoice::PdfSizeLimitError, /exceeds 1024/)
      expect { einvoice.pdf_attachment(facturx_hybrid, max_pdf_bytes: 0) }
        .to raise_error(ArgumentError, /max_pdf_bytes/)
      expect { einvoice.pdf_attachment(facturx_hybrid, max_xml_bytes: "x") }
        .to raise_error(ArgumentError, /max_xml_bytes/)
    end
  end
end
