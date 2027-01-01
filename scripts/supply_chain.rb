#!/usr/bin/env ruby
# frozen_string_literal: true

# Supply-chain assurance for canon (moxml/canon#557):
#
#   ruby scripts/supply_chain.rb check
#   ruby scripts/supply_chain.rb notices [--write]
#   ruby scripts/supply_chain.rb sbom [--output PATH]
#
# `check` validates the third-party license policy for the resolved Ruby
# bundle and the pinned Rust native-extension crates, and verifies that
# THIRD_PARTY_NOTICES.md is in sync with the dependency set. `notices`
# renders or writes that bundle. `sbom` emits a deterministic CycloneDX
# 1.5 JSON SBOM (no timestamps; components and dependencies sorted).

require "json"

module CanonSupplyChain
  ROOT = File.expand_path("..", __dir__)
  GEMSPEC_PATH = File.join(ROOT, "canon.gemspec")
  GEMFILE_PATH = File.join(ROOT, "Gemfile")
  NOTICES_PATH = File.join(ROOT, "THIRD_PARTY_NOTICES.md")
  CARGO_LOCK_PATH = File.join(ROOT, "ext/canon_native/Cargo.lock")
  RUST_LICENSES_PATH = File.join(ROOT, "config/rust_licenses.json")
  SBOM_SPEC_VERSION = "1.5"
  PROJECT_LICENSE = "BSD-2-Clause"

  # Permissive licenses accepted by the dependency policy. Dual-licensed
  # gems whose other alternatives are copyleft pass when an array entry
  # or OR branch names an allowed license (for example diff-lcs's
  # MIT / Artistic-1.0-Perl / GPL-2.0-or-later triple).
  ALLOWED_LICENSES = %w[
    MIT Apache-2.0 BSD-2-Clause BSD-3-Clause ISC Ruby Unlicense Zlib
    Unicode-3.0 0BSD CC0-1.0 BSL-1.0 Unicode-DFS-2016 Artistic-1.0-Perl
  ].freeze

  # Evaluates an SPDX-style license expression (AND/OR/parentheses;
  # slash-separated dual formulations are accepted as OR).
  class LicenseExpression
    TOKEN_PATTERN = /\(|\)|\bAND\b|\bOR\b|\bWITH\b|[A-Za-z0-9.+-]+/

    def initialize(expression)
      @tokens = expression.to_s.gsub("/", " OR ").scan(TOKEN_PATTERN)
      @pos = 0
    end

    def allowed?
      result = parse_or
      return false if @pos != @tokens.length

      result
    end

    private

    def parse_or
      value = parse_and
      while consume?("OR")
        right = parse_and
        value ||= right
      end
      value
    end

    def parse_and
      value = parse_atom
      while consume?("AND")
        right = parse_atom
        value &&= right
      end
      value
    end

    def parse_atom
      token = @tokens[@pos]
      @pos += 1
      if token == "("
        value = parse_or
        unless consume?(")")
          raise ArgumentError, "unbalanced license expression"
        end

        return value
      end

      if peek == "WITH"
        @pos += 1
        @pos += 1
      end
      ALLOWED_LICENSES.include?(token.to_s)
    end

    def peek
      @tokens[@pos]
    end

    def consume?(token)
      return false unless peek == token

      @pos += 1
      true
    end
  end

  module_function

  def project_version
    lock = File.read(File.join(ROOT, "lib/canon/version.rb"))
    lock[/VERSION\s*=\s*"([^"]+)"/, 1] ||
      raise("cannot read Canon::VERSION")
  end

  def gemspec
    @gemspec ||= Gem::Specification.load(GEMSPEC_PATH) ||
      raise("cannot load #{GEMSPEC_PATH}")
  end

  def resolved_specs
    @resolved_specs ||= begin
      require "bundler"
      Bundler.load.specs.to_h { |spec| [spec.name, spec] }
    end
  end

  def gemfile_dependency_names
    File.readlines(GEMFILE_PATH).filter_map do |line|
      line[/^\s*gem\s+["']([^"']+)["']/, 1]
    end
  end

  def direct_runtime_names
    gemspec.runtime_dependencies.map(&:name).sort
  end

  def direct_build_names
    (gemfile_dependency_names - direct_runtime_names).sort
  end

  def closure(root_names)
    resolved = {}
    queue = root_names.dup
    until queue.empty?
      name = queue.shift
      next if resolved.key?(name) || name == "canon"

      spec = resolved_specs[name]
      if spec.nil?
        raise "dependency #{name.inspect} is not resolved in the bundle"
      end

      resolved[name] = spec
      spec.runtime_dependencies.each do |dep|
        queue << dep.name unless resolved.key?(dep.name)
      end
    end
    resolved
  end

  def runtime_specs
    closure(direct_runtime_names)
  end

  def build_specs
    runtime = runtime_specs
    closure(direct_build_names).reject { |name, _| runtime.key?(name) }
  end

  def license_violations(label, name, licenses)
    if licenses.nil? || licenses.empty?
      return ["#{label} #{name}: missing license metadata"]
    end
    return [] if licenses.any? { |license| LicenseExpression.new(license).allowed? }

    ["#{label} #{name}: disallowed license(s) #{licenses.join(', ')}"]
  end

  def rust_lock_packages
    lock = File.read(CARGO_LOCK_PATH)
    lock.scan(/\[\[package\]\]\nname = "([^"]+)"\nversion = "([^"]+)"/)
      .map { |name, version| [name, version] }
  end

  def rust_manifest
    JSON.parse(File.read(RUST_LICENSES_PATH)).fetch("packages")
  end

  def rust_entries
    manifest = rust_manifest
    by_key = manifest.to_h do |entry|
      [[entry.fetch("name"), entry.fetch("version")], entry.fetch("license")]
    end
    locked = rust_lock_packages.to_h { |key| [key, true] }
    missing = locked.keys.reject { |key| by_key.key?(key) }
    stale = by_key.keys - locked.keys
    unless missing.empty?
      raise "config/rust_licenses.json is missing Cargo.lock entries: " \
            "#{missing.map { |k| k.join(' ') }.join(', ')}"
    end
    unless stale.empty?
      raise "config/rust_licenses.json has stale entries: " \
            "#{stale.map { |k| k.join(' ') }.join(', ')}"
    end

    locked.keys.sort.map do |name, version|
      {
        name: name,
        version: version,
        license: by_key[[name, version]],
      }
    end
  end

  def license_violations_all
    violations = []
    runtime_specs.sort.each do |name, spec|
      violations.concat(license_violations("runtime gem", name, spec.licenses))
    end
    build_specs.sort.each do |name, spec|
      violations.concat(license_violations("build gem", name, spec.licenses))
    end
    rust_entries.each do |entry|
      next if LicenseExpression.new(entry[:license]).allowed?

      violations << "rust crate #{entry[:name]} #{entry[:version]}: " \
                    "disallowed license #{entry[:license]}"
    end
    violations
  end

  def homepage_for(spec)
    value = spec.homepage.to_s.strip
    return value unless value.empty?

    "https://rubygems.org/gems/#{spec.name}"
  end

  def notices_content
    runtime = runtime_specs.sort
    build = build_specs.sort
    rust = rust_entries
    lines = []
    lines << "# Third-party license notices"
    lines << ""
    lines << "canon #{project_version} is distributed under #{PROJECT_LICENSE}."
    lines << ""
    lines << "Generated by `scripts/supply_chain.rb` from `canon.gemspec`,"
    lines << "`Gemfile`, `ext/canon_native/Cargo.lock` and"
    lines << "`config/rust_licenses.json`. Do not edit by hand; regenerate with"
    lines << "`bundle exec ruby scripts/supply_chain.rb notices --write`."
    lines << ""
    lines << "Runtime and build dependency licenses are checked against the"
    lines << "allowlist in `scripts/supply_chain.rb`; all listed licenses are"
    lines << "permissive or dual-licensed with a permissive choice."
    lines << ""
    lines << "## Runtime dependencies"
    lines << ""
    lines << "| Gem | License(s) | Source |"
    lines << "|-----|------------|--------|"
    runtime.each do |name, spec|
      lines << "| `#{name}` | #{spec.licenses.join(', ')} | " \
               "#{homepage_for(spec)} |"
    end
    lines << ""
    lines << "## Development and build dependencies"
    lines << ""
    lines << "| Gem | License(s) | Source |"
    lines << "|-----|------------|--------|"
    build.each do |name, spec|
      lines << "| `#{name}` | #{spec.licenses.join(', ')} | " \
               "#{homepage_for(spec)} |"
    end
    lines << ""
    lines << "## Native extension Rust crates"
    lines << ""
    lines << "Pinned by `ext/canon_native/Cargo.lock`; license expressions are"
    lines << "recorded in `config/rust_licenses.json` and verified by the"
    lines << "supply-chain check."
    lines << ""
    lines << "| Crate | Version | License |"
    lines << "|-------|---------|---------|"
    rust.each do |entry|
      license = entry[:license].gsub("/", " OR ")
      lines << "| `#{entry[:name]}` | #{entry[:version]} | #{license} |"
    end
    lines << ""
    lines << "## Policy"
    lines << ""
    lines << "Allowed license identifiers: " \
             "#{ALLOWED_LICENSES.map { |id| "`#{id}`" }.join(', ')}."
    lines << "A dependency with multiple licenses or an `OR` expression is"
    lines << "accepted when at least one alternative is allowed; `AND`"
    lines << "expressions require every branch to be allowed. Missing license"
    lines << "metadata or a disallowed license fails `supply_chain.rb check`"
    lines << "in CI. See `docs/_references/supply-chain.adoc`."
    %(#{lines.join("\n")}\n)
  end

  def component_license_entries(licenses)
    licenses.map do |license|
      if license.match?(/\b(?:AND|OR)\b|\//)
        { "expression" => license.gsub("/", " OR ") }
      else
        { "license" => { "id" => license } }
      end
    end
  end

  def ruby_components(entries, scope)
    entries.map do |name, spec|
      purl = "pkg:gems/#{name}@#{spec.version}"
      {
        "type" => "library",
        "bom-ref" => purl,
        "name" => name,
        "version" => spec.version.to_s,
        "purl" => purl,
        "scope" => scope,
        "licenses" => component_license_entries(spec.licenses),
      }
    end
  end

  def rust_components
    rust_entries.reject { |entry| entry[:name] == "canon-native" }
      .map do |entry|
      purl = "pkg:cargo/#{entry[:name]}@#{entry[:version]}"
      {
        "type" => "library",
        "bom-ref" => purl,
        "name" => entry[:name],
        "version" => entry[:version],
        "purl" => purl,
        "licenses" => [
          { "expression" => entry[:license].gsub("/", " OR ") },
        ],
      }
    end
  end

  def sbom_hash
    version = project_version
    canon_ref = "pkg:gems/canon@#{version}"
    canon_component = {
      "type" => "library",
      "bom-ref" => canon_ref,
      "name" => "canon",
      "version" => version,
      "purl" => canon_ref,
      "licenses" => [
        { "license" => { "id" => PROJECT_LICENSE } },
      ],
    }
    runtime = ruby_components(runtime_specs.sort, "required")
    build = ruby_components(build_specs.sort, "optional")
    rust = rust_components
    components = (runtime + build + rust)
      .sort_by { |component| [component["name"], component["version"]] }
    dependencies = [canon_dependency(canon_ref)]
    (runtime + build).each do |component|
      name = component["name"]
      spec = resolved_specs[name]
      depends = spec.runtime_dependencies.map(&:name).select do |dep|
        components.any? { |item| item["name"] == dep }
      end.sort
      next if depends.empty?

      dependencies << {
        "ref" => component["bom-ref"],
        "dependsOn" => depends.map do |dep|
          target = (runtime + build).find { |item| item["name"] == dep }
          target["bom-ref"]
        end,
      }
    end
    {
      "bomFormat" => "CycloneDX",
      "specVersion" => SBOM_SPEC_VERSION,
      "version" => 1,
      "metadata" => {
        "tools" => {
          "components" => [
            {
              "type" => "application",
              "name" => "canon-supply-chain",
              "version" => version,
            },
          ],
        },
        "component" => canon_component,
      },
      "components" => components,
      "dependencies" => dependencies.sort_by { |entry| entry["ref"] },
    }
  end

  def canon_dependency(canon_ref)
    depends = direct_runtime_names.filter_map do |name|
      spec = resolved_specs[name]
      next if spec.nil?

      "pkg:gems/#{name}@#{spec.version}"
    end
    {
      "ref" => canon_ref,
      "dependsOn" => depends,
    }
  end

  def sbom_json
    %(#{JSON.pretty_generate(sbom_hash)}\n)
  end

  def check
    violations = license_violations_all
    unless violations.empty?
      raise violations.join("\n")
    end

    expected = notices_content
    unless File.exist?(NOTICES_PATH) && File.read(NOTICES_PATH) == expected
      raise "THIRD_PARTY_NOTICES.md is out of date; run " \
            "`bundle exec ruby scripts/supply_chain.rb notices --write`"
    end
    "supply-chain check OK: #{runtime_specs.length} runtime gems, " \
      "#{build_specs.length} build gems, #{rust_entries.length} Rust crates"
  end

  def run(argv)
    command = argv.first || "check"
    case command
    when "check"
      puts check
    when "notices"
      content = notices_content
      if argv.include?("--write")
        File.write(NOTICES_PATH, content)
        puts "wrote #{NOTICES_PATH}"
      else
        print content
      end
    when "sbom"
      output = option_value(argv, "--output")
      json = sbom_json
      if output
        File.write(output, json)
        puts "wrote #{output}"
      else
        print json
      end
    else
      warn "usage: supply_chain.rb [check|notices [--write]|sbom [--output PATH]]"
      exit 2
    end
  rescue StandardError => e
    warn "supply-chain: #{e.message}"
    exit 1
  end

  def option_value(argv, flag)
    index = argv.index(flag)
    return nil if index.nil?

    argv[index + 1]
  end
end

if $PROGRAM_NAME == __FILE__
  CanonSupplyChain.run(ARGV)
end
