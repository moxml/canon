# frozen_string_literal: true

require "support/zip_builder"

# Synthetic contract DOCX fixtures for the tracked-changes specs
# (moxml/canon#533). Packages are built in memory with ZipBuilder from
# plain Ruby strings — no binary fixtures, no external tools.
module DocxFixtures
  W_NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

  CONTENT_TYPES = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/></Types>
  XML

  ROOT_RELS = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
  XML

  DOCUMENT_RELS = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
  XML

  STYLES = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/></w:style><w:style w:type="paragraph" w:styleId="Normal"><w:name w:val="Normal"/></w:style></w:styles>
  XML

  BEFORE_PARAGRAPHS = [
    { style: "Heading1", text: "Master Services Agreement" },
    { text: "This Agreement is made between Acme Inc. and Buyer LLC." },
    { text: "The Services shall be performed with reasonable skill and care." },
    { text: "The fee is payable within 30 days of invoice." },
    { text: "Schedule A is attached." },
    { text: "Either party may terminate with 30 days' written notice." },
  ].freeze

  AFTER_PARAGRAPHS = [
    { style: "Heading1", text: "Master Services Agreement" },
    { text: "This Agreement is made between Acme Inc. and Buyer LLC." },
    { text: "The Services shall be performed with reasonable skill and " \
            "care and in accordance with the agreed schedule." },
    { text: "The fee is payable within 45 days of invoice." },
    { text: "Either party may terminate with 30 days' written notice." },
    { text: "Governing law: England and Wales." },
  ].freeze

  module_function

  def escape(value)
    value.to_s
      .gsub("&", "&amp;")
      .gsub("<", "&lt;")
      .gsub(">", "&gt;")
  end

  def paragraph_xml(paragraph)
    style = paragraph[:style]
    text = paragraph[:text]
    props = style ? %(<w:pPr><w:pStyle w:val="#{escape(style)}"/></w:pPr>) : ""
    run = %(<w:r><w:t>#{escape(text)}</w:t></w:r>)
    "<w:p>#{props}#{run}</w:p>"
  end

  def document_xml(paragraphs)
    body = paragraphs.map { |paragraph| paragraph_xml(paragraph) }.join
    "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<w:document xmlns:w=\"#{W_NS}\"><w:body>#{body}</w:body></w:document>\n"
  end

  def docx_from_xml(document_xml, extra_entries: {})
    entries = [
      { name: "[Content_Types].xml", data: CONTENT_TYPES, compress: true },
      { name: "_rels/.rels", data: ROOT_RELS, compress: true },
      { name: "word/document.xml", data: document_xml, compress: true },
      { name: "word/styles.xml", data: STYLES, compress: true },
      { name: "word/_rels/document.xml.rels", data: DOCUMENT_RELS,
        compress: true },
    ]
    extra_entries.each do |name, data|
      entries << { name: name, data: data, compress: true }
    end
    ZipBuilder.build(entries)
  end

  def before_docx
    docx_from_xml(document_xml(BEFORE_PARAGRAPHS))
  end

  def after_docx
    docx_from_xml(document_xml(AFTER_PARAGRAPHS))
  end

  def before_document_xml
    document_xml(BEFORE_PARAGRAPHS)
  end

  def after_document_xml
    document_xml(AFTER_PARAGRAPHS)
  end
end
