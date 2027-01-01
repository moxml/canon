# frozen_string_literal: true

require "json"

# Renders the published cross-runtime API parity matrix
# (docs/_references/parity-matrix.adoc) from the machine-readable
# manifest (docs/_references/parity-matrix.json, moxml/canon#455).
#
# The manifest is the source of truth: every operation canon sells, its
# status in each runtime (Ruby canon, Rust canon-rs, Python canon-py,
# TypeScript canon-ts), the public symbols that carry it, and the option
# vocabulary each runtime accepts. The rendered page is deterministic —
# regenerating from an unchanged manifest yields identical bytes — and
# `spec/canon/docs/parity_matrix_spec.rb` fails when the page drifts
# from the manifest.
class ParityMatrixReport
  MANIFEST = "docs/_references/parity-matrix.json"
  OUTPUT = "docs/_references/parity-matrix.adoc"

  # Display order of the runtime columns and detail rows.
  RUNTIME_ORDER = %w[ruby rust python typescript].freeze

  STATUS_LABELS = {
    "shipped" => "shipped",
    "in_review" => "in review",
    "planned" => "planned",
  }.freeze

  def self.load_manifest(path = MANIFEST)
    JSON.parse(File.read(path))
  end

  def self.render_file(path = MANIFEST)
    new(load_manifest(path)).render
  end

  # Writes the rendered page from the manifest; returns the output path.
  def self.write(root = Dir.pwd)
    manifest_path = File.join(root, MANIFEST)
    output_path = File.join(root, OUTPUT)
    File.write(output_path, new(load_manifest(manifest_path)).render)
    output_path
  end

  def initialize(manifest)
    @manifest = manifest
  end

  def render
    lines = []
    lines.concat(header)
    lines.concat(runtimes_table)
    lines.concat(operations_matrix)
    lines.concat(operation_detail)
    lines.concat(options_detail)
    lines.concat(surface_notation)
    lines.concat(provenance)
    "#{lines.join("\n").rstrip}\n"
  end

  private

  def meta
    @manifest.fetch("meta", {})
  end

  def runtimes
    @manifest.fetch("runtimes", {})
  end

  def operations
    @manifest.fetch("operations", [])
  end

  def options
    @manifest.fetch("options", [])
  end

  def runtime_name(key)
    runtimes.dig(key, "name") || key
  end

  def code(text)
    "`#{text}`"
  end

  def header
    [
      "= #{meta['title'] || 'Cross-runtime API parity matrix'}",
      ":toc:",
      ":toclevels: 3",
      "",
      "The canon contract has four runtimes: the Ruby `canon` gem",
      "(the reference implementation), the Rust `canon-rs` crate (the",
      "shared core), the Python `canon-py` bindings and the TypeScript",
      "`canon-ts` wrapper over the canon-rs wasm bundle. This page is the",
      "published parity matrix: every operation canon sells, its status in",
      "each runtime, the public symbols that carry it, and the option",
      "vocabulary each runtime accepts.",
      "",
      "The machine-readable manifest is `#{meta['source'] || MANIFEST}`.",
      "This page is generated from it by `scripts/parity_matrix_report.rb`",
      "(`rake parity:report`); each runtime's test suite carries a contract",
      "gate that asserts its shipped surface against the manifest",
      "(`#{meta['issue'] || 'moxml/canon#455'}`).",
      "",
      "Status key: *shipped* — released on the runtime's main branch and",
      "asserted by its contract gate; *in review* — open pull request;",
      "*planned* — tracked gap; *—* — not offered in that runtime.",
      "",
    ]
  end

  def runtimes_table
    rows = RUNTIME_ORDER.filter_map do |key|
      info = runtimes[key]
      next unless info

      [
        info["name"] || key,
        info["repo"],
        code(info["package"]),
        info["version"],
        code(info["check"]),
      ]
    end
    [
      "== Runtimes",
      "",
      "One row per runtime: its repository, package name, the version the",
      "matrix was written against, and the contract test that pins it.",
      "",
      "[cols=\"2,2,2,1,3\"]",
      "|===",
      "| Runtime | Repository | Package | Version | Contract test",
      "",
      *rows.map { |row| "| #{row.join(' | ')}" },
      "|===",
      "",
    ]
  end

  def operations_matrix
    header_row = ["Operation"] + RUNTIME_ORDER.map { |key| runtime_name(key) }
    rows = operations.map do |operation|
      cells = RUNTIME_ORDER.map do |key|
        status_cell(operation.fetch("runtimes", {})[key])
      end
      ["#{operation['name']} (#{code(operation['id'])})", *cells]
    end
    [
      "== Operations",
      "",
      "One row per operation; the status cell is the runtime's posture.",
      "The public surface behind every shipped cell is listed under",
      "<<operation-detail>>.",
      "",
      "[cols=\"3,2,2,2,2\"]",
      "|===",
      "| #{header_row.join(' | ')}",
      "",
      *rows.map { |row| "| #{row.join(' | ')}" },
      "|===",
      "",
    ]
  end

  def status_cell(entry)
    return "—" if entry.nil?

    label = STATUS_LABELS.fetch(entry["status"], entry["status"])
    ref = entry["ref"]
    ref ? "#{label} (#{ref})" : label
  end

  def public_surface(entry)
    symbols = entry["symbols"] || []
    commands = entry["commands"] || []
    parts = []
    parts << symbols.map { |symbol| code(symbol) }.join(", ") unless symbols.empty?
    unless commands.empty?
      parts << "commands: #{commands.map { |command| code(command) }.join(', ')}"
    end
    parts.empty? ? "—" : parts.join("; ")
  end

  def operation_detail
    lines = ["== Operation detail", ""]
    operations.each do |operation|
      lines << "=== #{operation['name']} (#{code(operation['id'])})"
      lines << ""
      lines << operation["summary"] if operation["summary"]
      lines << ""
      entries = operation.fetch("runtimes", {})
      rows = RUNTIME_ORDER.filter_map do |key|
        entry = entries[key]
        next unless entry

        [
          runtime_name(key),
          status_cell(entry),
          public_surface(entry),
          entry["note"] || "—",
        ]
      end
      lines << "[cols=\"1,1,3,3\"]"
      lines << "|==="
      lines << "| Runtime | Status | Public surface | Note"
      lines << ""
      rows.each { |row| lines << "| #{row.join(' | ')}" }
      lines << "|==="
      lines << ""
    end
    lines
  end

  def options_detail
    lines = ["== Options", ""]
    options.each do |option|
      lines << "=== #{option['name']} (#{code(option['id'])})"
      lines << ""
      lines << option["summary"] if option["summary"]
      lines << ""
      entries = option.fetch("runtimes", {})
      rows = RUNTIME_ORDER.filter_map do |key|
        entry = entries[key]
        next unless entry

        values = entry["values"] || []
        [
          runtime_name(key),
          status_cell(entry),
          values.empty? ? "—" : values.map { |value| code(value) }.join(", "),
          entry["note"] || "—",
        ]
      end
      lines << "[cols=\"1,1,3,3\"]"
      lines << "|==="
      lines << "| Runtime | Status | Values | Note"
      lines << ""
      rows.each { |row| lines << "| #{row.join(' | ')}" }
      lines << "|==="
      lines << ""
    end
    lines
  end

  def surface_notation
    conventions = meta.fetch("symbol_conventions", {})
    lines = [
      "== Surface notation",
      "",
      "How a symbol in the Public surface column is resolved by each",
      "runtime's contract test:",
      "",
    ]
    RUNTIME_ORDER.each do |key|
      next unless conventions[key]

      lines << "* *#{runtime_name(key)}* — #{conventions[key]}."
    end
    lines << ""
    lines
  end

  def provenance
    source = meta["source"] || MANIFEST
    generator = meta["generator"] || "scripts/parity_matrix_report.rb"
    schema = @manifest["schema_version"] || 1
    [
      "== Provenance",
      "",
      "* Manifest: `#{source}` (schema version #{schema}).",
      "* Generator: `#{generator}` — regenerate the page with `rake parity:report`.",
      "* Review gates: `spec/canon/docs/parity_matrix_spec.rb` fails when this " \
      "page drifts from the manifest; `spec/canon/parity_matrix_spec.rb` asserts " \
      "the Ruby surface against every shipped entry.",
      "* Sibling contract tests (each repository fetches the generated manifest " \
      "into its test data): `moxml/canon-rs` `tests/parity_surface.rs`, " \
      "`moxml/canon-py` `tests/test_parity_surface.py`, `moxml/canon-ts` " \
      "`test/parity.test.mjs`.",
      "",
    ]
  end
end

if $PROGRAM_NAME == __FILE__
  if ARGV.include?("--check")
    expected = ParityMatrixReport.new(ParityMatrixReport.load_manifest).render
    actual = File.read(ParityMatrixReport::OUTPUT)
    if expected == actual
      puts "#{ParityMatrixReport::OUTPUT} is in sync with #{ParityMatrixReport::MANIFEST}"
    else
      warn "#{ParityMatrixReport::OUTPUT} is out of sync with #{ParityMatrixReport::MANIFEST}; " \
           "run: rake parity:report"
      exit 1
    end
  else
    puts "wrote #{ParityMatrixReport.write}"
  end
end
