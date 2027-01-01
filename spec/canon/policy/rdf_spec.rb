# frozen_string_literal: true

require "spec_helper"
require "rbconfig"

RSpec.describe Canon::Policy::Rdf do
  let(:fixture_dir) do
    File.join(__dir__, "../../fixtures/rdf_policy")
  end

  def fixture(name)
    File.read(File.join(fixture_dir, name))
  end

  def extract_quads(dataset)
    dataset.quads
  end

  after do
    Canon::Policy.unregister(:rdf_policy_test) if
      Canon::Policy.registered?(:rdf_policy_test)
  end

  describe "default term-level behaviour" do
    it "keeps RDFC-1.0 term-level quad differences with no policy hooks" do
      policy = Canon::Policy.new(:rdf_policy_test)
      result = policy.rdf_diff(fixture("base.nq"), fixture("changed.nq"))
      expect(result.equivalent?).to be(false)
      expect(result.valid?).to be(true)
      expect(result.annotations).to eq({})
      expect(result.closures.map(&:applied?)).to eq([false, false])
      expect(result.differences.map(&:kind)).to include(:extra_quad)
      reverse = policy.rdf_diff(fixture("changed.nq"), fixture("base.nq"))
      expect(reverse.differences.map(&:kind)).to include(:missing_quad)
      expect(result.differences.first.annotations).to eq({})
      expect(policy.rdf.same_as?).to be(false)
      expect(policy.rdf.class_hierarchy?).to be(false)
      expect(policy.rdf.domain_range?).to be(false)
    end

    it "keeps equivalent datasets equivalent without closure or validation" do
      policy = Canon::Policy.new(:rdf_policy_test)
      result = policy.rdf_diff(fixture("base.nq"), fixture("base.nq"))
      expect(result.equivalent?).to be(true)
      expect(result.clean?).to be(true)
    end
  end

  describe "closure adapter and command" do
    it "applies an RDFS closure adapter before diff and records it" do
      policy = Canon::Policy.new(:rdf_policy_test)
      policy.rdf_closure(
        profile: :rdfs,
        adapter: lambda do |dataset|
          inferred = Canon::Rdfc::Quad.new(
            Canon::Rdfc::Iri.new("http://example.org/tom"),
            "http://www.w3.org/1999/02/22-rdf-syntax-ns#type",
            Canon::Rdfc::Iri.new("http://example.org/Animal"),
          )
          Canon::Rdfc::Dataset.new(dataset.quads + [inferred])
        end,
      )
      result = policy.rdf_diff(fixture("base.nq"), fixture("closed.nq"))
      expect(result.equivalent?).to be(true)
      expect(result.closure_applied?).to be(true)
      closure = result.closure
      expect(closure.applied?).to be(true)
      expect(closure.profile).to eq(:rdfs)
      expect(closure.iterations).to eq(1)
      expect(closure.before_quads).to eq(2)
      expect(closure.after_quads).to eq(3)
      expect(closure.added_quads).to eq(
        ["<http://example.org/tom> <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <http://example.org/Animal> ."],
      )
      expect(result.annotations[:closure][:applied]).to be(true)
    end

    it "accepts N-Quads String and Quad Array adapter results" do
      policy = Canon::Policy.new(:rdf_policy_test)
      policy.rdf_closure(profile: :owl_rl,
                         adapter: ->(dataset) { Canon::Rdfc::NQuads.serialize(dataset) })
      result = policy.rdf_diff(fixture("base.nq"), fixture("base.nq"))
      expect(result.closure.applied?).to be(true)
      expect(result.closure.profile).to eq(:owl_rl)
      expect(result.closure.added_quads).to eq([])

      array_policy = Canon::Policy.new(:rdf_policy_test)
      array_policy.rdf_closure(profile: :rdfs, adapter: method(:extract_quads))
      result = array_policy.rdf_diff(fixture("base.nq"), fixture("base.nq"))
      expect(result.closure.added_quads).to eq([])
    end

    it "supports the external reasoner command lane" do
      policy = Canon::Policy.new(:rdf_policy_test)
      stub = File.join(fixture_dir, "reasoner_stub.rb")
      policy.rdf_closure(profile: :rdfs, command: [RbConfig.ruby, stub])
      result = policy.rdf_diff(fixture("base.nq"), fixture("closed.nq"))
      expect(result.equivalent?).to be(true)
      expect(result.closure.reasoner).to include("reasoner_stub.rb")
      expect(result.closure.added_quads.length).to eq(1)
    end

    it "reports non-zero reasoner commands as policy errors" do
      policy = Canon::Policy.new(:rdf_policy_test)
      policy.rdf_closure(
        profile: :rdfs,
        command: [RbConfig.ruby, "-e", "warn 'boom'; exit 3"],
      )
      expect { policy.rdf_diff(fixture("base.nq"), fixture("base.nq")) }
        .to raise_error(Canon::Policy::RdfPolicyError, /reasoner command failed: boom/)
    end

    it "skips closure when closure: false" do
      policy = Canon::Policy.new(:rdf_policy_test)
      policy.rdf_closure(profile: :rdfs, adapter: ->(dataset) { dataset })
      result = policy.rdf_diff(fixture("base.nq"), fixture("closed.nq"),
                               closure: false)
      expect(result.equivalent?).to be(false)
      expect(result.closure.applied?).to be(false)
      expect(result.closures.map(&:applied?)).to eq([false, false])
      expect(result.closure.profile).to be_nil
    end

    it "refuses OWL-DL, unknown profiles and unbounded bounds" do
      policy = Canon::Policy.new(:rdf_policy_test)
      adapter = ->(dataset) { dataset }
      expect { policy.rdf_closure(profile: :owl_dl, adapter: adapter) }
        .to raise_error(Canon::Policy::UnsupportedReasoningError, /OWL-DL/)
      expect { policy.rdf_closure(profile: :rdf_s, adapter: adapter) }
        .to raise_error(Canon::Policy::UnsupportedReasoningError)
      expect do
        policy.rdf_closure(profile: :rdfs, adapter: adapter,
                           max_iterations: nil)
      end.to raise_error(Canon::Policy::RdfPolicyError, /unbounded/)
      expect do
        policy.rdf_closure(profile: :rdfs, adapter: adapter,
                           max_iterations: 101)
      end.to raise_error(Canon::Policy::RdfPolicyError, /exceeds/)
      expect do
        policy.rdf_closure(profile: :rdfs, adapter: adapter, max_quads: 0)
      end.to raise_error(Canon::Policy::RdfPolicyError)
      expect { policy.rdf_closure(profile: :rdfs, adapter: adapter, command: ["x"]) }
        .to raise_error(Canon::Policy::RdfPolicyError, /not both/)
      expect { policy.rdf_closure(profile: :rdfs) }
        .to raise_error(Canon::Policy::RdfPolicyError, /requires/)
      expect { policy.rdf_closure(profile: :rdfs, command: "ruby") }
        .to raise_error(Canon::Policy::RdfPolicyError, /Array/)
    end

    it "enforces the max_quads bound and wraps invalid adapter output" do
      policy = Canon::Policy.new(:rdf_policy_test)
      policy.rdf_closure(profile: :rdfs, max_quads: 2,
                         adapter: ->(dataset) { dataset })
      big = fixture("closed.nq")
      expect { policy.rdf_diff(big, fixture("base.nq")) }
        .to raise_error(Canon::Policy::RdfPolicyError, /exceeding max_quads 2/)

      bad = Canon::Policy.new(:rdf_policy_test)
      bad.rdf_closure(profile: :rdfs, adapter: ->(_dataset) { "not n-quads" })
      expect { bad.rdf_diff(fixture("base.nq"), fixture("base.nq")) }
        .to raise_error(Canon::Policy::RdfPolicyError, /reasoner/)
    end

    it "refuses closure: true without a configured reasoner" do
      policy = Canon::Policy.new(:rdf_policy_test)
      expect do
        policy.rdf_diff(fixture("base.nq"), fixture("base.nq"),
                        closure: true)
      end.to raise_error(Canon::Policy::RdfPolicyError, /no rdf closure/)
    end
  end

  describe "explicit sameAs, class hierarchy and domain/range policies" do
    it "never applies owl:sameAs implicitly and reports enabled merges" do
      policy = Canon::Policy.new(:rdf_policy_test)
      policy.rdf_closure(profile: :rdfs, adapter: ->(dataset) { dataset })
      without = policy.rdf_diff(fixture("same_as.nq"), fixture("same_as.nq"))
      expect(without.closure.same_as_merges).to eq([])
      expect(without.closure.policies[:same_as]).to be(false)

      policy.rdf_same_as
      with = policy.rdf_diff(fixture("same_as.nq"), fixture("same_as.nq"))
      expect(with.closure.policies[:same_as]).to be(true)
      expect(with.closure.same_as_merges).to eq(
        [["<http://example.org/thomas>", "<http://example.org/tom>"]],
      )
      expect(with.closure.warnings.join(" ")).to include("owl:sameAs")
      expect(policy.to_h[:rdf]).to include(same_as: true)
    end

    it "reports class-hierarchy and domain/range flags as opt-in policies" do
      policy = Canon::Policy.new(:rdf_policy_test)
      policy.rdf_closure(profile: :rdfs, adapter: ->(dataset) { dataset })
      policy.rdf_class_hierarchy
      policy.rdf_domain_range
      result = policy.rdf_diff(fixture("base.nq"), fixture("base.nq"))
      expect(result.closure.policies).to include(class_hierarchy: true,
                                                 domain_range: true)
      expect(result.closure.warnings.length).to eq(2)

      derived = policy.derive(:rdf_policy_derived)
      expect(derived.rdf.configured?).to be(true)
      expect(derived.rdf.class_hierarchy?).to be(true)
      expect(derived.rdf.domain_range?).to be(true)
    end
  end

  describe "SHACL and ShEx validation ingestion" do
    it "ingests SHACL violation reports and attaches them to diff annotations" do
      policy = Canon::Policy.new(:rdf_policy_test)
      report_json = fixture("shacl_report.json")
      issues = policy.ingest_validation(:shacl, report_json)
      expect(issues.length).to eq(2)
      first = issues.first
      expect(first.source).to eq(:shacl)
      expect(first.severity).to eq(:error)
      expect(first.message).to eq("name must be a string")
      expect(first.code).to include("DatatypeConstraintComponent")
      expect(first.location).to include("http://example.org/tom")
      expect(issues.last.severity).to eq(:warning)

      result = policy.rdf_diff(fixture("base.nq"), fixture("changed.nq"),
                               validation: { shacl: report_json })
      expect(result.valid?).to be(false)
      expect(result.clean?).to be(false)
      expect(result.validation.sources).to eq([:shacl])
      expect(result.annotations[:validation][:conforms]).to be(false)
      extra = result.differences.find { |diff| diff.kind == :extra_quad }
      expect(extra.annotations[:validation].length).to be >= 1
      expect(extra.annotations[:validation].first[:source]).to eq(:shacl)
    end

    it "accepts conforming and empty SHACL reports" do
      policy = Canon::Policy.new(:rdf_policy_test)
      expect(policy.ingest_validation(:shacl, { "conforms" => true }))
        .to eq([])
      failed = policy.ingest_validation(:shacl, { "conforms" => false })
      expect(failed.first.message).to include("SHACL validation failed")
      expect { policy.ingest_validation(:shacl, "{not json") }
        .to raise_error(Canon::Policy::InvalidValidationError, /Malformed SHACL/)
      expect { policy.ingest_validation(:shacl, { "weird" => true }) }
        .to raise_error(Canon::Policy::InvalidValidationError, /Unsupported SHACL/)
    end

    it "ingests ShEx validation results" do
      policy = Canon::Policy.new(:rdf_policy_test)
      report = fixture("shex_report.json")
      issues = policy.ingest_validation(:shex, report)
      expect(issues.length).to eq(1)
      issue = issues.first
      expect(issue.source).to eq(:shex)
      expect(issue.severity).to eq(:error)
      expect(issue.message).to eq("expected string literal")
      expect(issue.location).to include("http://example.org/tom")
      expect(policy.ingest_validation(:shex, { "valid" => true })).to eq([])
      failed = policy.ingest_validation(:shex, { "valid" => false })
      expect(failed.first.message).to include("ShEx validation failed")

      result = policy.rdf_diff(fixture("base.nq"), fixture("changed.nq"),
                               validation: { shacl: fixture("shacl_report.json"),
                                             shex: report })
      expect(result.validation.sources).to eq(%i[shacl shex])
      expect(result.validation.issues.map(&:source)).to include(:shacl, :shex)
    end

    it "requires validation input as format => result pairs" do
      policy = Canon::Policy.new(:rdf_policy_test)
      expect do
        policy.rdf_diff(fixture("base.nq"), fixture("base.nq"),
                        validation: "shacl")
      end.to raise_error(Canon::Policy::InvalidValidationError)
    end
  end
end
