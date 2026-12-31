# frozen_string_literal: true

require "spec_helper"

# W6.3 review gate for docs/_references/hazard-limits.adoc: the law
# tokens asserted here read the implementation's own constants and
# methods, so a limit change without a doc update fails.
RSpec.describe "hazard-limits document review" do
  let(:path) do
    File.join(__dir__, "../../../docs/_references/hazard-limits.adoc")
  end
  let(:doc) { File.read(path) }

  it "exists and cites the issue and the pinning specs" do
    expect(File.exist?(path)).to be(true)
    expect(doc).to include("moxml/canon#449")
    expect(doc).to include("spec/canon/hazard_audit_spec.rb")
    expect(doc).to include("spec/canon/docs/hazard_limits_spec.rb")
    expect(doc).to include("billion laughs")
    expect(doc).to include("XXE")
    expect(doc).to include("Hash N-Degree Quads")
  end

  it "cites the entry points the limits apply to" do
    %w[
      Canon.format_xml Canon.parse_xml Canon.digest_xml
      Canon.format_json Canon.parse_json Canon.digest_json
      Canon.format_yaml Canon.parse_yaml Canon.digest_yaml
      Canon.format_html Canon.parse_html Canon.digest_html
      Canon::Comparison.equivalent?
      Canon::Xml::C14n.canonicalize Canon::Xml::C14n.canonicalize_subset
      Canon::Xml::ExclusiveC14n.canonicalize
      Canon::Xml::DataModel.from_xml Canon::Xml::SaxBuilder.parse
      Canon::Xml::Sax.parse Canon::JsonParsing.parse
      Canon::Html::DataModel Canon::PrettyPrinter::Xml#format
      Canon::Patch Canon::Patch::Xml Canon::Merge
      Canon::Formatters::YamlFormatter.sort_yaml_keys
      Canon::TreeDiff::TreeDiffIntegrator
      Canon::Digest.digest_io Canon::Digest.canonicalize_io
      Canon::Digest.equivalent_io? Canon::Digest.digest_tree
      Canon::Cbor Canon::Rdfc
      Canon::SizeLimitExceededError Canon::Limits
    ].each do |token|
      expect(doc).to include(token), "entry point #{token} not documented"
    end
  end

  it "cites the constants and limits from the implementation" do
    %w[
      Canon::Limits::MAX_DEPTH Canon::Limits::XML_ENGINE_DEPTH
      Canon::Limits::JSON_ENGINE_DEPTH Canon::Limits::YAML_ENGINE_DEPTH
      Canon::Limits::MAX_ENTITY_AMPLIFICATION
      Canon::Cbor::MAX_DEPTH Canon::Cbor::MAX_NODES
      MAX_QUADS MAX_RECURSION_DEPTH
      Canon::Digest::JsonStream::MAX_DEPTH
      ARRAY_DIFF_CELL_BUDGET ARRAY_MERGE_CELL_BUDGET
    ].each do |token|
      expect(doc).to include(token), "constant #{token} not documented"
    end
    expect(doc).to include("5,242,880")
    expect(doc).to include("10,000")
    expect(doc).to include("1,000")
    expect(doc).to include("256")
    expect(doc).to include("999")
    expect(doc).to include("128")
    expect(doc).to include("512")
    expect(doc).to include("1,000,000")
  end

  it "cites the config knobs, environment variables and limit types" do
    %w[
      max_file_size max_node_count max_depth max_diff_lines
      CANON_MAX_FILE_SIZE CANON_MAX_NODE_COUNT CANON_MAX_DEPTH
      CANON_MAX_DIFF_LINES
      :file_size :node_count :document_depth :entity_expansion
      :cbor_depth :cbor_nodes :rdfc_quads :rdfc_depth
      Canon::ValidationError Canon::RdfcError
    ].each do |token|
      expect(doc).to include(token), "law token #{token} not documented"
    end
    expect(doc).to include("... Output truncated at N lines ...")
    expect(doc).to include("CANON_<FORMAT>_DIFF_MAX_FILE_SIZE")
    expect(doc).to include("CANON_<FORMAT>_DIFF_MAX_DEPTH")
  end

  it "passes the documented constants through to the implementation" do
    expect(Canon::Limits::MAX_DEPTH).to eq(1000)
    expect(Canon::Limits::XML_ENGINE_DEPTH).to eq(256)
    expect(Canon::Limits::JSON_ENGINE_DEPTH).to eq(999)
    expect(Canon::Limits::YAML_ENGINE_DEPTH).to eq(1000)
    expect(Canon::Limits::MAX_ENTITY_AMPLIFICATION).to eq(10)
    expect(Canon::Cbor::MAX_DEPTH).to eq(128)
    expect(Canon::Cbor::MAX_NODES).to eq(1_000_000)
    expect(Canon::Rdfc::MAX_QUADS).to eq(1_000_000)
    expect(Canon::Rdfc::MAX_RECURSION_DEPTH).to eq(512)
    expect(Canon::Digest::JsonStream::MAX_DEPTH).to eq(1000)
    expect(Canon::Config.instance.xml.diff.max_depth).to eq(1000)
    expect(Canon::Config.instance.xml.diff.max_file_size).to eq(5_242_880)
    expect(Canon::Config.instance.xml.diff.max_node_count).to eq(10_000)
    expect(Canon::Config.instance.xml.diff.max_diff_lines).to eq(10_000)
  end

  it "exercises the documented limits" do
    entities = ['<!ENTITY lol "lol">']
    (2..9).each do |level|
      previous = level == 2 ? "lol" : "lol#{level - 1}"
      entities << %{<!ENTITY lol#{level} "#{"&#{previous};" * 10}">}
    end
    bomb = "<!DOCTYPE lolz [\n#{entities.join("\n")}\n]>\n<lolz>&lol9;</lolz>"
    expect { Canon.parse_xml(bomb) }
      .to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:entity_expansion)
      }

    deep_json = "#{'[' * 1000}1#{']' * 1000}"
    expect { Canon.format_json(deep_json) }
      .to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:document_depth)
      }

    yaml_bomb = "a0: &a0 [x, x]\n" \
                "a1: &a1 [*a0, *a0, *a0, *a0, *a0, *a0, *a0, *a0, *a0, *a0]\n" \
                "a2: &a2 [*a1, *a1, *a1, *a1, *a1, *a1, *a1, *a1, *a1, *a1]\n" \
                "a3: &a3 [*a2, *a2, *a2, *a2, *a2, *a2, *a2, *a2, *a2, *a2]\n" \
                "a4: &a4 [*a3, *a3, *a3, *a3, *a3, *a3, *a3, *a3, *a3, *a3]\n" \
                "a5: &a5 [*a4, *a4, *a4, *a4, *a4, *a4, *a4, *a4, *a4, *a4]\n" \
                "a6: &a6 [*a5, *a5, *a5, *a5, *a5, *a5, *a5, *a5, *a5, *a5]\n" \
                "root: *a6\n"
    expect { Canon.format_yaml(yaml_bomb) }
      .to raise_error(Canon::SizeLimitExceededError) { |error|
        expect(error.limit_type).to eq(:node_count)
      }

    expect(Canon.format_xml("<root><a>1</a></root>")).to include("<a>1</a>")
  end
end
