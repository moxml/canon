# frozen_string_literal: true

require "support/zip_builder"

# Minimal, realistic OOXML / ODF / EPUB package fixtures for the
# package-format specs (moxml/canon#457). Every package is built by
# {ZipBuilder} from plain Ruby strings — no binary fixture files, no
# network, no external tools.
module PackageFixtures
  PNG_BYTES = ("\x89PNG\r\n\x1A\n".b + "\x00\x00\x00\rIHDR".b +
    (0..31).to_a.pack("C*")).freeze
  EPUB_IMAGE = ("\x89PNG\r\n\x1A\n".b + "\x00\x00\x00\rIHDR".b +
    (32..63).to_a.pack("C*")).freeze

  OOXML_CONTENT_TYPES = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
  XML

  OOXML_ROOT_RELS = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
  XML

  OOXML_DOCUMENT = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Hello world</w:t></w:r></w:p></w:body></w:document>
  XML

  OOXML_STYLES = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:style w:type="paragraph" w:styleId="Normal"><w:name w:val="Normal"/></w:style></w:styles>
  XML

  OOXML_DOCUMENT_RELS = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
  XML

  OOXML_CORE = <<~XML
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>Sample</dc:title><dcterms:created xsi:type="dcterms:W3CDTF">2026-01-01T00:00:00Z</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">2026-01-01T00:00:00Z</dcterms:modified></cp:coreProperties>
  XML

  ODF_MIMETYPE = "application/vnd.oasis.opendocument.text"
  ODF_SPREADSHEET_MIMETYPE =
    "application/vnd.oasis.opendocument.spreadsheet"
  ODF_PRESENTATION_MIMETYPE =
    "application/vnd.oasis.opendocument.presentation"

  ODF_CONTENT = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.3"><office:body><office:text><text:p>Hello ODF</text:p></office:text></office:body></office:document-content>
  XML

  ODF_STYLES = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" office:version="1.3"/>
  XML

  ODF_META = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <office:document-meta xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:meta="urn:oasis:names:tc:opendocument:xmlns:meta:1.0" office:version="1.3"><office:meta><meta:generation-date>2026-01-01T00:00:00Z</meta:generation-date></office:meta></office:document-meta>
  XML

  ODF_MANIFEST = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.3"><manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.text"/><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/><manifest:file-entry manifest:full-path="styles.xml" manifest:media-type="text/xml"/><manifest:file-entry manifest:full-path="meta.xml" manifest:media-type="text/xml"/><manifest:file-entry manifest:full-path="META-INF/manifest.xml" manifest:media-type="text/xml"/></manifest:manifest>
  XML

  EPUB_MIMETYPE = "application/epub+zip"

  EPUB_CONTAINER = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
  XML

  EPUB_OPF = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">urn:uuid:1234</dc:identifier><dc:title>Sample</dc:title><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata><manifest><item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/><item id="css" href="style.css" media-type="text/css"/><item id="img" href="image.png" media-type="image/png"/></manifest></package>
  XML

  EPUB_CHAPTER1 = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE html>
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Chapter 1</title></head><body><h1>Chapter 1</h1><p>Hello EPUB</p></body></html>
  XML

  EPUB_CSS = "body { font-family: serif; }\n"

  module_function

  def ooxml_entries
    [
      { name: "[Content_Types].xml", data: OOXML_CONTENT_TYPES },
      { name: "_rels/.rels", data: OOXML_ROOT_RELS },
      { name: "word/document.xml", data: OOXML_DOCUMENT },
      { name: "word/styles.xml", data: OOXML_STYLES },
      { name: "word/_rels/document.xml.rels", data: OOXML_DOCUMENT_RELS },
      { name: "docProps/core.xml", data: OOXML_CORE },
      { name: "word/media/image1.png", data: PNG_BYTES },
    ]
  end

  def odf_entries
    [
      { name: "mimetype", data: ODF_MIMETYPE, compress: false },
      { name: "content.xml", data: ODF_CONTENT },
      { name: "styles.xml", data: ODF_STYLES },
      { name: "meta.xml", data: ODF_META },
      { name: "META-INF/manifest.xml", data: ODF_MANIFEST },
    ]
  end

  def epub_entries
    [
      { name: "mimetype", data: EPUB_MIMETYPE, compress: false },
      { name: "META-INF/container.xml", data: EPUB_CONTAINER },
      { name: "OEBPS/content.opf", data: EPUB_OPF },
      { name: "OEBPS/chapter1.xhtml", data: EPUB_CHAPTER1 },
      { name: "OEBPS/style.css", data: EPUB_CSS },
      { name: "OEBPS/image.png", data: EPUB_IMAGE },
    ]
  end

  # Build a package from an entry list, applying overrides, drops and
  # extra entries before handing it to {ZipBuilder}.
  def build(entries, overrides: {}, extra: [], drop: [], **options)
    selected = entries.reject { |entry| drop.include?(entry[:name]) }
    selected = selected.map do |entry|
      if overrides.key?(entry[:name])
        entry.merge(data: overrides[entry[:name]])
      else
        entry
      end
    end
    ZipBuilder.build(selected + extra, **options)
  end

  def ooxml(**options)
    build(ooxml_entries, **options)
  end

  def odf(**options)
    build(odf_entries, **options)
  end

  def epub(**options)
    build(epub_entries, **options)
  end

  # A minimal OOXML workbook (xlsx) package.
  def xlsx(**options)
    ZipBuilder.build([
                       { name: "[Content_Types].xml", data: ooxml_content_types("spreadsheetml") },
                       { name: "xl/workbook.xml",
                         data: '<workbook xmlns="http://schemas.openxmlformats.org/' \
                               'spreadsheetml/2006/main"/>' },
                     ], **options)
  end

  # A minimal OOXML presentation (pptx) package.
  def pptx(**options)
    ZipBuilder.build([
                       { name: "[Content_Types].xml", data: ooxml_content_types("presentationml") },
                       { name: "ppt/presentation.xml",
                         data: '<p:presentation xmlns:p="http://schemas.openxmlformats.org/' \
                               'presentationml/2006/main"/>' },
                     ], **options)
  end

  def ooxml_content_types(family)
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="xml" ContentType="application/xml"/><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Override PartName="/main.xml" ContentType="application/vnd.openxmlformats-officedocument.#{family}.main+xml"/></Types>
    XML
  end
end
