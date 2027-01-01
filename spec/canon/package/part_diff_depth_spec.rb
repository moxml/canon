# frozen_string_literal: true

require "spec_helper"
require "openssl"
require "support/package_fixtures"

RSpec.describe "Canon::Package part-diff depth (moxml/canon#536)" do
  def rel_ns
    "http://schemas.openxmlformats.org/package/2006/relationships"
  end

  def ct_ns
    "http://schemas.openxmlformats.org/package/2006/content-types"
  end

  def office_rel
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
  end

  def relationship(id, type, target, target_mode = nil)
    mode = target_mode ? %( TargetMode="#{target_mode}") : ""
    %(<Relationship Id="#{id}" Type="#{office_rel}#{type}" Target="#{target}"#{mode}/>)
  end

  def relationships_doc(*entries)
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <Relationships xmlns="#{rel_ns}">#{entries.join}</Relationships>
    XML
  end

  def default_ct(extension, content_type)
    %(<Default Extension="#{extension}" ContentType="#{content_type}"/>)
  end

  def override_ct(part_name, content_type)
    %(<Override PartName="#{part_name}" ContentType="#{content_type}"/>)
  end

  def content_types_doc(*entries)
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <Types xmlns="#{ct_ns}">#{entries.join}</Types>
    XML
  end

  def base_rels
    relationships_doc(
      relationship("rId1", "styles", "styles.xml"),
      relationship("rId2", "hyperlink", "https://old.example", "External"),
      relationship("rId4", "settings", "settings.xml"),
    )
  end

  def variant_rels
    relationships_doc(
      relationship("rId1", "styles", "styles-v2.xml"),
      relationship("rId2", "hyperlink", "https://new.example", "External"),
      relationship("rId3", "image", "media/image1.png"),
    )
  end

  def base_content_types
    content_types_doc(
      default_ct("xml", "application/xml"),
      default_ct("png", "image/png"),
      override_ct("/word/document.xml",
                  "application/vnd.openxmlformats-officedocument." \
                  "wordprocessingml.document.main+xml"),
      override_ct("/word/styles.xml",
                  "application/vnd.openxmlformats-officedocument." \
                  "wordprocessingml.styles+xml"),
      override_ct("/docProps/core.xml",
                  "application/vnd.openxmlformats-package." \
                  "core-properties+xml"),
    )
  end

  def variant_content_types
    content_types_doc(
      default_ct("xml", "application/xml"),
      default_ct("ttf", "application/x-font-ttf"),
      override_ct("/word/document.xml",
                  "application/vnd.openxmlformats-officedocument." \
                  "wordprocessingml.document.main+xml"),
      override_ct("/word/styles.xml",
                  "application/vnd.openxmlformats-officedocument." \
                  "wordprocessingml.styles+xml-v2"),
      override_ct("/docProps/core.xml",
                  "application/vnd.openxmlformats-package." \
                  "core-properties+xml"),
      override_ct("/word/fonts/font1.ttf", "application/x-font-ttf"),
    )
  end

  def base_extra
    [
      { name: "word/fonts/font1.ttf", data: "FONT-ONE".b },
      { name: "word/fonts/font2.ttf", data: "FONT-TWO".b },
      { name: "word/embeddings/oleObject1.bin", data: "OLE-ONE".b },
      { name: "word/embeddings/oleObject2.bin", data: "OLE-TWO".b },
    ]
  end

  def base_package
    @base_package ||= PackageFixtures.build(
      PackageFixtures.ooxml_entries + base_extra,
      overrides: {
        "word/_rels/document.xml.rels" => base_rels,
        "[Content_Types].xml" => base_content_types,
      },
    )
  end

  def variant_package
    @variant_package ||= PackageFixtures.build(
      PackageFixtures.ooxml_entries + base_extra,
      overrides: {
        "word/_rels/document.xml.rels" => variant_rels,
        "[Content_Types].xml" => variant_content_types,
        "word/document.xml" =>
          PackageFixtures::OOXML_DOCUMENT.sub("Hello world",
                                              "Hello changed"),
        "word/styles.xml" =>
          PackageFixtures::OOXML_STYLES.sub('w:styleId="Normal"',
                                            'w:styleId="Normal2"'),
        "docProps/core.xml" =>
          PackageFixtures::OOXML_CORE.sub("<dc:title>Sample</dc:title>",
                                          "<dc:title>Changed</dc:title>"),
        "word/media/image1.png" => "\x89PNG\r\n\x1A\nchanged".b,
        "word/fonts/font1.ttf" => "FONT-ONE-V2".b,
        "word/embeddings/oleObject1.bin" => "OLE-ONE-V2".b,
      },
      drop: ["word/fonts/font2.ttf", "word/embeddings/oleObject2.bin"],
      extra: [
        { name: "word/media/image2.png", data: "IMG-TWO".b },
        { name: "word/fonts/font3.ttf", data: "FONT-THREE".b },
        { name: "word/embeddings/oleObject3.bin", data: "OLE-THREE".b },
        { name: "custom/blob.dat", data: "OTHER".b },
      ],
    )
  end

  def diff
    @diff ||= Canon::Package.diff(base_package, variant_package)
  end

  describe "family classification" do
    it "classifies content types, relationships and raw part families" do
      families = Canon::Package::PartFamilies
      expect(families.family_for("[Content_Types].xml"))
        .to eq(:content_types)
      expect(families.family_for("word/_rels/document.xml.rels"))
        .to eq(:relationships)
      expect(families.family_for("word/media/image1.png")).to eq(:media)
      expect(families.family_for("word/fonts/font1.ttf")).to eq(:font)
      expect(families.family_for("word/embeddings/oleObject1.bin"))
        .to eq(:embedded)
      expect(families.family_for("word/document.xml")).to eq(:document)
      expect(families.family_for("word/styles.xml")).to eq(:styles)
      expect(families.family_for("docProps/core.xml")).to eq(:metadata)
      expect(families.family_for("custom/blob.dat")).to eq(:other)
      expect(families.family_for("Pictures/photo.jpg")).to eq(:media)
      expect(families.family_for("mystery.dat", "image/png")).to eq(:media)
      expect(families.family_for("mystery.dat", "font/ttf")).to eq(:font)
      expect(families.family_for("mystery.dat", "application/oleobject"))
        .to eq(:embedded)
      expect(families.family_for("mystery.dat", "application/octet-stream"))
        .to eq(:other)
      expect(families::FAMILIES).to contain_exactly(
        :content_types, :relationships, :media, :font, :embedded,
        :document, :styles, :metadata, :other
      )
    end
  end

  describe "relationships" do
    it "diffs relationship entries and fields with stable paths and digests" do
      change = diff.changed_parts.find do |part|
        part.path == "word/_rels/document.xml.rels"
      end
      expect(change.family).to eq(:relationships)
      expect(change.details.map(&:to_h)).to eq(
        [
          detail(
            "word/_rels/document.xml.rels#/Relationship[@Id='rId1']/target",
            :changed, field: :target, before: "styles.xml",
                      after: "styles-v2.xml"
          ),
          detail(
            "word/_rels/document.xml.rels#/Relationship[@Id='rId2']/target",
            :changed, field: :target, before: "https://old.example",
                      after: "https://new.example"
          ),
          detail(
            "word/_rels/document.xml.rels#/Relationship[@Id='rId3']",
            :added, after: {
              id: "rId3", type: "#{office_rel}image",
              target: "media/image1.png", target_mode: nil
            }
          ),
          detail(
            "word/_rels/document.xml.rels#/Relationship[@Id='rId4']",
            :removed, before: {
              id: "rId4", type: "#{office_rel}settings",
              target: "settings.xml", target_mode: nil
            }
          ),
        ],
      )
    end

    it "assigns stable digests to relationship details" do
      change = diff.changed_parts.find do |part|
        part.path == "word/_rels/document.xml.rels"
      end
      target = change.details.first
      expect(target.digest_a).to eq(
        OpenSSL::Digest::SHA256.hexdigest(
          Canon::Json::JCS.serialize("styles.xml"),
        ),
      )
      expect(target.digest_b).to eq(
        OpenSSL::Digest::SHA256.hexdigest(
          Canon::Json::JCS.serialize("styles-v2.xml"),
        ),
      )
      added = change.details[2]
      expect(added.digest_a).to be_nil
      expect(added.digest_b).to match(/\A[0-9a-f]{64}\z/)
      removed = change.details[3]
      expect(removed.digest_a).to match(/\A[0-9a-f]{64}\z/)
      expect(removed.digest_b).to be_nil
    end
  end

  describe "content types" do
    it "diffs Default and Override entries and ContentType fields" do
      change = diff.changed_parts.find { |part| part.path == "[Content_Types].xml" }
      expect(change.family).to eq(:content_types)
      expect(change.details.map(&:to_h)).to eq(
        [
          detail(
            "[Content_Types].xml#/Default[@Extension='png']", :removed,
            before: { extension: "png", content_type: "image/png" }
          ),
          detail(
            "[Content_Types].xml#/Default[@Extension='ttf']", :added,
            after: {
              extension: "ttf", content_type: "application/x-font-ttf"
            }
          ),
          detail(
            "[Content_Types].xml#/Override" \
            "[@PartName='/word/fonts/font1.ttf']",
            :added,
            after: {
              part_name: "/word/fonts/font1.ttf",
              content_type: "application/x-font-ttf",
            },
          ),
          detail(
            "[Content_Types].xml#/Override" \
            "[@PartName='/word/styles.xml']/content_type",
            :changed, field: :content_type,
                      before: "application/vnd.openxmlformats-officedocument." \
                              "wordprocessingml.styles+xml",
                      after: "application/vnd.openxmlformats-officedocument." \
                             "wordprocessingml.styles+xml-v2"
          ),
        ],
      )
      expect(change.details.filter_map(&:digest_a))
        .to all(match(/\A[0-9a-f]{64}\z/))
      expect(change.details.filter_map(&:digest_b))
        .to all(match(/\A[0-9a-f]{64}\z/))
    end
  end

  describe "media, fonts and embedded parts" do
    it "reports stable paths, sizes and digests for raw family parts" do
      changed_media = change_for("word/media/image1.png")
      expect(changed_media.family).to eq(:media)
      expect(changed_media.details.length).to eq(1)
      media_detail = changed_media.details.first
      expect(media_detail.path).to eq("word/media/image1.png")
      expect(media_detail.kind).to eq(:changed)
      expect(media_detail.before).to eq(
        size: changed_media.size_a, digest: changed_media.digest_a,
      )
      expect(media_detail.after).to eq(
        size: changed_media.size_b, digest: changed_media.digest_b,
      )
      expect(media_detail.digest_a).to eq(changed_media.digest_a)
      expect(media_detail.digest_b).to eq(changed_media.digest_b)

      added_media = change_for("word/media/image2.png")
      expect(added_media.family).to eq(:media)
      expect(added_media.kind).to eq(:added)
      expect(added_media.details.first.to_h).to include(
        path: "word/media/image2.png", kind: :added, before: nil,
        digest_a: nil, digest_b: added_media.digest_b
      )
      expect(added_media.details.first.after).to eq(
        size: added_media.size_b, digest: added_media.digest_b,
      )
    end

    it "reports raw details for font and embedded parts" do
      expect(change_for("word/fonts/font1.ttf").family).to eq(:font)
      expect(change_for("word/fonts/font2.ttf").kind).to eq(:removed)
      expect(change_for("word/fonts/font2.ttf").details.first.kind)
        .to eq(:removed)
      expect(change_for("word/fonts/font3.ttf").details.first.kind)
        .to eq(:added)
      expect(change_for("word/embeddings/oleObject1.bin").family)
        .to eq(:embedded)
      expect(change_for("word/embeddings/oleObject1.bin").details.first.kind)
        .to eq(:changed)
      expect(change_for("word/embeddings/oleObject2.bin").details.first.kind)
        .to eq(:removed)
      expect(change_for("word/embeddings/oleObject3.bin").details.first.kind)
        .to eq(:added)
      expect(change_for("custom/blob.dat").family).to eq(:other)
      expect(change_for("custom/blob.dat").details).to eq([])
    end

    it "leaves document, styles and metadata details empty with semantics" do
      %w[word/document.xml word/styles.xml docProps/core.xml].each do |path|
        change = change_for(path)
        expect(change.details).to eq([])
        expect(change.semantic).not_to be_nil
      end
      expect(change_for("word/document.xml").family).to eq(:document)
      expect(change_for("word/styles.xml").family).to eq(:styles)
      expect(change_for("docProps/core.xml").family).to eq(:metadata)
    end
  end

  describe "report grouping and determinism" do
    it "groups changes by family across every part family" do
      expect(diff.by_family.keys.sort)
        .to eq(Canon::Package::PartFamilies::FAMILIES.sort)
      expect(diff.family_counts).to eq(
        content_types: { added: 0, removed: 0, changed: 1, total: 1 },
        relationships: { added: 0, removed: 0, changed: 1, total: 1 },
        media: { added: 1, removed: 0, changed: 1, total: 2 },
        font: { added: 1, removed: 1, changed: 1, total: 3 },
        embedded: { added: 1, removed: 1, changed: 1, total: 3 },
        document: { added: 0, removed: 0, changed: 1, total: 1 },
        styles: { added: 0, removed: 0, changed: 1, total: 1 },
        metadata: { added: 0, removed: 0, changed: 1, total: 1 },
        other: { added: 1, removed: 0, changed: 0, total: 1 },
      )
      expect(diff.by_family[:media].map(&:path))
        .to eq(["word/media/image1.png", "word/media/image2.png"])
    end

    it "is deterministic and value-equal across repeated diffs" do
      second = Canon::Package.diff(base_package, variant_package)
      expect(diff).to eq(second)
      expect(diff.hash).to eq(second.hash)
      expect(diff.changes.map(&:path))
        .to eq(diff.changes.map(&:path).sort_by(&:b))
      paths = diff.changes.map(&:path)
      expect(paths.length).to eq(14)
      change = change_for("word/_rels/document.xml.rels")
      expect(change.to_h).to include(
        path: "word/_rels/document.xml.rels",
        kind: :changed,
        family: :relationships,
      )
      expect(change.to_h[:details].length).to eq(4)
      details = change.details.map(&:to_h)
      expect(details[0]).to include(
        path: "word/_rels/document.xml.rels#/Relationship[@Id='rId1']/target",
        kind: :changed, field: :target
      )
    end
  end

  describe "refusals and value objects" do
    it "refuses malformed relationship and content-type parts" do
      bad_rels = PackageFixtures.build(
        PackageFixtures.ooxml_entries + [
          { name: "word/_rels/bad.rels", data: "<Relationships><<" },
        ],
      )
      expect { Canon::Package.diff(base_package, bad_rels) }
        .to raise_error(Canon::Package::PartParseError)
      dup_rels = relationships_doc(
        relationship("rId1", "styles", "styles.xml"),
        relationship("rId1", "settings", "settings.xml"),
      )
      duplicate = PackageFixtures.build(
        PackageFixtures.ooxml_entries + [
          { name: "word/_rels/dup.rels", data: dup_rels },
        ],
      )
      expect { Canon::Package.diff(base_package, duplicate) }
        .to raise_error(Canon::Package::PartParseError, /duplicate/)
    end

    it "validates PartDetail values" do
      expect { Canon::Package::PartDetail.new(path: "/x", kind: :bogus) }
        .to raise_error(ArgumentError, /kind/)
      first = Canon::Package::PartDetail.new(
        path: "word/media/a.png", kind: :added, after: { size: 1 },
        digest_b: "abc"
      )
      second = Canon::Package::PartDetail.new(
        path: "word/media/a.png", kind: :added, after: { size: 1 },
        digest_b: "abc"
      )
      expect(first).to eq(second)
      expect(first.hash).to eq(second.hash)
      expect(first.to_h).to include(
        path: "word/media/a.png", kind: :added, digest_b: "abc",
      )
    end
  end

  def change_for(path)
    diff.changed_parts.find { |part| part.path == path } ||
      diff.added_parts.find { |part| part.path == path } ||
      diff.removed_parts.find { |part| part.path == path }
  end

  def detail(path, kind, field: nil, before: nil, after: nil)
    {
      path: path, kind: kind, field: field, before: before, after: after,
      digest_a: digest_value(before), digest_b: digest_value(after)
    }
  end

  def digest_value(value)
    return nil if value.nil?

    json = Canon::Package::PartDetails.json_value(value)
    OpenSSL::Digest.new(Canon::Package::DEFAULT_ALGORITHM)
      .hexdigest(Canon::Json::JCS.serialize(json))
  end
end
