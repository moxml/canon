# frozen_string_literal: true

require "spec_helper"

RSpec.describe "RDF semantics policy hooks document review" do
  let(:doc_path) do
    File.join(__dir__, "../../../docs/_references/rdf-policy.adoc")
  end
  let(:index_path) do
    File.join(__dir__, "../../../docs/INDEX.adoc")
  end
  let(:doc) { File.read(doc_path) }
  let(:index) { File.read(index_path) }

  it "exists and is indexed" do
    expect(File.exist?(doc_path)).to be(true)
    expect(index).to include("link:_references/rdf-policy[")
  end

  it "cites the API, bounds, policies and validation formats" do
    %w[
      Canon::Policy
      Canon::Policy::Rdf
      Canon::Policy#rdf_diff
      Canon::Policy::RdfPolicyError
      Canon::Policy::UnsupportedReasoningError
      Canon::Policy::InvalidValidationError
      Canon::Policy::ValidationIssue
      Canon::Policy::ValidationReport
      Canon::Rdfc
      Canon::Rdfc::Dataset
      Canon::Rdfc::Quad
      Canon::Rdfc::MAX_QUADS
      Canon::Rdfc.canonicalize
      Canon::Rdfc.canonical_digest
      Canon::Rdfc.diff
      rdf_closure rdf_diff rdf_same_as rdf_class_hierarchy rdf_domain_range
      :rdfs :owl_rl :owl_dl
      max_iterations max_quads adapter command
      ClosureResult AnnotatedDifference DiffResult
      same_as_merges warnings
      owl:sameAs open-world
      :shacl :shex :svrl :xsd :json_schema
      conforms results focusNode resultPath resultMessage severity
      :missing_quad :extra_quad
      term-level OWL-DL out\ of\ scope
    ].each do |token|
      expect(doc).to include(token)
    end
  end

  it "cites the fixtures and related issues" do
    %w[
      spec/fixtures/rdf_policy/
      base.nq closed.nq changed.nq same_as.nq
      shacl_report.json shex_report.json reasoner_stub.rb
      spec/canon/policy/rdf_spec.rb
      #549 #551 #552 #553 #554
    ].each do |token|
      expect(doc).to include(token)
    end
  end
end
