# frozen_string_literal: true

require "spec_helper"
require "json"
require File.expand_path("../../../scripts/supply_chain", __dir__)

RSpec.describe "Supply-chain assurance document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/supply-chain.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:root) { File.expand_path("../../..", __dir__) }

  it "exists and cites the supply-chain script commands and artifacts" do
    expect(File.exist?(doc_path)).to be(true)
    %w[
      moxml/canon#557 scripts/supply_chain.rb THIRD_PARTY_NOTICES.md
      config/rust_licenses.json ext/canon_native/Cargo.lock
      .github/workflows/supply-chain.yml CycloneDX specVersion 1.5
      pkg:gems/canon@ pkg:cargo/ gh\ attestation\ verify
      SECURITY.md SUPPORT.md
    ].each do |token|
      expect(doc).to include(token), "supply-chain token #{token} missing"
    end
    %w[
      actions/attest-build-provenance@v2 actions/attest-sbom@v2
      actions/upload-artifact@v4 gh\ release\ upload
    ].each do |token|
      expect(doc).to include(token), "workflow token #{token} missing"
    end
  end

  it "cites the license allowlist and evaluation policy" do
    CanonSupplyChain::ALLOWED_LICENSES.each do |license|
      expect(doc).to include("`#{license}`")
    end
    %w[ALLOWED_LICENSES AND OR GPL-2.0-or-later].each do |token|
      expect(doc).to include(token)
    end
  end

  it "keeps notices in sync with the dependency set" do
    expect(CanonSupplyChain.check).to match(/\Asupply-chain check OK: /)
    expect(File.read(File.join(root, "THIRD_PARTY_NOTICES.md")))
      .to eq(CanonSupplyChain.notices_content)
    expect(CanonSupplyChain.license_violations_all).to eq([])
    expect(CanonSupplyChain.runtime_specs.keys)
      .to include("moxml", "leptris", "yeptris", "diff-lcs")
    expect(CanonSupplyChain.build_specs.keys)
      .to include("rspec", "rubocop")
  end

  it "verifies the Rust license manifest against Cargo.lock" do
    rust = CanonSupplyChain.rust_entries
    expect(rust.length).to eq(CanonSupplyChain.rust_lock_packages.length)
    expect(rust.map { |entry| entry[:name] }).to include("magnus", "canon-rs")
    expect(rust.find { |entry| entry[:name] == "canon-native" }[:license])
      .to eq("BSD-2-Clause")
  end

  it "evaluates SPDX license expressions against the allowlist" do
    allowed = CanonSupplyChain::LicenseExpression
    expect(allowed.new("MIT").allowed?).to be(true)
    expect(allowed.new("MIT OR Apache-2.0").allowed?).to be(true)
    expect(allowed.new("MIT/Apache-2.0").allowed?).to be(true)
    expect(allowed.new("(MIT OR Apache-2.0) AND Unicode-3.0").allowed?)
      .to be(true)
    expect(allowed.new("Unlicense OR MIT").allowed?).to be(true)
    expect(allowed.new("GPL-2.0-or-later").allowed?).to be(false)
    expect(allowed.new("MIT AND GPL-2.0-or-later").allowed?).to be(false)
  end

  it "generates a deterministic CycloneDX 1.5 SBOM" do
    json = CanonSupplyChain.sbom_json
    expect(json).to eq(CanonSupplyChain.sbom_json)
    sbom = JSON.parse(json)
    expect(sbom["bomFormat"]).to eq("CycloneDX")
    expect(sbom["specVersion"]).to eq("1.5")
    expect(sbom).not_to have_key("metadata_timestamp")
    expect(sbom["metadata"]).not_to have_key("timestamp")
    canon = sbom["metadata"]["component"]
    expect(canon["purl"]).to eq("pkg:gems/canon@#{CanonSupplyChain.project_version}")
    expect(canon["licenses"]).to eq(
      [{ "license" => { "id" => "BSD-2-Clause" } }],
    )
  end

  it "includes runtime, build and Rust components with dependencies" do
    sbom = CanonSupplyChain.sbom_hash
    components = sbom["components"]
    expect(components)
      .to eq(components.sort_by { |item| [item["name"], item["version"]] })
    runtime = components.find { |item| item["name"] == "moxml" }
    expect(runtime).to include("scope" => "required")
    expect(runtime["purl"]).to match(%r{\Apkg:gems/moxml@})
    build = components.find { |item| item["name"] == "rspec" }
    expect(build).to include("scope" => "optional")
    rust = components.find { |item| item["name"] == "magnus" }
    expect(rust).to include("purl" => "pkg:cargo/magnus@0.9.5")
    expect(rust["licenses"].first["expression"]).to include("MIT")
    canon_deps = sbom["dependencies"].find do |entry|
      entry["ref"] == sbom["metadata"]["component"]["bom-ref"]
    end
    expect(canon_deps["dependsOn"]).to include("pkg:gems/leptris@" \
                                               "#{CanonSupplyChain.resolved_specs['leptris'].version}")
    direct_runtime = components.select do |item|
      item["scope"] == "required" &&
        CanonSupplyChain.direct_runtime_names.include?(item["name"])
    end
    expect(canon_deps["dependsOn"])
      .to eq(direct_runtime.map { |item| item["bom-ref"] }.sort)
  end

  it "commits notices, support policy and the workflow" do
    %w[
      THIRD_PARTY_NOTICES.md SUPPORT.md .github/workflows/supply-chain.yml
    ].each do |path|
      expect(File.exist?(File.join(root, path))).to be(true)
    end
    workflow = File.read(File.join(root,
                                   ".github/workflows/supply-chain.yml"))
    %w[
      supply_chain.rb\ check supply_chain.rb\ sbom
      actions/attest-build-provenance@v2 actions/attest-sbom@v2
      release-asset provenance refs/tags/v github.ref_name
    ].each do |token|
      expect(workflow).to include(token)
    end
  end
end
