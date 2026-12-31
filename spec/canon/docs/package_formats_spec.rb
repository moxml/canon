# frozen_string_literal: true

require "spec_helper"
require "openssl"
require "support/zip_builder"
require "support/package_fixtures"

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
