# frozen_string_literal: true

require "spec_helper"
require "canon/native_packaging"
require "tmpdir"
require "yaml"

RSpec.describe Canon::NativePackaging do
  let(:root) { File.expand_path("../..", __dir__) }
  let(:gemspec_path) { File.join(root, "canon.gemspec") }
  let(:workflow_path) do
    File.join(root, ".github/workflows/native-artifacts.yml")
  end

  describe ".platform_tag" do
    it "normalizes platform tags for the supported platforms" do
      expect(described_class.platform_tag(Gem::Platform.new("arm64-darwin-23")))
        .to eq("arm64-darwin")
      expect(described_class.platform_tag(Gem::Platform.new("x86_64-darwin")))
        .to eq("x86_64-darwin")
      expect(described_class.platform_tag(Gem::Platform.new("x86_64-linux")))
        .to eq("x86_64-linux")
      expect(described_class.platform_tag(Gem::Platform.new("aarch64-linux")))
        .to eq("aarch64-linux")
      expect(described_class.platform_tag(Gem::Platform.new("x64-mingw-ucrt")))
        .to eq("x64-mingw-ucrt")
    end

    it "uses the musl suffix when built for musl Ruby" do
      expect(
        described_class.platform_tag(
          Gem::Platform.new("x86_64-linux"), ruby_platform: "x86_64-linux-musl"
        ),
      ).to eq("x86_64-linux-musl")
    end

    it "covers every tag in the supported platform list" do
      described_class::SUPPORTED_PLATFORMS.each do |tag|
        expect(described_class.platform_tag(Gem::Platform.new(tag))).to eq(tag)
      end
    end
  end

  describe ".native_library_name and .prebuilt_relative_path" do
    it "maps the Ruby DLEXT to the native library path" do
      expect(described_class.native_library_name("bundle"))
        .to eq("canon_native.bundle")
      expect(described_class.native_library_name("so"))
        .to eq("canon_native.so")
      expect(described_class.prebuilt_relative_path("so"))
        .to eq("lib/canon/native/canon_native.so")
    end
  end

  describe ".validate_prebuilt!" do
    it "accepts an existing library under lib/canon/native/" do
      Dir.mktmpdir("canon-native-packaging") do |dir|
        FileUtils.mkdir_p(File.join(dir, "lib/canon/native"))
        File.write(File.join(dir, "lib/canon/native/canon_native.bundle"),
                   "binary")
        expect(
          described_class.validate_prebuilt!(
            "lib/canon/native/canon_native.bundle", root: dir
          ),
        ).to eq("lib/canon/native/canon_native.bundle")
      end
    end

    it "rejects missing, empty and out-of-tree paths" do
      Dir.mktmpdir("canon-native-packaging") do |dir|
        FileUtils.mkdir_p(File.join(dir, "lib/canon/native"))
        File.write(File.join(dir, "other.so"), "binary")
        expect { described_class.validate_prebuilt!("", root: dir) }
          .to raise_error(ArgumentError, /must name/)
        expect do
          described_class.validate_prebuilt!(
            "lib/canon/native/missing.bundle", root: dir
          )
        end.to raise_error(ArgumentError, /existing file/)
        expect do
          described_class.validate_prebuilt!("other.so", root: dir)
        end.to raise_error(ArgumentError, /must name an existing file/)
        expect do
          described_class.validate_prebuilt!(
            "lib/canon/native/../../other.so", root: dir
          )
        end.to raise_error(ArgumentError, /existing file/)
      end
    end
  end

  describe ".package_output_path" do
    it "places the platform gem under pkg/" do
      expect(
        described_class.package_output_path(
          version: "0.3.159", platform: "arm64-darwin", root: "/repo",
        ),
      ).to eq("/repo/pkg/canon-0.3.159-arm64-darwin.gem")
    end
  end

  describe "packaging integration" do
    it "leaves the normal gemspec platform as ruby" do
      spec = Gem::Specification.load(gemspec_path)
      expect(spec.platform.to_s).to eq("ruby")
      expect(spec.files.grep(%r{lib/canon/native/canon_native}))
        .to be_empty
    end

    it "documents the packaging environment hooks in the gemspec and Rakefile" do
      gemspec = File.read(gemspec_path)
      expect(gemspec).to include("CANON_NATIVE_PREBUILT",
                                 "CANON_GEM_PLATFORM",
                                 "validate_prebuilt!")
      rakefile = File.read(File.join(root, "Rakefile"))
      expect(rakefile).to include("task :package", "task :verify",
                                  "task :platforms", "CARGO_BUILD_TARGET",
                                  "with_unbundled_env")
      script = File.join(root, "scripts/verify_native_gem.rb")
      expect(File.exist?(script)).to be(true)
      expect(File.read(script)).to include("Canon::Native.available?",
                                           "Gem::Package.new")
    end

    it "runs the native build matrix and attaches release assets" do
      workflow = YAML.safe_load_file(workflow_path)
      triggers = workflow["on"] || workflow[true]
      expect(triggers).to include("workflow_dispatch", "push")
      expect(triggers["push"]["tags"]).to include("v*")
      jobs = workflow["jobs"]
      build = jobs["build"]
      include_rows = build["strategy"]["matrix"]["include"]
      platforms = include_rows.map { |row| row["platform"] }
      expect(platforms).to include("x86_64-linux", "arm64-darwin",
                                   "x64-mingw-ucrt")
      runs = build["steps"].filter_map { |step| step["run"] }.join("\n")
      expect(runs).to include("native:package", "native:verify",
                              "x86_64-pc-windows-gnu",
                              "CARGO_BUILD_TARGET=x86_64-pc-windows-gnu")
      upload = build["steps"].find do |step|
        step["uses"] == "actions/upload-artifact@v4"
      end
      expect(upload["with"]["path"]).to include("pkg/*.gem",
                                                "lib/canon/native/canon_native.*")
      attach = jobs["attach-release"]
      expect(attach["permissions"]["contents"]).to eq("write")
      attach_runs = attach["steps"].filter_map { |step| step["run"] }.join("\n")
      expect(attach_runs).to include("gh release upload", "--clobber")
    end
  end
end
