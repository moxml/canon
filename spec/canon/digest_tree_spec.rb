# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "openssl"

RSpec.describe "Canon.digest_tree" do
  def write(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, content)
    path
  end

  it "hashes the sorted relative-path manifest with per-file canonical digests" do
    Dir.mktmpdir do |dir|
      write(dir, "b.json", '{"b":2,"a":1}')
      write(dir, "a.xml", '<r z="1" a="2"/>')
      write(dir, "sub/c.yaml", "b: 2\na: 1\n")
      write(dir, "note.txt", "raw bytes")

      manifest = Canon.digest_tree(dir, manifest: true)

      expect(manifest[:algorithm]).to eq("sha256")
      expect(manifest[:files].map { |file| file[:path] })
        .to eq(["a.xml", "b.json", "note.txt", "sub/c.yaml"])
      expect(manifest[:files].map { |file| file[:format] })
        .to eq(%i[xml json raw yaml])
      expect(manifest[:files][0][:digest])
        .to eq(Canon.digest('<r z="1" a="2"/>', :xml))
      expect(manifest[:files][1][:digest])
        .to eq(Canon.digest_json('{"b":2,"a":1}'))
      expect(manifest[:files][2][:digest])
        .to eq(OpenSSL::Digest.new("sha256").hexdigest("raw bytes"))
      expect(manifest[:files][3][:digest])
        .to eq(Canon.digest_yaml("b: 2\na: 1\n"))

      entries = manifest[:files].map do |file|
        [file[:path], file[:format].to_s, file[:digest]]
      end
      expected = OpenSSL::Digest.new("sha256")
        .hexdigest(Canon::Json::JCS.serialize(entries))
      expect(manifest[:digest]).to eq(expected)
      expect(Canon.digest_tree(dir)).to eq(manifest[:digest])
    end
  end

  it "is deterministic across creation order and trailing separators" do
    Dir.mktmpdir do |dir|
      write(dir, "dir/b.xml", "<b/>")
      write(dir, "a.xml", "<a/>")
      Dir.mktmpdir do |other|
        write(other, "a.xml", "<a/>")
        write(other, "dir/b.xml", "<b/>")
        digest = Canon.digest_tree(dir)
        expect(Canon.digest_tree(other)).to eq(digest)
        expect(Canon.digest_tree("#{dir}/")).to eq(digest)
        expect(Canon::Digest.digest_tree(dir)).to eq(digest)
      end
    end
  end

  it "uses '/' relative paths and byte-sorted manifest order" do
    Dir.mktmpdir do |dir|
      write(dir, "z/one.xml", "<x/>")
      write(dir, "a/two.xml", "<y/>")
      write(dir, "m.xml", "<z/>")
      manifest = Canon.digest_tree(dir, manifest: true)
      expect(manifest[:files].map { |file| file[:path] })
        .to eq(["a/two.xml", "m.xml", "z/one.xml"])
      expect(manifest[:files].map { |file| file[:path] })
        .to eq(manifest[:files].map { |file| file[:path] }.sort)
    end
  end

  it "leaves the digest unchanged for formatting-only canonical equivalents" do
    Dir.mktmpdir do |dir|
      write(dir, "a.json", '{"b":2,"a":1}')
      write(dir, "b.xml", '<r x="1" y="2"><a/></r>')
      write(dir, "c.yaml", "b: 2\na: 1\n")
      before = Canon.digest_tree(dir)

      write(dir, "a.json", "{\n  \"a\": 1,\n  \"b\": 2\n}\n")
      write(dir, "b.xml", "<r y='2' x='1'>\n  <a></a>\n</r>")
      write(dir, "c.yaml", "---\na: 1\nb: 2\n")
      expect(Canon.digest_tree(dir)).to eq(before)
    end
  end

  it "detects formats case-insensitively and hashes unknown extensions raw" do
    Dir.mktmpdir do |dir|
      write(dir, "A.XML", "<a/>")
      write(dir, "B.HTML", "<html><body><p>x</p></body></html>")
      write(dir, "c.htm", "<html><body><p>x</p></body></html>")
      write(dir, "D.JSON", '{"a":1}')
      write(dir, "E.YAML", "a: 1\n")
      write(dir, "f.yml", "a: 1\n")
      write(dir, "g.txt", "  raw  ")
      files = Canon.digest_tree(dir, manifest: true)[:files]
      expect(files.map { |file| [file[:path], file[:format]] }).to eq([
                                                                        ["A.XML", :xml],
                                                                        ["B.HTML", :html],
                                                                        ["D.JSON", :json],
                                                                        ["E.YAML", :yaml],
                                                                        ["c.htm", :html],
                                                                        ["f.yml", :yaml],
                                                                        ["g.txt", :raw],
                                                                      ])
      raw = files.find { |file| file[:path] == "g.txt" }
      expect(raw[:digest])
        .to eq(OpenSSL::Digest.new("sha256").hexdigest("  raw  "))
    end
  end

  it "forces an explicit format for every file, including raw" do
    Dir.mktmpdir do |dir|
      write(dir, "data", '{"b":2,"a":1}')
      write(dir, "other.dat", '{"a":1}')
      manifest = Canon.digest_tree(dir, format: :json, manifest: true)
      expect(manifest[:files].map { |file| file[:format] }).to eq(%i[json json])
      expect(manifest[:files][0][:digest])
        .to eq(Canon.digest_json('{"b":2,"a":1}'))
      expect(manifest[:files][1][:digest]).to eq(Canon.digest_json('{"a":1}'))

      raw = Canon.digest_tree(dir, format: :raw, manifest: true)
      expect(raw[:files].map { |file| file[:format] }).to eq(%i[raw raw])
      expect(raw[:files][0][:digest])
        .to eq(OpenSSL::Digest.new("sha256").hexdigest('{"b":2,"a":1}'))
    end
  end

  it "changes when content changes, is renamed, added or removed" do
    Dir.mktmpdir do |dir|
      write(dir, "a.json", '{"a":1}')
      write(dir, "b.xml", "<b/>")
      base = Canon.digest_tree(dir)

      write(dir, "a.json", '{"a":2}')
      expect(Canon.digest_tree(dir)).not_to eq(base)
      write(dir, "a.json", '{"a":1}')
      expect(Canon.digest_tree(dir)).to eq(base)

      File.rename(File.join(dir, "a.json"), File.join(dir, "renamed.json"))
      expect(Canon.digest_tree(dir)).not_to eq(base)
      File.rename(File.join(dir, "renamed.json"), File.join(dir, "a.json"))
      expect(Canon.digest_tree(dir)).to eq(base)

      write(dir, "c.txt", "extra")
      expect(Canon.digest_tree(dir)).not_to eq(base)
      File.delete(File.join(dir, "c.txt"))
      expect(Canon.digest_tree(dir)).to eq(base)

      File.delete(File.join(dir, "b.xml"))
      expect(Canon.digest_tree(dir)).not_to eq(base)
    end
  end

  it "excludes entries matching ignore globs" do
    Dir.mktmpdir do |dir|
      write(dir, "a.json", '{"a":1}')
      write(dir, "tmp1.tmp", "x")
      write(dir, "sub/tmp2.tmp", "y")
      write(dir, "sub/keep.xml", "<k/>")
      write(dir, "logs/a.log", "log")
      write(dir, "logs/b.log", "log2")

      clean = Canon.digest_tree(dir, ignore: ["*.tmp", "logs"])
      Dir.mktmpdir do |reference|
        write(reference, "a.json", '{"a":1}')
        write(reference, "sub/keep.xml", "<k/>")
        expect(clean).to eq(Canon.digest_tree(reference))
      end
      expect(Canon.digest_tree(dir, ignore: ["*.tmp", "logs/*"])).to eq(clean)
      expect(Canon.digest_tree(dir,
                               ignore: ["*.tmp", "sub/*.tmp", "logs/*"]))
        .to eq(clean)
      expect(Canon.digest_tree(dir)).not_to eq(clean)
    end
  end

  it "skips symlinks without following them out of the tree" do
    Dir.mktmpdir do |dir|
      external = Dir.mktmpdir
      begin
        write(dir, "a.xml", "<a/>")
        write(external, "outside.xml", "<outside/>")
        begin
          File.symlink(File.join(external, "outside.xml"),
                       File.join(dir, "link.xml"))
          File.symlink(File.join(dir, "a.xml"), File.join(dir, "alias.xml"))
          File.symlink(external, File.join(dir, "linkdir"))
        rescue NotImplementedError, Errno::EPERM
          skip "symlinks are not supported on this platform"
        end

        clean = Canon.digest_tree(dir)
        Dir.mktmpdir do |reference|
          write(reference, "a.xml", "<a/>")
          expect(clean).to eq(Canon.digest_tree(reference))
        end
        write(external, "outside.xml", "<changed/>")
        expect(Canon.digest_tree(dir)).to eq(clean)
        manifest = Canon.digest_tree(dir, manifest: true)
        expect(manifest[:files].map { |file| file[:path] }).to eq(["a.xml"])
      ensure
        FileUtils.rm_rf(external)
      end
    end
  end

  it "includes hidden files and lets ignore exclude them" do
    Dir.mktmpdir do |dir|
      write(dir, ".hidden.xml", "<h/>")
      write(dir, ".config/settings.json", '{"a":1}')
      base = Canon.digest_tree(dir)
      write(dir, ".hidden.xml", "<changed/>")
      expect(Canon.digest_tree(dir)).not_to eq(base)

      Dir.mktmpdir do |reference|
        write(reference, ".config/settings.json", '{"a":1}')
        expect(Canon.digest_tree(dir, ignore: [".hidden.xml"]))
          .to eq(Canon.digest_tree(reference))

        empty = Canon.digest_tree(reference, ignore: [".config"])
        expect(Canon.digest_tree(dir, ignore: [".hidden.xml", ".config"]))
          .to eq(empty)
      end
    end
  end

  it "ignores directories, empty directories and file modes" do
    skip "POSIX file modes" if Gem.win_platform?

    Dir.mktmpdir do |dir|
      path = write(dir, "a.xml", "<a/>")
      base = Canon.digest_tree(dir)
      FileUtils.mkdir_p(File.join(dir, "empty/nested"))
      expect(Canon.digest_tree(dir)).to eq(base)
      File.chmod(0o600, path)
      expect(Canon.digest_tree(dir)).to eq(base)
    end
  end

  it "gives empty trees one digest and an empty file manifest" do
    Dir.mktmpdir do |first|
      Dir.mktmpdir do |second|
        FileUtils.mkdir_p(File.join(first, "empty"))
        digest = Canon.digest_tree(first)
        expect(digest).to eq(Canon.digest_tree(second))
        expect(digest)
          .to eq(OpenSSL::Digest.new("sha256").hexdigest("[]"))
        manifest = Canon.digest_tree(first, manifest: true)
        expect(manifest[:files]).to eq([])
        expect(manifest[:digest]).to eq(digest)
      end
    end
  end

  it "supports alternate algorithms and reports them in the manifest" do
    Dir.mktmpdir do |dir|
      write(dir, "a.json", '{"a":1}')
      sha256 = Canon.digest_tree(dir)
      sha512 = Canon.digest_tree(dir, algorithm: "sha512")
      expect(sha512).not_to eq(sha256)
      manifest = Canon.digest_tree(dir, algorithm: :sha512, manifest: true)
      expect(manifest[:algorithm]).to eq("sha512")
      expect(manifest[:files][0][:digest])
        .to eq(Canon.digest_json('{"a":1}', algorithm: "sha512"))
      expect(manifest[:digest]).to eq(sha512)
    end
  end

  it "passes chunk and xml_profile through to the per-file digest lanes" do
    Dir.mktmpdir do |dir|
      write(dir, "a.json", '{"b":[1,2],"a":1}')
      write(dir, "b.xml", '<r a="1" b="2"/>')
      base = Canon.digest_tree(dir)
      expect(Canon.digest_tree(dir, chunk: 1)).to eq(base)
      expect { Canon.digest_tree(dir, xml_profile: :c14n11) }
        .to raise_error(Canon::Error, /xml_profile/)
    end
  end

  it "raises on unsupported formats, missing roots and non-directories" do
    Dir.mktmpdir do |dir|
      file = write(dir, "a.json", '{"a":1}')
      expect { Canon.digest_tree(dir, format: :nope) }
        .to raise_error(Canon::Error, /Unsupported format/)
      expect { Canon.digest_tree(File.join(dir, "missing")) }
        .to raise_error(Canon::Error, /Directory not found/)
      expect { Canon.digest_tree(file) }
        .to raise_error(Canon::Error, /Not a directory/)
    end
  end

  it "propagates validation errors from a malformed file" do
    Dir.mktmpdir do |dir|
      write(dir, "bad.json", "{")
      expect { Canon.digest_tree(dir) }
        .to raise_error(Canon::ValidationError)
    end
  end
end
