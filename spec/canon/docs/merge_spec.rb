# frozen_string_literal: true

require "spec_helper"

# W6.3 review gate for the structural merge document: the law tokens
# asserted here read the implementation's own methods, so a merge-lane
# change without a doc update fails.
RSpec.describe "structural merge document review" do
  let(:path) { File.join(__dir__, "../../../docs/features/merge.adoc") }
  let(:doc) { File.read(path) }

  it "exists" do
    expect(File.exist?(path)).to be(true)
  end

  it "cites the entry points" do
    expect(doc).to include("Canon.merge")
    expect(doc).to include("Canon::Merge.merge")
    expect(doc).to include("Canon::Merge::Result")
    expect(doc).to include("Canon::Native.merge")
    expect(doc).to include("native: false")
    expect(doc).to include("native: true")
  end

  it "cites every conflict reason and the result shape" do
    Canon::Merge::CONFLICT_REASONS.each do |reason|
      expect(doc).to include("`:#{reason}`")
    end
    expect(doc).to include("path:, base:, ours:, theirs:, reason:")
    result = Canon.merge('{"a":1}', '{"a":2}', '{"a":3}')
    expect(result.conflicts.first.keys).to eq(%i[path base ours theirs reason])
    expect(result.conflicts.first[:reason]).to be_a(Symbol)
  end

  it "cites the cell budget constant" do
    expect(doc).to include("4,000,000")
    expect(Canon::Merge::ARRAY_MERGE_CELL_BUDGET).to eq(4_000_000)
  end

  it "cites every conflict style and exercises each rendering" do
    Canon::Merge::CONFLICT_STYLES.each do |style|
      expect(doc).to include("`:#{style}`")
    end
    base = '{"a":1}'
    ours = '{"a":2}'
    theirs = '{"a":3}'
    expect(Canon.merge(base, ours, theirs).render).to eq('{"a":2}')
    expect(Canon.merge(base, ours, theirs, conflict_style: :markers).render)
      .to include("<<<<<<< ours \"/a\" (value)\n")
    parsed = Canon::JsonParsing.parse(
      Canon.merge(base, ours, theirs, conflict_style: :json).render,
    )
    expect(parsed["conflicts"].first["reason"]).to eq("value")
  end

  it "cites the marker rendering rules and exercises them" do
    expect(doc).to include("marker_size")
    expect(doc).to include("||||||| base")
    expect(doc).to include(">>>>>>> theirs")
    expect(doc).to include("`null`")
    gap = Canon.merge("{}", '{"x":1}', '{"x":2}').markers
    expect(gap).to include("||||||| base\n=======\n")
    expect(Canon.merge('{"a":1}', '{"a":2}', '{"a":3}').markers(marker_size: 5))
      .to include("<<<<< ours \"/a\" (value)\n")
  end

  it "cites the exit-code contract and CLI options" do
    expect(doc).to include("`0` — clean merge")
    expect(doc).to include("`1` — conflicts remain")
    %w[--base --ours --theirs --format --output --conflict-style
       --marker-size --path].each do |option|
      expect(doc).to include(option)
    end
    expect(doc).to include("Conflict at <pointer> (<reason>)")
  end

  it "cites the git merge driver and textconv recipes with every placeholder" do
    %w[%O %A %B %L %P].each do |placeholder|
      expect(doc).to include(placeholder)
    end
    expect(doc).to include("merge.canon.driver")
    expect(doc).to include("--conflict-style markers")
    expect(doc).to include("diff.canon.textconv")
    expect(doc).to include("canon format")
    expect(doc).to include("merge=canon")
    expect(doc).to include("diff=canon")
  end

  it "cites the gate specs" do
    expect(doc).to include("spec/canon/merge_spec.rb")
    expect(doc).to include("spec/canon/merge_xml_spec.rb")
    expect(doc).to include("spec/fixtures/merge/")
    expect(doc).to include("spec/canon/commands/merge_command_spec.rb")
    expect(doc).to include("spec/canon/cli_spec.rb")
    expect(doc).to include("spec/canon/docs/merge_spec.rb")
  end

  it "documents the XML and HTML lane" do
    ["Canon::Merge::Markup", "xml:id", "identity_attribute",
     "text()[n]"].each do |token|
      expect(doc).to include(token)
    end
    expect(doc).to include("C14N 1.1 with comments")
    expect(doc).to include("--format json\\|yaml\\|toml\\|xml\\|html")
    expect(doc).to include("canon-rs 0.1.13")
    expect(doc).to include("TOML, XML and HTML")
    result = Canon.merge('<doc><a x="1">old</a></doc>',
                         '<doc><a x="2">old</a></doc>',
                         '<doc><a x="3">old</a></doc>', format: :xml)
    expect(result.conflicts.first[:path]).to eq("doc/a/@x")
    expect(result.conflicts.first[:reason]).to eq(:value)
  end

  it "cites the unsupported formats refusal" do
    expect(doc).to include("Unsupported merge format")
    expect { Canon.merge('{"a":1}', '{"a":2}', '{"a":3}', format: :string) }
      .to raise_error(Canon::Error, /Unsupported merge format: string/)
  end
end
