# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Precompiled native extension artifacts document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/native-build.adoc")
  end
  let(:index_path) do
    File.join(__dir__, "../../../docs/INDEX.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:index) { File.read(index_path) }

  it "exists and is indexed" do
    expect(File.exist?(doc_path)).to be(true)
    expect(index).to include("link:_references/native-build[")
  end

  it "cites the packaging API, platforms, workflow and install path" do
    %w[
      Canon::Native
      Canon::NativePackaging
      Canon::NativePackaging::SUPPORTED_PLATFORMS
      Canon::NativePackaging.platform_tag
      Canon::NativePackaging.local_platform
      Canon::NativePackaging.validate_prebuilt!
      Canon::NativePackaging.package_output_path
      x86_64-linux aarch64-linux arm64-darwin x86_64-darwin
      x64-mingw-ucrt
      CANON_NATIVE_PREBUILT CANON_GEM_PLATFORM CANON_NATIVE_LIB
      CANON_NATIVE_PLATFORM CANON_NATIVE_SKIP_BUILD
      native:build native:package native:verify native:platforms
      scripts/verify_native_gem.rb
      .github/workflows/native-artifacts.yml
      dtolnay/rust-toolchain@stable gh\ release\ upload actions/upload-artifact@v4
      refs/tags/v* pkg/canon-
      lib/canon/native/canon_native.bundle
      gem\ install\ ./canon-
      ruby-platform pure-Ruby fallback
      #516 #538 #539
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "cites the specs and build outputs" do
    %w[
      spec/canon/native_packaging_spec.rb
      spec/canon/docs/native_packaging_spec.rb
      lib/canon/native_packaging.rb
      ext/canon_native canon_native canon-rs
    ].each do |token|
      expect(doc).to include(token)
    end
  end
end
