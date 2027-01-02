# frozen_string_literal: true

require "spec_helper"

# Architecture guard for the SSOT migration (moxml/canon#556): canon's
# format access goes through the moxml faces. The guard fails when lib
# code:
#
# * requires a direct engine binding (leptris, yeptris, teptris);
# * names an engine constant (Yeptris, Teptris, Leptris) outside the
#   sanctioned low-level XML engine seams below;
# * parses or emits YAML through Psych / the stdlib YAML module instead
#   of the moxml YAML face (`Moxml::YAML`); `Psych::SyntaxError` stays
#   allowed as the error class canon normalizes parse failures to;
# * parses through Nokogiri outside the documented residual Nokogiri
#   roles (the lazy loader, the raw XML engine seam, HTML fragment
#   fallback, the fixture_ready display pretty-printers and the XSD
#   validation lane).
#
# The gemspec guard pins the dependency side: no direct yeptris/teptris
# engine gems; leptris remains the declared XML engine until moxml owns
# the engine gem dependency.
module CanonArchitectureGuard
  LIB_ROOT = File.expand_path("../../lib", __dir__)
  GEMSPEC_PATH = File.expand_path("../../canon.gemspec", __dir__)

  # Low-level XML engine seams canon keeps on the engine binding because
  # moxml has no equivalent face for them (documented in CLAUDE.md):
  # * xml/c14n.rb — native C-side C14N 1.1 (moxml exposes only the
  #   inclusive-1.0 native lane);
  # * xml/sax/moxml_driver.rb — the streaming SAX bridge over the
  #   engine's raw attribute/namespace callback shape (the moxml SAX
  #   bridge normalizes invalid namespace declarations, changing
  #   canonical bytes on the streaming lane).
  # Yeptris and Teptris are never allowed: JSON/YAML/TOML access goes
  # through the moxml faces only.
  SANCTIONED_LEPTRIS_SEAMS = %w[
    canon/xml/c14n.rb
    canon/xml/sax/moxml_driver.rb
  ].freeze

  # Nokogiri's residual roles (CLAUDE.md): files allowed to call
  # Nokogiri parsing entry points. Anything else is a new direct format
  # parse and fails the guard.
  SANCTIONED_NOKOGIRI_PARSE = %w[
    canon/comparison.rb
    canon/comparison/html_parser.rb
    canon/diff_formatter.rb
    canon/html/nokogiri_support.rb
    canon/pretty_printer/xml.rb
    canon/pretty_printer/xml_normalized.rb
    canon/validators/xml_validator.rb
    canon/xml/data_model.rb
    canon/xml/sax/nokogiri_driver.rb
    canon/xml_parsing.rb
  ].freeze

  ENGINE_REQUIRE = /\brequire\s+["'](?:leptris|yeptris|teptris)(?:\/[^"']*)?["']/
  ENGINE_CONSTANT = /\b(Yeptris|Teptris|Leptris)\b/
  STDLIB_YAML_REQUIRE = /\brequire\s+["']yaml(?:\/[^"']*)?["']/
  PSYCH_PARSE = /\bPsych\.(?:parse|parse_stream|parse_file|parse_stream_file|safe_load|load|load_file)\b/
  PSYCH_AST = /\bPsych::(?:Parser|Handler|Nodes|Visitors|ScalarScanner|ClassLoader|TreeBuilder)\b/
  YAML_PARSE = /(?<![A-Za-z0-9_:])YAML\.(?:safe_load|load|parse|parse_stream|parse_file|load_file|dump)\b/
  TO_YAML = /\.to_yaml\b/
  NOKOGIRI_PARSE = /\bNokogiri::(?:XML|HTML4?|HTML5)\b(?:\.(?:parse|fragment|load_file|new|read)\b|::(?:SAX::Parser|Reader)\b|\s*\()/

  module_function

  def code_lines(path)
    File.readlines(path, chomp: true).each_with_index.filter_map do |line, index|
      next if line.strip.empty? || line.lstrip.start_with?("#")

      [index + 1, line]
    end
  end

  def lib_files
    Dir.glob(File.join(LIB_ROOT, "**", "*.rb"))
      .map { |path| path.delete_prefix("#{LIB_ROOT}/") }
      .sort
  end

  def offenses
    found = []
    lib_files.each do |rel|
      code_lines(File.join(LIB_ROOT, rel)).each do |number, line|
        if line.match?(ENGINE_REQUIRE)
          found << "#{rel}:#{number}: direct engine require: #{line.strip}"
        end
        if line.match?(STDLIB_YAML_REQUIRE)
          found << "#{rel}:#{number}: stdlib YAML require: #{line.strip}"
        end
        line.scan(ENGINE_CONSTANT) do |(token)|
          next if token == "Leptris" && SANCTIONED_LEPTRIS_SEAMS.include?(rel)

          found << "#{rel}:#{number}: engine constant #{token}: #{line.strip}"
        end
        if line.match?(PSYCH_PARSE) || line.match?(PSYCH_AST)
          found << "#{rel}:#{number}: Psych parsing call: #{line.strip}"
        end
        if line.match?(YAML_PARSE) || line.match?(TO_YAML)
          found << "#{rel}:#{number}: stdlib YAML parsing call: #{line.strip}"
        end
        next if SANCTIONED_NOKOGIRI_PARSE.include?(rel)

        if line.match?(NOKOGIRI_PARSE)
          found << "#{rel}:#{number}: Nokogiri parsing outside the " \
                   "sanctioned seams: #{line.strip}"
        end
      end
    end
    found
  end

  def nokogiri_parse_files
    lib_files.select do |rel|
      code_lines(File.join(LIB_ROOT, rel)).any? do |_, line|
        line.match?(NOKOGIRI_PARSE)
      end
    end
  end

  def gemspec_code
    File.read(GEMSPEC_PATH).lines
      .reject { |line| line.lstrip.start_with?("#") }.join
  end
end

RSpec.describe "Canon architecture guard (moxml/canon#556)" do
  it "has no direct engine require or format parsing through Psych/YAML in lib" do
    expect(CanonArchitectureGuard.offenses).to be_empty
  end

  it "allows direct Nokogiri parsing only in the documented residual seams" do
    used = CanonArchitectureGuard.nokogiri_parse_files
    expect(used - CanonArchitectureGuard::SANCTIONED_NOKOGIRI_PARSE)
      .to be_empty
  end

  it "keeps the direct engine dependencies out of canon.gemspec" do
    gemspec = CanonArchitectureGuard.gemspec_code
    %w[yeptris teptris].each do |gem|
      declared = gemspec.match?(/add_dependency\s+["']#{gem}["']/)
      expect(declared).to be(false),
                          "canon.gemspec must not declare the direct " \
                          "engine gem #{gem}"
    end
    expect(gemspec).to match(/add_dependency\s+["']moxml["']/)
    # leptris is the declared XML engine until moxml's gemspec owns the
    # engine dependency: moxml's default adapter prefers leptris when
    # installed but does not declare it, and nokogiri is deliberately not
    # a canon dependency.
    expect(gemspec).to match(/add_dependency\s+["']leptris["']/)
  end

  it "routes YAML parsing through the moxml YAML face" do
    files = CanonArchitectureGuard.lib_files.select do |rel|
      CanonArchitectureGuard.code_lines(
        File.join(CanonArchitectureGuard::LIB_ROOT, rel),
      ).any? do |_, line|
        line.match?(/Moxml::YAML\.(?:parse|parse_stream|serialize|document)/)
      end
    end
    expect(files).to include(
      "canon/yaml_parsing.rb",
      "canon/schema/yaml_native.rb",
      "canon/digest/yaml_stream.rb",
      "canon/yaml_backend.rb",
    )
  end
end
