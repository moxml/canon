# frozen_string_literal: true

require "spec_helper"
require "openssl"
require "tmpdir"
require "fileutils"

RSpec.describe Canon::Profiles::Einvoice::Batch do
  let(:einvoice) { Canon::Profiles::Einvoice }
  let(:fixture_dir) { File.expand_path("../../../fixtures/einvoice", __dir__) }

  def fixture_path(name)
    File.join(fixture_dir, name)
  end

  def copy_fixture(dir, fixture, relative)
    target = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(target))
    FileUtils.cp(fixture_path(fixture), target)
    target
  end

  it "digests a directory of invoice XML files deterministically" do
    Dir.mktmpdir do |dir|
      copy_fixture(dir, "ubl-invoice.xml", "b.xml")
      copy_fixture(dir, "ubl-invoice-reformatted.xml", "a.xml")
      copy_fixture(dir, "cii-invoice.xml", "sub/c.xml")
      copy_fixture(dir, "cii-facturx.xml", "sub/facturx.xml")
      File.write(File.join(dir, "notes.txt"), "not an invoice")
      File.write(File.join(dir, "invoice.pdf"), "%PDF-1.4 synthetic")

      manifest = described_class.digest(dir, manifest: true)
      expect(manifest.keys).to eq(%i[digest algorithm files])
      expect(manifest[:algorithm]).to eq("sha256")
      expect(manifest[:files].map { |file| file[:path] }).to eq(
        %w[a.xml b.xml sub/c.xml sub/facturx.xml],
      )
      expect(manifest[:files].map { |file| file[:profile] }).to eq(
        %i[ubl_invoice ubl_invoice cii cii],
      )
      expect(manifest[:files].first[:digest])
        .to eq(einvoice.digest(File.read(fixture_path("ubl-invoice.xml"))))
      expect(manifest[:files][0][:digest])
        .to eq(manifest[:files][1][:digest])
      expect(manifest[:files][2][:digest])
        .to eq(einvoice.digest(File.read(fixture_path("cii-invoice.xml"))))

      triples = manifest[:files].map do |file|
        [file[:path], file[:profile].to_s, file[:digest]]
      end
      expected = OpenSSL::Digest::SHA256.hexdigest(
        Canon::Json::JCS.serialize(triples),
      )
      expect(manifest[:digest]).to eq(expected)
      expect(described_class.digest(dir)).to eq(expected)
      expect(einvoice.digest_tree(dir)).to eq(expected)
    end
  end

  it "is independent of file creation order" do
    Dir.mktmpdir do |first|
      Dir.mktmpdir do |second|
        copy_fixture(first, "ubl-invoice.xml", "a.xml")
        copy_fixture(first, "cii-invoice.xml", "sub/b.xml")
        copy_fixture(second, "cii-invoice.xml", "sub/b.xml")
        copy_fixture(second, "ubl-invoice.xml", "a.xml")
        expect(described_class.digest(first))
          .to eq(described_class.digest(second))
      end
    end
  end

  it "honors explicit profiles and reports profile mismatches" do
    Dir.mktmpdir do |dir|
      copy_fixture(dir, "ubl-invoice.xml", "a.xml")
      manifest = described_class.digest(dir, profile: :ubl_invoice,
                                             manifest: true)
      expect(manifest[:files].map { |file| file[:path] }).to eq(["a.xml"])
      expect do
        described_class.digest(dir, profile: :cii)
      end.to raise_error(
        Canon::Profiles::Einvoice::BatchError, %r{\Aa\.xml: }
      )
    end
    Dir.mktmpdir do |dir|
      copy_fixture(dir, "cii-invoice.xml", "c.xml")
      expect(described_class.digest(dir, profile: :facturx,
                                         manifest: true)[:files]
               .first[:profile]).to eq(:cii)
      expect do
        described_class.digest(dir, profile: :unknown)
      end.to raise_error(
        Canon::Profiles::Einvoice::UnsupportedProfileError,
      )
    end
  end

  it "honors ignore patterns and hidden files" do
    Dir.mktmpdir do |dir|
      copy_fixture(dir, "ubl-invoice.xml", "keep.xml")
      copy_fixture(dir, "ubl-invoice.xml", "skip.xml")
      copy_fixture(dir, "ubl-invoice.xml", "sub/keep.xml")
      copy_fixture(dir, "ubl-invoice.xml", "sub/skip.xml")
      copy_fixture(dir, "ubl-invoice.xml", ".hidden.xml")

      expect(described_class.digest(dir, ignore: ["skip.xml"],
                                         manifest: true)[:files]
               .map { |file| file[:path] }).to eq(
                 [".hidden.xml", "keep.xml", "sub/keep.xml"],
               )
      expect(described_class.digest(dir, ignore: ["sub"],
                                         manifest: true)[:files]
               .map { |file| file[:path] }).to eq(
                 [".hidden.xml", "keep.xml", "skip.xml"],
               )
      expect(described_class.digest(dir, ignore: ["sub/skip.xml"],
                                         manifest: true)[:files]
               .map { |file| file[:path] }).to eq(
                 [".hidden.xml", "keep.xml", "skip.xml", "sub/keep.xml"],
               )
      expect(described_class.digest(dir, ignore: ["*.xml"]))
        .to eq(OpenSSL::Digest::SHA256.hexdigest("[]"))
    end
  end

  it "skips symlinks without following them" do
    Dir.mktmpdir do |dir|
      copy_fixture(dir, "ubl-invoice.xml", "real.xml")
      begin
        File.symlink(File.join(dir, "real.xml"), File.join(dir, "link.xml"))
      rescue NotImplementedError, Errno::EPERM, Errno::EACCES
        skip "symlinks are not supported on this platform"
      end
      manifest = described_class.digest(dir, manifest: true)
      expect(manifest[:files].map { |file| file[:path] }).to eq(["real.xml"])
    end
  end

  it "supports other algorithms and rejects unknown ones" do
    Dir.mktmpdir do |dir|
      copy_fixture(dir, "ubl-invoice.xml", "a.xml")
      manifest = described_class.digest(dir, algorithm: "sha512",
                                             manifest: true)
      expect(manifest[:algorithm]).to eq("sha512")
      expect(manifest[:files].first[:digest])
        .to eq(einvoice.digest(File.read(fixture_path("ubl-invoice.xml")),
                               algorithm: "sha512"))
      expect(manifest[:digest]).to match(/\A[0-9a-f]{128}\z/)
      expect { described_class.digest(dir, algorithm: "nope") }
        .to raise_error(Canon::Error, /Unsupported digest algorithm/)
    end
  end

  it "handles empty directories and invalid roots" do
    Dir.mktmpdir do |dir|
      expect(described_class.digest(dir, manifest: true)).to eq(
        digest: OpenSSL::Digest::SHA256.hexdigest("[]"),
        algorithm: "sha256",
        files: [],
      )
    end
    Dir.mktmpdir do |dir|
      file = copy_fixture(dir, "ubl-invoice.xml", "a.xml")
      expect { described_class.digest(file) }
        .to raise_error(Canon::Profiles::Einvoice::BatchError,
                        /Not a directory/)
    end
    expect { described_class.digest("/nonexistent/canon-invoice-batch") }
      .to raise_error(Canon::Profiles::Einvoice::BatchError,
                      /Directory not found/)
  end

  it "wraps malformed and non-invoice XML with the relative path" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "sub"))
      File.write(File.join(dir, "sub", "bad.xml"), "<Invoice><a></Invoice>")
      expect { described_class.digest(dir) }
        .to raise_error(Canon::Profiles::Einvoice::BatchError) do |error|
          expect(error.message).to start_with("sub/bad.xml: ")
          expect(error.message).to include("XML Validation Error")
        end
      File.write(File.join(dir, "sub", "bad.xml"), "<root/>")
      expect { described_class.digest(dir) }
        .to raise_error(Canon::Profiles::Einvoice::BatchError,
                        %r{\Asub/bad\.xml: Not a UBL})
    end
  end
end
