# frozen_string_literal: true

require "spec_helper"
require "canon/pretty_printer/xml"
require "canon/pretty_printer/json"
require "canon/pretty_printer/html"

# The HTML verification examples parse with Nokogiri as the
# INDEPENDENT verifier (canon's own engine checking canon's own
# formatter would be circular). Canon no longer loads Nokogiri
# transitively — require it explicitly when available.
require "nokogiri" if Canon::NokogiriLoader.available?

# Helpers for the semantic golden corpus fixtures (moxml/canon#450).
module SemanticGoldenFixtures
  DIR = "spec/fixtures/semantic_golden"

  module_function

  def manifest_path
    File.join(DIR, "manifest.yml")
  end

  def cases
    @cases ||= YAML.safe_load_file(manifest_path).fetch("cases")
  end

  def before_content(test_case)
    File.read(File.join(DIR, test_case.fetch("before")))
  end

  def after_content(test_case)
    File.read(File.join(DIR, test_case.fetch("after")))
  end
end

RSpec.describe "Fixture Files Integrity" do
  def xhtml?(content)
    content.match?(/<!DOCTYPE\s+html\s+PUBLIC.*XHTML/i) ||
      content.include?('xmlns="http://www.w3.org/1999/xhtml"')
  end

  describe "XML fixtures" do
    context "with c14n mode" do
      Dir.glob("spec/fixtures/xml/*.xml").each do |fixture_file|
        it "preserves all information in #{File.basename(fixture_file)}" do
          original_content = File.read(fixture_file)

          # Format with c14n mode
          formatted_content = Canon.format(original_content, :xml)

          # Use Canon's own XML comparison ignoring formatting and
          # attribute ORDER — XML attribute order is not information
          # (XML InfoSet: attributes are unordered), and the canonical
          # form sorts attributes (TODO.sota/03, the
          # equivalence-respect property). Information = presence +
          # values, which stays strict.
          # rubocop:disable-next Layout/LineLength
          expect(formatted_content).to be_xml_equivalent_to(original_content).with_match(structural_whitespace: :normalize, attribute_order: :ignore)
        end
      end
    end

    context "with pretty mode" do
      Dir.glob("spec/fixtures/xml/*.xml").each do |fixture_file|
        it "preserves all information in #{File.basename(fixture_file)}" do
          original_content = File.read(fixture_file)

          # Format with pretty mode
          pretty_printer = Canon::PrettyPrinter::Xml.new(indent: 2)
          formatted_content = pretty_printer.format(original_content)

          # rubocop:disable Layout/LineLength
          # Use Canon's own XML comparison with :normalize to ignore formatting differences
          expect(formatted_content).to be_xml_equivalent_to(original_content).with_match(structural_whitespace: :normalize)
          # rubocop:enable Layout/LineLength
        end
      end
    end
  end

  describe "HTML fixtures" do
    context "with c14n mode" do
      Dir.glob("spec/fixtures/html/*.html").each do |fixture_file|
        it "preserves all information in #{File.basename(fixture_file)}" do
          original_content = File.read(fixture_file)

          # Format with c14n mode
          formatted_content = Canon.format(original_content, :html)

          # Parse both with Nokogiri directly (not Canon.parse)
          if xhtml?(original_content)
            original_doc = Nokogiri::XML(original_content)
            formatted_doc = Nokogiri::XML(formatted_content)
          else
            original_doc = Nokogiri::HTML5(original_content)
            formatted_doc = Nokogiri::HTML5(formatted_content)
          end

          # Compare text content (main verification)
          expect(formatted_doc.text.gsub(/\s+/, " ").strip)
            .to eq(original_doc.text.gsub(/\s+/, " ").strip)

          # Verify structure is maintained by checking element counts
          expect(formatted_doc.css("*").length)
            .to eq(original_doc.css("*").length)
        end
      end
    end

    context "with pretty mode" do
      Dir.glob("spec/fixtures/html/*.html").each do |fixture_file|
        it "preserves all information in #{File.basename(fixture_file)}" do
          original_content = File.read(fixture_file)

          # Format with pretty mode
          pretty_printer = Canon::PrettyPrinter::Html.new(indent: 2)
          formatted_content = pretty_printer.format(original_content)

          # Parse both with Nokogiri directly (not Canon.parse)
          if xhtml?(original_content)
            original_doc = Nokogiri::XML(original_content)
            formatted_doc = Nokogiri::XML(formatted_content)
          else
            original_doc = Nokogiri::HTML5(original_content)
            formatted_doc = Nokogiri::HTML5(formatted_content)
          end

          # Compare text content (main verification)
          expect(formatted_doc.text.gsub(/\s+/, " ").strip)
            .to eq(original_doc.text.gsub(/\s+/, " ").strip)

          # Verify structure is maintained by checking element counts
          expect(formatted_doc.css("*").length)
            .to eq(original_doc.css("*").length)
        end
      end
    end
  end

  describe "JSON fixtures" do
    context "with c14n mode" do
      Dir.glob("spec/fixtures/json/*.json").each do |fixture_file|
        it "preserves all information in #{File.basename(fixture_file)}" do
          original_content = File.read(fixture_file)
          original_obj = Canon::JsonParsing.parse(original_content)

          # Format with c14n mode
          formatted_content = Canon.format(original_content, :json)
          formatted_obj = Canon::JsonParsing.parse(formatted_content)

          # Deep comparison of objects (using Ruby's JSON parser, not Canon)
          expect(formatted_obj).to eq(original_obj)
        end
      end
    end

    context "with pretty mode" do
      Dir.glob("spec/fixtures/json/*.json").each do |fixture_file|
        it "preserves all information in #{File.basename(fixture_file)}" do
          original_content = File.read(fixture_file)
          original_obj = Canon::JsonParsing.parse(original_content)

          # Format with pretty mode
          pretty_printer = Canon::PrettyPrinter::Json.new(indent: 2)
          formatted_content = pretty_printer.format(original_content)
          formatted_obj = Canon::JsonParsing.parse(formatted_content)

          # Deep comparison of objects (using Ruby's JSON parser, not Canon)
          expect(formatted_obj).to eq(original_obj)
        end
      end
    end
  end

  describe "YAML fixtures" do
    context "with c14n mode" do
      Dir.glob("spec/fixtures/yaml/*.yaml").each do |fixture_file|
        it "preserves all information in #{File.basename(fixture_file)}" do
          original_content = File.read(fixture_file)
          original_obj = YAML.safe_load(original_content)

          # Format with c14n mode
          formatted_content = Canon.format(original_content, :yaml)
          formatted_obj = YAML.safe_load(formatted_content)

          # Deep comparison of objects (using Ruby's YAML parser, not Canon)
          expect(formatted_obj).to eq(original_obj)
        end
      end
    end
  end

  describe "Round-trip idempotency" do
    context "XML files" do
      Dir.glob("spec/fixtures/xml/*.xml").take(3).each do |fixture_file|
        it "produces identical output on second format " \
           "for #{File.basename(fixture_file)}" do
          original_content = File.read(fixture_file)

          # First format
          first_formatted = Canon.format(original_content, :xml)

          # Second format
          second_formatted = Canon.format(first_formatted, :xml)

          # Should be identical
          expect(second_formatted).to eq(first_formatted)
        end
      end
    end

    context "HTML files" do
      Dir.glob("spec/fixtures/html/*.html").take(2).each do |fixture_file|
        it "produces stable output on second format " \
           "for #{File.basename(fixture_file)}" do
          original_content = File.read(fixture_file)

          # First format
          first_formatted = Canon.format(original_content, :html)

          # Second format
          second_formatted = Canon.format(first_formatted, :html)

          # Parse both with Nokogiri directly (not Canon.parse)
          if xhtml?(original_content)
            first_doc = Nokogiri::XML(first_formatted)
            second_doc = Nokogiri::XML(second_formatted)
          else
            first_doc = Nokogiri::HTML5(first_formatted)
            second_doc = Nokogiri::HTML5(second_formatted)
          end

          # Text content should be identical
          expect(second_doc.text.strip).to eq(first_doc.text.strip)
        end
      end
    end
  end

  describe "Semantic golden corpus fixtures" do
    it "lists the expected case kinds in the manifest" do
      names = SemanticGoldenFixtures.cases.map do |test_case|
        test_case.fetch("name")
      end

      expect(names).to include("move", "rename", "word-text", "word-attr")
    end

    it "references every fixture file from the manifest" do
      referenced = SemanticGoldenFixtures.cases.flat_map do |test_case|
        [test_case.fetch("before"), test_case.fetch("after")]
      end
      paths = Dir.glob(File.join(SemanticGoldenFixtures::DIR, "*.xml"))
      on_disk = paths.map { |path| File.basename(path) }

      expect(referenced.uniq.sort).to eq(on_disk.sort)
    end

    it "pairs distinct before/after documents" do
      SemanticGoldenFixtures.cases.each do |test_case|
        expect(SemanticGoldenFixtures.before_content(test_case))
          .not_to eq(SemanticGoldenFixtures.after_content(test_case)),
                  test_case.fetch("name")
      end
    end

    SemanticGoldenFixtures.cases.each do |test_case|
      it "parses and canonicalizes the #{test_case.fetch('name')} pair" do
        format = test_case.fetch("format").to_sym
        [
          SemanticGoldenFixtures.before_content(test_case),
          SemanticGoldenFixtures.after_content(test_case),
        ].each do |content|
          formatted = Canon.format(content, format)

          expect(formatted).to be_a(String)
          equivalent = Canon::Comparison.equivalent?(
            content, formatted, format: format
          )
          expect(equivalent).to be true
        end
      end
    end
  end
end
