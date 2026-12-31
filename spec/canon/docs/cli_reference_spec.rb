# frozen_string_literal: true

require "spec_helper"
require "support/json_schema_checker"
require "canon/cli"

# W6.3 review gate for the CLI reference documents (moxml/canon#453): the
# law tokens asserted here read the implementation's own option table and
# constants, so a CLI change without a doc update fails.
RSpec.describe "CLI reference document review" do
  let(:cli_doc_path) { File.join(__dir__, "../../../docs/interfaces/cli/index.adoc") }
  let(:options_doc_path) { File.join(__dir__, "../../../docs/reference/cli-options.adoc") }
  let(:merge_doc_path) { File.join(__dir__, "../../../docs/features/merge.adoc") }
  let(:schema_path) { File.join(__dir__, "../../../docs/schemas/diff-v1.schema.json") }
  let(:cli_doc) { File.read(cli_doc_path) }
  let(:options_doc) { File.read(options_doc_path) }
  let(:merge_doc) { File.read(merge_doc_path) }
  let(:schema) { Canon::JsonParsing.parse(File.read(schema_path)) }

  it "exists" do
    [cli_doc_path, options_doc_path, merge_doc_path, schema_path].each do |path|
      expect(File.exist?(path)).to be(true)
    end
  end

  it "cites the gate spec" do
    expect(cli_doc).to include("spec/canon/docs/cli_reference_spec.rb")
    expect(options_doc).to include("spec/canon/docs/cli_reference_spec.rb")
  end

  it "documents every CLI option in the option reference" do
    non_reference = %w[help tree]
    Canon::Cli.commands.each do |name, command|
      next if non_reference.include?(name)

      command.options.each_key do |option_name|
        next if option_name == :help

        flag = "--#{option_name.to_s.tr('_', '-')}"
        expect(options_doc).to include(flag), "#{name}: #{flag} missing from cli-options.adoc"
      end
    end
  end

  it "documents the CLI 2.0 options in the CLI guide" do
    %w[--check --in-place --stdout --recursive --ignore --quiet
       --exit-code --no-exit-code --output-format --version -V
       --algorithm --tree --json --base --ours --theirs --conflict-style
       --marker-size --path].each do |flag|
      expect(cli_doc).to include(flag), "#{flag} missing from docs/interfaces/cli/index.adoc"
    end
  end

  it "documents the exit-code contract matching ExitCodes" do
    expect(Canon::Cli::ExitCodes::SUCCESS).to eq(0)
    expect(Canon::Cli::ExitCodes::DIFFERENCES).to eq(1)
    expect(Canon::Cli::ExitCodes::ERROR).to eq(2)
    expect([cli_doc, options_doc]).to all(include("`0`", "`1`", "`2`"))
    expect(options_doc).to include("Success:")
    expect(options_doc).to include("The command's negative result")
    expect(options_doc).to include("Error occurred")
    expect(options_doc).to include("format --check")
    expect(options_doc).to include("digest --check")
    expect(cli_doc).to include("`format --check`")
    expect(cli_doc).to include("`digest --check`")
    expect(cli_doc).to include("`--no-exit-code`")
  end

  it "documents the diff-v1 JSON schema and ships the schema file" do
    expect(Canon::Cli::DiffJson::SCHEMA_URL)
      .to eq("https://www.moxml.org/canon/schemas/diff-v1.schema.json")
    expect(Canon::Cli::DiffJson::SCHEMA_VERSION).to eq(1)
    expect(cli_doc).to include(Canon::Cli::DiffJson::SCHEMA_URL)
    expect(cli_doc).to include("docs/schemas/diff-v1.schema.json")
    expect(schema["$id"]).to eq(Canon::Cli::DiffJson::SCHEMA_URL)
    expect(schema["$defs"].keys).to include("difference", "file", "tool",
                                            "single_side", "tree_side",
                                            "tree_summary")
  end

  it "documents the SARIF 2.1.0 constants" do
    expect(Canon::Cli::SarifReport::SARIF_VERSION).to eq("2.1.0")
    expect(Canon::Cli::SarifReport::SCHEMA_URL)
      .to eq("https://json.schemastore.org/sarif-2.1.0.json")
    expect([cli_doc, options_doc])
      .to all(include("SARIF 2.1.0", Canon::Cli::SarifReport::SCHEMA_URL))
    expect(cli_doc).to include("canon/text-content")
    expect(cli_doc).to include("canon/file-only-in-left")
    expect(cli_doc).to include("canon/raw-difference")
  end

  it "validates emitted reports against the shipped schema" do
    result = Canon::Comparison.equivalent?(
      "<r><a>1</a></r>", "<r><a>2</a></r>", verbose: true
    )
    single = Canon::Cli::DiffJson.single(
      result: result, file1: "a.xml", format1: :xml,
      file2: "b.xml", format2: :xml, algorithm: :dom
    )
    expect(JsonSchemaChecker.errors(single, schema)).to eq([])

    recursive = Canon::Cli::DiffJson.recursive(
      left: { path: "old", tree_digest: "aa", digest_algorithm: "sha256",
              file_count: 1 },
      right: { path: "new", tree_digest: "bb", digest_algorithm: "sha256",
               file_count: 1 },
      equivalent: false,
      summary: { compared: 1, equivalent: 0, different: 1,
                 only_in_left: 0, only_in_right: 0 },
      files: [{
        path: "a.xml", format: "xml", status: "different",
        equivalent: false, summary: result.summary, result: result
      }],
    )
    expect(JsonSchemaChecker.errors(recursive, schema)).to eq([])
  end

  it "documents the merge exit-code contract" do
    expect(merge_doc).to include("`0` — clean merge")
    expect(merge_doc).to include("`1` — conflicts remain")
    expect(merge_doc).to include("`2` — an error occurred")
  end

  it "documents the version command and its aliases" do
    expect(cli_doc).to include("canon version")
    expect(cli_doc).to include("canon --version")
    expect(cli_doc).to include("canon -V")
    expect(Canon::Cli.commands.keys).to include("version")
    expect(options_doc).to include("canon version [--json]")
  end
end
