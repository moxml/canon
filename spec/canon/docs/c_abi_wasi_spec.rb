# frozen_string_literal: true

require "spec_helper"
require "openssl"

# W6.3 review gate for docs/_references/c-abi-and-wasi.adoc
# (moxml/canon#454): the C ABI (`libcanon`, crate canon-c) and the WASI
# command (canon-wasi, wasm32-wasip1) as shipped by moxml/canon-rs. The
# document must cite the canonical sources, the whole `canon_*` surface,
# the status and memory contracts, the WASI command surface and the
# conformance goldens — which this spec re-derives from the Ruby runtime
# so a digest/canonical-form change without a doc update fails.
RSpec.describe "C ABI and WASI distribution document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/c-abi-and-wasi.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists with its provenance and canonical sources" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("= The C ABI and WASI distribution")
    expect(doc).to include("moxml/canon#454")
    expect(doc).to include("W6.3")
    expect(doc).to include("canon-rs")
    expect(doc).to include("canon-c/include/canon.h")
    expect(doc).to include("canon-c/README.md")
    expect(doc).to include("canon-wasi/README.md")
    expect(doc).to include("canon-wasi/build.sh")
    expect(doc).to include("canon-c/tests/c/smoke.c")
    expect(doc).to include("canon-c/tests/go/main.go")
    expect(doc).to include("canon-wasi/tests/smoke.sh")
    expect(doc).to include("conformance.json")
    expect(doc).to include("html_conformance.json")
    expect(doc).to include("src/wasmface.rs")
  end

  it "cites every exported C ABI function" do
    %w[canon_abi_version
       canon_version
       canon_canonical_form
       canon_canonical_bytes
       canon_canonical_digest
       canon_ruby_canonical_form
       canon_ruby_canonical_digest
       canon_jcs_canonicalize
       canon_cbor_canonical_form
       canon_cbor_canonical_digest
       canon_cbor_equivalent
       canon_cbor_diff
       canon_rdfc_canonicalize
       canon_rdfc_canonical_digest
       canon_rdfc_equivalent
       canon_rdfc_diff
       canon_equivalent
       canon_diff
       canon_merge
       canon_patch_generate
       canon_patch_apply
       canon_merge_patch
       canon_merge_generate
       canon_result_status
       canon_result_data
       canon_result_len
       canon_result_free
       canon_last_error
       canon_string_free].each do |symbol|
      expect(doc).to include(symbol), "C ABI symbol #{symbol} not documented"
    end
  end

  it "cites the ABI versioning, status codes and memory contract" do
    expect(doc).to include("CANON_ABI_VERSION")
    expect(doc).to include("`1`")
    %w[CANON_OK
       CANON_ERROR_INVALID_ARGUMENT
       CANON_ERROR_UNSUPPORTED
       CANON_ERROR_PARSE
       CANON_ERROR_PATCH
       CANON_ERROR_PANIC].each do |status|
      expect(doc).to include(status), "status #{status} not documented"
    end
    expect(doc).to include("catch_unwind")
    expect(doc).to include("thread-local")
    expect(doc).to include("NUL-terminated")
    expect(doc).to include("call `free()` on a `canon_result`")
    expect(doc).to include("A NULL pointer with")
    expect(doc).to include("the empty document")
    expect(doc).to include("(pointer, length)")
    expect(doc).to include("merged")
    expect(doc).to include("conflicts")
    expect(doc).to include("clean")
  end

  it "cites the release archives and CI workflows" do
    expect(doc).to include(".github/workflows/c-abi.yml")
    expect(doc).to include(".github/workflows/wasi.yml")
    expect(doc).to include("canon-c-<version>-x86_64-unknown-linux-gnu.tar.gz")
    expect(doc).to include("canon-c-<version>-aarch64-apple-darwin.tar.gz")
    expect(doc).to include("canon-c-<version>-x86_64-pc-windows-msvc.zip")
    expect(doc).to include("canon-wasi-<version>.wasm")
    expect(doc).to include("--features vendored")
    expect(doc).to include("libm.a")
    expect(doc).to include("cargo:rustc-link-lib=m")
    expect(doc).to include("RUSTFLAGS")
  end

  it "documents the binding recipes for C, Go and other C-FFI languages" do
    expect(doc).to include("Go via cgo")
    expect(doc).to include("#cgo")
    expect(doc).to include("C.GoStringN")
    expect(doc).to include("JNI")
    expect(doc).to include("Foreign Function & Memory API")
    expect(doc).to include("P/Invoke")
    expect(doc).to include("PHP")
  end

  it "documents the WASI command surface, outputs and exit codes" do
    expect(doc).to include("wasm32-wasip1")
    expect(doc).to include("wasi-sdk")
    %w[canonicalize digest equivalent diff version help].each do |command|
      expect(doc).to include(command)
    end
    expect(doc).to include("--with-comments")
    expect(doc).to include("--profile")
    expect(doc).to include("--dir=.")
    expect(doc).to include("wasmtime")
    expect(doc).to include("yaml is not available in the wasm bundle")
    expect(doc).to include("canon-wasi:")
    expect(doc).to include("Exit status")
    expect(doc).to include("`0` success")
    expect(doc).to include("`1`")
    expect(doc).to include("`2`")
  end

  it "defines the diff JSON shape the C ABI and WASI diff emit" do
    expect(doc).to include('"differences": [')
    expect(doc).to include('"code": "unequal_primitives"')
    expect(doc).to include('"dimension": "value"')
    expect(doc).to include('"path": "key"')
    expect(doc).to include('"reason": "primitives differ: \"value1\" vs \"value2\""')
    expect(doc).to include('"normative": true')
    expect(doc).to include('"value_a": "value1"')
    expect(doc).to include('"value_b": "value2"')
    expect(doc).to include('"profile_definition": null')
    expect(doc).to include('"summary": "Not equivalent: ..."')
  end

  it "keeps the XML canonical form and digest goldens equal to the Ruby runtime" do
    input = '<r b="2" a="1"/>'
    form = Canon::Digest.canonical_form(input, :xml)
    digest = Canon::Digest.digest(input, :xml)
    expect(form).to eq('<r a="1" b="2"></r>')
    expect(digest).to eq("c26e858d13007de4510422bd23a80bd7fd6bababd661a242586896ab2fae7023")
    expect(doc).to include(form)
    expect(doc).to include(digest)
  end

  it "keeps the JSON JCS and Ruby-formatter digest goldens equal to the Ruby runtime" do
    input = '{"b": 2, "a": [1, true, null]}'
    jcs = Canon::Json::JCS.canonicalize(input)
    expect(jcs).to eq('{"a":[1,true,null],"b":2}')
    jcs_digest = OpenSSL::Digest::SHA256.hexdigest(jcs)
    expect(jcs_digest)
      .to eq("d5138eba6545bfd591d7ac0cd424287d99ea070d60c623eabee2fc82697500bd")
    ruby_digest = Canon::Digest.digest(input, :json)
    expect(ruby_digest)
      .to eq("d03fb50656146e3a3f751d732954b274a405e3e32ff0d6e27ff50d376681e563")
    expect(doc).to include(jcs)
    expect(doc).to include(jcs_digest)
    expect(doc).to include(ruby_digest)
  end

  it "keeps the HTML canonical form and digest goldens equal to the Ruby runtime" do
    input = "<p>hi</p>"
    form = Canon::Digest.canonical_form(input, :html)
    digest = Canon::Digest.digest(input, :html)
    expect(form).to eq("<html><head></head><body><p>hi</p></body></html>")
    expect(digest).to eq("4e6536be746d833c4309428adae5fd624126ffd370b0fc3fff5d89dde87188cb")
    expect(doc).to include(form)
    expect(doc).to include(digest)
  end

  it "exercises the equivalence and diff laws the document states" do
    json_a = '{"b":2,"a":1}'
    json_b = '{"a":1,"b":2}'
    expect(Canon::Comparison.equivalent?(json_a, json_b)).to be(true)
    expect(Canon::Comparison.equivalent?("<root><item>Test</item></root>",
                                         "<root><other>Test</other></root>")).to be(false)
    expect(Canon::Comparison.equivalent?('<r b="2" a="1"/>', '<r a="1" b="2"/>'))
      .to be(true)
    # strict attribute order: the WASI --profile strict refusal the doc cites
    expect(Canon::Comparison.equivalent?('<r b="2" a="1"/>', '<r a="1" b="2"/>',
                                         match: { attribute_order: :strict }))
      .to be(false)

    result = Canon::Comparison.equivalent?('{"key":"value1"}',
                                           '{"key":"value2"}', verbose: true)
    expect(result.equivalent?).to be(false)
    difference = result.differences.first
    expect(difference[:path]).to eq("key")
    expect(difference[:value1]).to eq("value1")
    expect(difference[:value2]).to eq("value2")
    expect(result.summary).to start_with("Not equivalent:")
  end
end
