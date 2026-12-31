# frozen_string_literal: true

require "spec_helper"
require "openssl"
require "pathname"
require "stringio"
require "tempfile"
require "support/zip_builder"
require "support/package_fixtures"

RSpec.describe "Canon::Package document packages (moxml/canon#457)" do
  def digest_of(input, **options)
    Canon::Package.digest(input, **options)
  end

  describe "package detection and manifests" do
    it "detects OOXML and its document subtype" do
      archive = Canon::Package.open(PackageFixtures.ooxml)
      expect(archive.format).to eq(:ooxml)
      expect(archive.subtype).to eq(:docx)
      expect(Canon::Package.detect(PackageFixtures.xlsx)).to eq(:ooxml)
      expect(Canon::Package.open(PackageFixtures.xlsx).subtype).to eq(:xlsx)
      expect(Canon::Package.open(PackageFixtures.pptx).subtype).to eq(:pptx)
    end

    it "detects ODF and its document subtype from the mimetype" do
      odt = Canon::Package.open(PackageFixtures.odf)
      expect(odt.format).to eq(:odf)
      expect(odt.subtype).to eq(:odt)
      ods = PackageFixtures.odf(
        overrides: { "mimetype" => PackageFixtures::ODF_SPREADSHEET_MIMETYPE },
      )
      expect(Canon::Package.open(ods).subtype).to eq(:ods)
      odp = PackageFixtures.odf(
        overrides: { "mimetype" => PackageFixtures::ODF_PRESENTATION_MIMETYPE },
      )
      expect(Canon::Package.open(odp).subtype).to eq(:odp)
    end

    it "detects EPUB from the stored-first mimetype entry" do
      entries = PackageFixtures.epub_entries
      expect(entries.first).to eq({
                                    name: "mimetype",
                                    data: PackageFixtures::EPUB_MIMETYPE,
                                    compress: false,
                                  })
      archive = Canon::Package.open(PackageFixtures.epub)
      expect(archive.format).to eq(:epub)
      expect(archive.subtype).to eq(:epub)
    end

    it "detects EPUB even when the mimetype entry is not first" do
      entries = PackageFixtures.epub_entries.rotate(2)
      expect(Canon::Package.detect(ZipBuilder.build(entries))).to eq(:epub)
    end

    it "rejects a ZIP that is not an OOXML, ODF or EPUB package" do
      plain = ZipBuilder.build([{ name: "hello.txt", data: "hi" }])
      expect { Canon::Package.open(plain) }
        .to raise_error(Canon::Package::UnsupportedPackageError,
                        /unrecognized package format/)
      expect { Canon::Package.open(ZipBuilder.build([])) }
        .to raise_error(Canon::Package::UnsupportedPackageError)
    end

    it "rejects non-ZIP bytes and truncated archives" do
      expect { Canon::Package.open("not a zip at all") }
        .to raise_error(Canon::Package::MalformedPackageError, /not a ZIP/)
      expect { Canon::Package.open(PackageFixtures.ooxml[0, 120]) }
        .to raise_error(Canon::Package::MalformedPackageError)
    end

    it "accepts bytes, a file path, a Pathname, a StringIO and an IO" do
      bytes = PackageFixtures.ooxml
      expected = digest_of(bytes)
      expect(digest_of(StringIO.new(bytes))).to eq(expected)
      Tempfile.create(["sample", ".docx"]) do |file|
        file.binmode
        file.write(bytes)
        file.flush
        expect(digest_of(file.path)).to eq(expected)
        expect(digest_of(Pathname.new(file.path))).to eq(expected)
        file.rewind
        expect(digest_of(file)).to eq(expected)
      end
    end

    it "resolves OOXML content types from [Content_Types].xml" do
      types = Canon::Package.open(PackageFixtures.ooxml).content_types
      expect(types["word/document.xml"]).to eq(
        "application/vnd.openxmlformats-officedocument." \
        "wordprocessingml.document.main+xml",
      )
      expect(types["word/styles.xml"]).to eq(
        "application/vnd.openxmlformats-officedocument." \
        "wordprocessingml.styles+xml",
      )
      expect(types["word/_rels/document.xml.rels"]).to eq(
        "application/vnd.openxmlformats-package.relationships+xml",
      )
      expect(types["_rels/.rels"]).to eq(
        "application/vnd.openxmlformats-package.relationships+xml",
      )
      expect(types["word/media/image1.png"]).to eq("image/png")
      expect(types["[Content_Types].xml"]).to eq("application/xml")
    end

    it "resolves ODF content types from META-INF/manifest.xml" do
      types = Canon::Package.open(PackageFixtures.odf).content_types
      expect(types["content.xml"]).to eq("text/xml")
      expect(types["styles.xml"]).to eq("text/xml")
      expect(types["meta.xml"]).to eq("text/xml")
      expect(types["mimetype"]).to eq("text/plain")
    end

    it "resolves EPUB content types from container.xml -> OPF" do
      types = Canon::Package.open(PackageFixtures.epub).content_types
      expect(types["OEBPS/chapter1.xhtml"]).to eq("application/xhtml+xml")
      expect(types["OEBPS/style.css"]).to eq("text/css")
      expect(types["OEBPS/image.png"]).to eq("image/png")
      expect(types["OEBPS/content.opf"]).to eq("application/oebps-package+xml")
      expect(types["mimetype"]).to eq("text/plain")
    end

    it "classifies parts into XML, HTML and raw canonical lanes" do
      formats = Canon::Package.parts(PackageFixtures.ooxml)
        .to_h { |part| [part.path, part.format] }
      expect(formats["word/document.xml"]).to eq(:xml)
      expect(formats["_rels/.rels"]).to eq(:xml)
      expect(formats["word/media/image1.png"]).to eq(:raw)
      expect(formats["[Content_Types].xml"]).to eq(:xml)

      epub_formats = Canon::Package.parts(PackageFixtures.epub)
        .to_h { |part| [part.path, part.format] }
      expect(epub_formats["OEBPS/chapter1.xhtml"]).to eq(:html)
      expect(epub_formats["OEBPS/content.opf"]).to eq(:xml)
      expect(epub_formats["OEBPS/style.css"]).to eq(:raw)
      expect(epub_formats["mimetype"]).to eq(:raw)
    end
  end

  describe "canonical package digest" do
    it "pins the reference fixture digests (stability contract)" do
      expect(digest_of(PackageFixtures.ooxml)).to eq(
        "367f82ffa3660fe7dc253444ed50431192dbb57fbd6b38f82fdd6a99d22b88cb",
      )
      expect(digest_of(PackageFixtures.odf)).to eq(
        "08519024035ec89390ee462ed9832ffa20f191c923b0677f647fe6db94144fd3",
      )
      expect(digest_of(PackageFixtures.epub)).to eq(
        "7f3afa92d416eac353497293ad153ee9019702f34ab338d4fbcce5c69268146a",
      )
    end

    it "digests the JCS manifest of sorted [path, format, digest] triples" do
      manifest = digest_of(PackageFixtures.ooxml, manifest: true)
      triples = manifest[:parts].map do |part|
        [part[:path], part[:format].to_s, part[:digest]]
      end
      expected = OpenSSL::Digest::SHA256.hexdigest(
        Canon::Json::JCS.serialize(triples),
      )
      expect(manifest[:digest]).to eq(expected)
      expect(manifest[:digest]).to eq(digest_of(PackageFixtures.ooxml))
      expect(manifest[:algorithm]).to eq("sha256")
      expect(manifest[:format]).to eq(:ooxml)
      expect(manifest[:subtype]).to eq(:docx)
      paths = manifest[:parts].map { |part| part[:path] }
      expect(paths).to eq(paths.sort_by(&:b))
    end

    it "digests each part by its canonical lane" do
      manifest = digest_of(PackageFixtures.ooxml, manifest: true)
      parts = manifest[:parts].to_h { |part| [part[:path], part[:digest]] }
      expect(parts["word/document.xml"]).to eq(
        Canon::Digest.digest(PackageFixtures::OOXML_DOCUMENT, :xml),
      )
      expect(parts["word/media/image1.png"]).to eq(
        OpenSSL::Digest::SHA256.hexdigest(PackageFixtures::PNG_BYTES),
      )
      epub_parts = digest_of(PackageFixtures.epub, manifest: true)[:parts]
        .to_h { |part| [part[:path], part[:digest]] }
      expect(epub_parts["OEBPS/chapter1.xhtml"]).to eq(
        Canon::Digest.digest(PackageFixtures::EPUB_CHAPTER1, :html),
      )
    end

    it "accepts any OpenSSL digest algorithm" do
      sha512 = digest_of(PackageFixtures.ooxml, algorithm: "sha512")
      expect(sha512.length).to eq(128)
      manifest = digest_of(PackageFixtures.ooxml, algorithm: "sha512",
                                                  manifest: true)
      expect(manifest[:algorithm]).to eq("sha512")
      triples = manifest[:parts].map do |part|
        [part[:path], part[:format].to_s, part[:digest]]
      end
      expect(sha512).to eq(
        OpenSSL::Digest.new("sha512").hexdigest(
          Canon::Json::JCS.serialize(triples),
        ),
      )
      expect(sha512).not_to eq(digest_of(PackageFixtures.ooxml))
    end

    it "is independent of ZIP entry order" do
      forward = ZipBuilder.build(PackageFixtures.ooxml_entries)
      reversed = ZipBuilder.build(PackageFixtures.ooxml_entries.reverse)
      rotated = ZipBuilder.build(PackageFixtures.ooxml_entries.rotate(3))
      expect(digest_of(reversed)).to eq(digest_of(forward))
      expect(digest_of(rotated)).to eq(digest_of(forward))
    end

    it "is independent of ZIP compression, timestamps and comment" do
      reference = PackageFixtures.ooxml
      stored = ZipBuilder.build(
        PackageFixtures.ooxml_entries.map { |e| e.merge(compress: false) },
        dos_time: 0x4321, dos_date: 0x2B5A, comment: "a zip comment",
      )
      deflated = PackageFixtures.ooxml(dos_time: 0x1234, dos_date: 0x0021)
      expect(digest_of(stored)).to eq(digest_of(reference))
      expect(digest_of(deflated)).to eq(digest_of(reference))
    end

    it "is independent of ZIP64 record layout" do
      plain = PackageFixtures.odf
      expect(digest_of(PackageFixtures.odf(zip64: true)))
        .to eq(digest_of(plain))
      single = ZipBuilder.build(
        PackageFixtures.ooxml_entries.map do |entry|
          entry.merge(zip64: entry[:name] == "word/document.xml")
        end,
      )
      expect(digest_of(single)).to eq(digest_of(PackageFixtures.ooxml))
    end

    it "skips ZIP directory entries" do
      with_dir = ZipBuilder.build(PackageFixtures.ooxml_entries +
        [{ name: "word/", data: "" }])
      expect(digest_of(with_dir)).to eq(digest_of(PackageFixtures.ooxml))
      expect(Canon::Package.parts(with_dir).map(&:path))
        .not_to include("word/")
    end

    it "treats reformat-only XML changes as equivalent" do
      pretty = Canon.format_xml(PackageFixtures::OOXML_DOCUMENT)
      changed = PackageFixtures.ooxml(
        overrides: { "word/document.xml" => pretty },
      )
      expect(digest_of(changed)).to eq(digest_of(PackageFixtures.ooxml))
      expect(Canon::Package.equivalent?(changed, PackageFixtures.ooxml))
        .to be(true)
    end

    it "canonicalizes attribute order and XML declaration away" do
      original = '<root xmlns="urn:x" a="1" b="2"><item/></root>'
      reordered = '<?xml version="1.0" encoding="UTF-8"?>' \
                  '<root xmlns="urn:x" b="2" a="1"><item></item></root>'
      changed = PackageFixtures.ooxml(
        overrides: { "word/document.xml" => original },
      )
      same = PackageFixtures.ooxml(
        overrides: { "word/document.xml" => reordered },
      )
      expect(digest_of(changed)).to eq(digest_of(same))
    end

    it "ignores comments in XML parts (C14N strips comments)" do
      with_comment = PackageFixtures.ooxml(
        overrides: {
          "word/document.xml" => PackageFixtures::OOXML_DOCUMENT
            .sub("<w:body>", "<w:body><!-- editorial note -->"),
        },
      )
      expect(digest_of(with_comment)).to eq(digest_of(PackageFixtures.ooxml))
    end

    it "changes when XML text content changes" do
      changed = PackageFixtures.ooxml(
        overrides: {
          "word/document.xml" => PackageFixtures::OOXML_DOCUMENT
            .sub("Hello world", "Hello there"),
        },
      )
      expect(digest_of(changed)).not_to eq(digest_of(PackageFixtures.ooxml))
      expect(Canon::Package.equivalent?(changed, PackageFixtures.ooxml))
        .to be(false)
    end

    it "changes when a binary part changes" do
      changed = PackageFixtures.ooxml(
        overrides: { "word/media/image1.png" => "\x00\x01\x02".b },
      )
      expect(digest_of(changed)).not_to eq(digest_of(PackageFixtures.ooxml))
    end

    it "includes in-content timestamps in the digest" do
      modified = PackageFixtures.ooxml(
        overrides: {
          "docProps/core.xml" => PackageFixtures::OOXML_CORE
            .sub("2026-01-01T00:00:00Z</dcterms:modified>",
                 "2026-12-31T23:59:59Z</dcterms:modified>"),
        },
      )
      expect(digest_of(modified)).not_to eq(digest_of(PackageFixtures.ooxml))
      odf_meta = PackageFixtures.odf(
        overrides: {
          "meta.xml" => PackageFixtures::ODF_META
            .sub("2026-01-01T00:00:00Z", "2027-01-01T00:00:00Z"),
        },
      )
      expect(digest_of(odf_meta)).not_to eq(digest_of(PackageFixtures.odf))
    end

    it "digests all parts and excludes only explicit ignore globs" do
      manifest = digest_of(PackageFixtures.ooxml, manifest: true)
      expect(manifest[:parts].size).to eq(7)

      modified_core = PackageFixtures.ooxml(
        overrides: {
          "docProps/core.xml" => PackageFixtures::OOXML_CORE
            .sub("Sample", "Other"),
        },
      )
      expect(digest_of(modified_core, ignore: ["docProps/*"]))
        .to eq(digest_of(PackageFixtures.ooxml, ignore: ["docProps/*"]))
      expect(digest_of(modified_core, ignore: ["core.xml"]))
        .to eq(digest_of(PackageFixtures.ooxml, ignore: ["core.xml"]))
      ignored = digest_of(PackageFixtures.ooxml, ignore: ["docProps/*"],
                                                 manifest: true)
      expect(ignored[:parts].map { |part| part[:path] })
        .not_to include("docProps/core.xml")
      expect(ignored[:digest])
        .not_to eq(digest_of(PackageFixtures.ooxml))
    end

    it "decodes UTF-16 and declared-encoding XML parts to the same digest" do
      utf8 = '<root xmlns="urn:x"><text>café</text></root>'
      utf16 = "\xFF\xFE".b + utf8.encode("UTF-16LE").b
      latin1 = '<?xml version="1.0" encoding="ISO-8859-1"?>' \
               '<root xmlns="urn:x"><text>café</text></root>'
      latin1_bytes = latin1.encode("ISO-8859-1").b
      base = PackageFixtures.ooxml(overrides: { "word/document.xml" => utf8 })
      utf16_pkg = PackageFixtures.ooxml(
        overrides: { "word/document.xml" => utf16 },
      )
      latin_pkg = PackageFixtures.ooxml(
        overrides: { "word/document.xml" => latin1_bytes },
      )
      expect(digest_of(utf16_pkg)).to eq(digest_of(base))
      expect(digest_of(latin_pkg)).to eq(digest_of(base))
    end

    it "raises PartParseError for an undecodable XML part" do
      broken = PackageFixtures.ooxml(
        overrides: { "word/document.xml" => "<root>\xFF\xFE</root>".b },
      )
      expect { digest_of(broken) }
        .to raise_error(Canon::Package::PartParseError, /word\/document\.xml/)
    end

    it "exposes parts, inclusion and raw content on the archive" do
      archive = Canon::Package.open(PackageFixtures.ooxml)
      expect(archive.include?("word/document.xml")).to be(true)
      expect(archive.include?("word/missing.xml")).to be(false)
      expect(archive.content("word/document.xml"))
        .to eq(PackageFixtures::OOXML_DOCUMENT)
      expect(archive.entries.map(&:name))
        .to eq(archive.entries.map(&:name).sort_by(&:b))
      expect(archive.parts.map(&:class).uniq).to eq([Canon::Package::Part])
    end
  end

  describe "semantic part comparison" do
    let(:base) { PackageFixtures.ooxml }
    let(:docx_part) { "word/document.xml" }

    it "reports identical packages as equivalent" do
      result = Canon::Package.diff(base, PackageFixtures.ooxml)
      expect(result).to be_equivalent
      expect(result.parts_added).to eq(0)
      expect(result.parts_removed).to eq(0)
      expect(result.parts_changed).to eq(0)
      expect(result.changes).to be_empty
      expect(result.details).to eq([])
    end

    it "reports a changed XML part with a structured semantic diff" do
      changed = PackageFixtures.ooxml(
        overrides: {
          docx_part => PackageFixtures::OOXML_DOCUMENT
            .sub("Hello world", "Hello there"),
        },
      )
      result = Canon::Package.diff(base, changed)
      expect(result.equivalent?).to be(false)
      expect(result.parts_changed).to eq(1)
      expect(result.parts_added).to eq(0)
      expect(result.parts_removed).to eq(0)
      change = result.changed_parts.first
      expect(change.path).to eq(docx_part)
      expect(change.kind).to eq(:changed)
      expect(change.format).to eq(:xml)
      expect(change.content_type).to eq(
        "application/vnd.openxmlformats-officedocument." \
        "wordprocessingml.document.main+xml",
      )
      expect(change.digest_a).not_to eq(change.digest_b)
      expect(change.size_a).to eq(PackageFixtures::OOXML_DOCUMENT.bytesize)
      expect(change.semantic).to be_a(Canon::Comparison::ComparisonResult)
      expect(change.equivalent?).to be(false)
      expect(change.differences).not_to be_empty
      expect(change.differences.map(&:dimension)).to include(:text_content)
    end

    it "does not report a reformat-only XML part as changed" do
      pretty = Canon.format_xml(PackageFixtures::OOXML_DOCUMENT)
      reformatted = PackageFixtures.ooxml(overrides: { docx_part => pretty })
      result = Canon::Package.diff(base, reformatted)
      expect(result).to be_equivalent
      expect(result.parts_changed).to eq(0)
      expect(result.changes).to be_empty
    end

    it "reports added parts" do
      changed = PackageFixtures.ooxml(
        extra: [{ name: "word/theme.xml", data: "<theme/>" }],
      )
      result = Canon::Package.diff(base, changed)
      expect(result.equivalent?).to be(false)
      expect(result.parts_added).to eq(1)
      expect(result.parts_removed).to eq(0)
      expect(result.parts_changed).to eq(0)
      added = result.added_parts.first
      expect(added.path).to eq("word/theme.xml")
      expect(added.kind).to eq(:added)
      expect(added.format).to eq(:xml)
      expect(added.digest_a).to be_nil
      expect(added.digest_b).not_to be_nil
      expect(added.size_a).to be_nil
      expect(added.size_b).to eq("<theme/>".bytesize)
      expect(added.equivalent?).to be(false)
      expect(added.semantic).to be_nil
    end

    it "reports removed parts" do
      changed = PackageFixtures.ooxml(drop: ["word/styles.xml"])
      result = Canon::Package.diff(base, changed)
      expect(result.equivalent?).to be(false)
      expect(result.parts_added).to eq(0)
      expect(result.parts_removed).to eq(1)
      expect(result.parts_changed).to eq(0)
      removed = result.removed_parts.first
      expect(removed.path).to eq("word/styles.xml")
      expect(removed.kind).to eq(:removed)
      expect(removed.digest_b).to be_nil
      expect(removed.digest_a).not_to be_nil
      expect(removed.equivalent?).to be(false)
    end

    it "reports a changed binary part by digest without a semantic diff" do
      changed = PackageFixtures.ooxml(
        overrides: { "word/media/image1.png" => "\x00\x01\x02\x03".b },
      )
      result = Canon::Package.diff(base, changed)
      change = result.changed_parts.first
      expect(change.path).to eq("word/media/image1.png")
      expect(change.format).to eq(:raw)
      expect(change.content_type).to eq("image/png")
      expect(change.digest_a).not_to eq(change.digest_b)
      expect(change.semantic).to be_nil
      expect(change.differences).to eq([])
      expect(change.equivalent?).to be(false)
    end

    it "compares EPUB XHTML parts on the HTML lane" do
      changed = PackageFixtures.epub(
        overrides: {
          "OEBPS/chapter1.xhtml" => PackageFixtures::EPUB_CHAPTER1
            .sub("Hello EPUB", "Hello World"),
        },
      )
      result = Canon::Package.diff(PackageFixtures.epub, changed)
      expect(result.parts_changed).to eq(1)
      change = result.changed_parts.first
      expect(change.path).to eq("OEBPS/chapter1.xhtml")
      expect(change.format).to eq(:html)
      expect(change.content_type).to eq("application/xhtml+xml")
      expect(change.semantic).to be_a(Canon::Comparison::ComparisonResult)
      expect(change.semantic.equivalent?).to be(false)
      expect(change.differences).not_to be_empty
    end

    it "compares ODF XML parts on the XML lane" do
      changed = PackageFixtures.odf(
        overrides: {
          "content.xml" => PackageFixtures::ODF_CONTENT
            .sub("Hello ODF", "Hello ODT"),
        },
      )
      result = Canon::Package.diff(PackageFixtures.odf, changed)
      change = result.changed_parts.first
      expect(change.path).to eq("content.xml")
      expect(change.format).to eq(:xml)
      expect(change.differences).not_to be_empty
    end

    it "orders changes deterministically and returns value-equal results" do
      changed = PackageFixtures.ooxml(
        drop: ["word/styles.xml"],
        extra: [
          { name: "word/theme.xml", data: "<theme/>" },
          { name: "docProps/extra.xml", data: "<extra/>" },
        ],
        overrides: {
          docx_part => PackageFixtures::OOXML_DOCUMENT
            .sub("Hello world", "Hello there"),
          "word/media/image1.png" => "\x09\x08\x07".b,
        },
      )
      first = Canon::Package.diff(base, changed)
      second = Canon::Package.diff(base, changed)
      expect(first).to eq(second)
      expect(first.changes.map(&:path))
        .to eq(first.changes.map(&:path).sort_by(&:b))
      expect(first.added_parts.map(&:path)).to eq(
        ["docProps/extra.xml", "word/theme.xml"],
      )
      expect(first.changed_parts.map(&:path)).to eq(
        ["word/document.xml", "word/media/image1.png"],
      )
      expect(first.changes.size).to eq(5)
    end

    it "can skip semantic comparison" do
      changed = PackageFixtures.ooxml(
        overrides: {
          docx_part => PackageFixtures::OOXML_DOCUMENT
            .sub("Hello world", "Hello there"),
        },
      )
      result = Canon::Package.diff(base, changed, semantic: false)
      change = result.changed_parts.first
      expect(change.semantic).to be_nil
      expect(change.differences).to eq([])
      expect(change.equivalent?).to be(false)
    end

    it "applies ignore globs to comparison too" do
      changed = PackageFixtures.ooxml(
        overrides: {
          "docProps/core.xml" => PackageFixtures::OOXML_CORE
            .sub("Sample", "Other"),
        },
      )
      expect(Canon::Package.diff(base, changed)).not_to be_equivalent
      ignored = Canon::Package.diff(base, changed, ignore: ["docProps/*"])
      expect(ignored).to be_equivalent
    end

    it "rejects comparing packages of different families" do
      expect do
        Canon::Package.diff(PackageFixtures.ooxml, PackageFixtures.odf)
      end.to raise_error(Canon::CompareFormatMismatchError,
                         /ooxml vs odf/)
    end

    it "supports archive-level equivalence and diff" do
      first = Canon::Package.open(base)
      second = Canon::Package.open(base)
      expect(first.equivalent?(second)).to be(true)
      expect(first.diff(second)).to be_equivalent
    end
  end

  describe "ZIP error handling" do
    it "raises MalformedPackageError for bad signatures and CRC" do
      bad_central = PackageFixtures.ooxml.dup
      central = bad_central.index("PK\x01\x02".b)
      bad_central.setbyte(central, 0)
      expect { Canon::Package.open(bad_central) }
        .to raise_error(Canon::Package::MalformedPackageError,
                        /central directory/)

      bad_local = PackageFixtures.ooxml.dup
      local = bad_local.index("PK\x03\x04".b)
      bad_local.setbyte(local, 0)
      expect { Canon::Package.digest(bad_local) }
        .to raise_error(Canon::Package::MalformedPackageError,
                        /local header/)

      bad_crc = ZipBuilder.build(
        PackageFixtures.ooxml_entries.map do |entry|
          entry[:name] == "word/document.xml" ? entry.merge(crc: 1) : entry
        end,
      )
      expect { Canon::Package.digest(bad_crc) }
        .to raise_error(Canon::Package::MalformedPackageError, /CRC32/)
    end

    it "raises MalformedPackageError for size and deflate corruption" do
      short_declared = ZipBuilder.build(
        PackageFixtures.ooxml_entries.map do |entry|
          if entry[:name] == "word/document.xml"
            entry.merge(
              uncompressed_size: 5,
            )
          else
            entry
          end
        end,
      )
      expect { Canon::Package.digest(short_declared) }
        .to raise_error(Canon::Package::MalformedPackageError,
                        /inflated size exceeds declared size/)

      corrupt_deflate = ZipBuilder.build(
        PackageFixtures.ooxml_entries.map do |entry|
          if entry[:name] == "word/document.xml"
            entry.merge(compressed_data: "\xFF\xFF\xFF".b,
                        compressed_size: 3)
          else
            entry
          end
        end,
      )
      expect { Canon::Package.digest(corrupt_deflate) }
        .to raise_error(Canon::Package::MalformedPackageError,
                        /invalid deflate/)

      stored_mismatch = ZipBuilder.build(
        [{ name: "a.txt", data: "abc", compress: false,
           compressed_size: 2 }],
      )
      expect { Canon::Package.open(stored_mismatch) }
        .to raise_error(Canon::Package::MalformedPackageError,
                        /stored entry size mismatch/)
    end

    it "raises MalformedPackageError for a local header name mismatch" do
      bytes = PackageFixtures.ooxml.dup
      local = bytes.index("word/document.xml".b)
      bytes.setbyte(local, "x".ord)
      expect { Canon::Package.digest(bytes) }
        .to raise_error(Canon::Package::MalformedPackageError,
                        /local header name mismatch/)
    end

    it "raises UnsupportedZipFeatureError for unsupported ZIP features" do
      encrypted = ZipBuilder.build(
        PackageFixtures.ooxml_entries.map do |entry|
          if entry[:name] == "word/document.xml"
            entry.merge(
              flags: 0x0801,
            )
          else
            entry
          end
        end,
      )
      expect { Canon::Package.open(encrypted) }
        .to raise_error(Canon::Package::UnsupportedZipFeatureError,
                        /encrypted/)

      method12 = ZipBuilder.build(
        PackageFixtures.ooxml_entries +
        [{ name: "word/blob.bin", data: "data", method: 12 }],
      )
      expect { Canon::Package.open(method12) }
        .to raise_error(Canon::Package::UnsupportedZipFeatureError,
                        /compression method 12/)

      invalid_name = ZipBuilder.build(
        PackageFixtures.ooxml_entries.map do |entry|
          if entry[:name] == "word/document.xml"
            entry.merge(
              name: "word/\xFF.xml".b, flags: 0x0800,
            )
          else
            entry
          end
        end,
      )
      expect { Canon::Package.open(invalid_name) }
        .to raise_error(Canon::Package::UnsupportedZipFeatureError,
                        /UTF-8/)

      multi_disk = PackageFixtures.ooxml.dup
      eocd = multi_disk.rindex("PK\x05\x06".b)
      multi_disk.setbyte(eocd + 4, 1)
      expect { Canon::Package.open(multi_disk) }
        .to raise_error(Canon::Package::UnsupportedZipFeatureError,
                        /multi-disk/)
    end

    it "decodes legacy CP437 entry names" do
      bytes = ZipBuilder.build(
        PackageFixtures.ooxml_entries +
        [{ name: "word/caf\x82.xml".b, data: "<x/>", flags: 0 }],
      )
      names = Canon::Package.parts(bytes).map(&:path)
      expect(names).to include("word/café.xml")
    end

    it "rejects zip-slip-shaped and duplicate entry paths" do
      unsafe = ["../evil.xml", "/abs.xml", "a\\b.xml", "a/../b.xml",
                "a//b.xml", "a/./b.xml", "C:evil.xml"]
      unsafe.each do |name|
        bytes = ZipBuilder.build(
          PackageFixtures.ooxml_entries + [{ name: name, data: "<x/>" }],
        )
        expect { Canon::Package.open(bytes) }
          .to raise_error(Canon::Package::UnsafeEntryError),
              "expected #{name.inspect} to be rejected"
      end
      duplicate = ZipBuilder.build(
        PackageFixtures.ooxml_entries +
        [{ name: "word/document.xml", data: "<x/>" }],
      )
      expect { Canon::Package.open(duplicate) }
        .to raise_error(Canon::Package::UnsafeEntryError, /duplicate/)
    end
  end

  describe "zip-bomb and size limits" do
    it "caps the part count" do
      expect(Canon::Package::MAX_PART_COUNT).to eq(10_000)
      expect do
        Canon::Package.open(PackageFixtures.ooxml,
                            max_part_count: 3)
      end
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:package_part_count)
          expect(error.actual).to eq(7)
          expect(error.limit).to eq(3)
        }
    end

    it "caps the part count at the default limit" do
      bytes = PackageFixtures.ooxml.dup
      eocd = bytes.rindex("PK\x05\x06".b)
      [Canon::Package::MAX_PART_COUNT + 1].pack("v").bytes.each_with_index do |b, i|
        bytes.setbyte(eocd + 8 + i, b)
        bytes.setbyte(eocd + 10 + i, b)
      end
      expect { Canon::Package.open(bytes) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:package_part_count)
          expect(error.actual).to eq(10_001)
          expect(error.limit).to eq(10_000)
        }
    end

    it "caps the total uncompressed size" do
      expect(Canon::Package::MAX_UNCOMPRESSED_SIZE)
        .to eq(64 * 1024 * 1024)
      expect do
        Canon::Package.open(PackageFixtures.ooxml,
                            max_uncompressed_size: 100)
      end
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:package_uncompressed_size)
        }
      huge = ZipBuilder.build(
        PackageFixtures.ooxml_entries + [{
          name: "word/huge.bin", data: "x", compress: false,
          uncompressed_size: 100_000_000, compressed_size: 100_000_000
        }],
      )
      expect { Canon::Package.open(huge) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:package_uncompressed_size)
        }
    end

    it "caps the compression ratio and allows an explicit override" do
      expect(Canon::Package::MAX_COMPRESSION_RATIO).to eq(200)
      bomb = PackageFixtures.ooxml(
        extra: [{ name: "word/bomb.xml", data: "A" * 1_000_000 }],
      )
      expect { Canon::Package.digest(bomb) }
        .to raise_error(Canon::SizeLimitExceededError) { |error|
          expect(error.limit_type).to eq(:package_compression_ratio)
        }
      expect(Canon::Package.digest(bomb, max_compression_ratio: 10_000))
        .to be_a(String)
    end

    it "does not apply the ratio limit below MIN_RATIO_CHECK_SIZE" do
      expect(Canon::Package::MIN_RATIO_CHECK_SIZE).to eq(4096)
      small = PackageFixtures.ooxml(
        extra: [{ name: "word/small.xml", data: "A" * 100 }],
      )
      expect(Canon::Package.digest(small, max_compression_ratio: 1))
        .to be_a(String)
    end
  end

  describe "top-level wrappers and error hierarchy" do
    it "exposes package_digest, package_equivalent? and package_diff" do
      expect(Canon.package_digest(PackageFixtures.ooxml))
        .to eq(Canon::Package.digest(PackageFixtures.ooxml))
      manifest = Canon.package_digest(PackageFixtures.ooxml, manifest: true)
      expect(manifest[:format]).to eq(:ooxml)
      expect(Canon.package_equivalent?(PackageFixtures.ooxml,
                                       PackageFixtures.ooxml))
        .to be(true)
      result = Canon.package_diff(PackageFixtures.ooxml,
                                  PackageFixtures.ooxml)
      expect(result).to be_equivalent
      expect(result).to be_a(Canon::Package::DiffResult)
    end

    it "keeps the error hierarchy under Canon::Error" do
      expect(Canon::PackageError).to be < Canon::Error
      expect([
               Canon::Package::UnsupportedPackageError,
               Canon::Package::MalformedPackageError,
               Canon::Package::UnsupportedZipFeatureError,
               Canon::Package::UnsafeEntryError,
               Canon::Package::PartParseError,
             ]).to all(be < Canon::PackageError)
    end
  end
end
