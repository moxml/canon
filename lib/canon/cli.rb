# frozen_string_literal: true

require "thor"

module Canon
  # Command-line interface for Canon
  class Cli < Thor
    autoload :ComparisonOptions, "canon/cli/comparison_options"
    autoload :DiffDocument, "canon/cli/diff_document"
    autoload :DiffJson, "canon/cli/diff_json"
    autoload :DocumentFormat, "canon/cli/document_format"
    autoload :ExitCodes, "canon/cli/exit_codes"
    autoload :Failure, "canon/cli/failure"
    autoload :RecursiveDiff, "canon/cli/recursive_diff"
    autoload :SarifReport, "canon/cli/sarif_report"
    autoload :UnifiedDiff, "canon/cli/unified_diff"

    def self.exit_on_failure?
      true
    end

    # Thor exits 1 for usage errors (unknown command, unknown option,
    # malformed enum value); the exit-code contract reserves 1 for a
    # command's negative result (differences, conflicts, non-canonical
    # input) and 2 for errors — route Thor's usage errors to 2.
    def self.start(given_args = ARGV, config = {})
      config[:shell] ||= Thor::Base.shell.new
      dispatch(nil, given_args.dup, nil, config)
    rescue Thor::Error => e
      raise if config[:debug] || ENV["THOR_DEBUG"] == "1"

      config[:shell].error(e.message)
      exit ExitCodes::ERROR
    rescue Errno::EPIPE
      exit ExitCodes::SUCCESS
    end

    # `canon --version` and `canon -V` are aliases for `canon version`.
    map ["--version", "-V"] => :version

    desc "format FILE",
         "Canonicalize or pretty-print a file (XML, JSON, or YAML)"
    long_desc <<~DESC
      Canonicalize or pretty-print a file in XML, JSON, or YAML format.

      The format is auto-detected from the file extension (.xml, .json, .yaml, .yml),
      or can be explicitly specified with --format.

      Mode options:
      - pretty (default): Pretty-printed with indentation
      - c14n: Canonical XML 1.1 for XML, canonical form for JSON/YAML/HTML

      Check mode (--check) verifies that the input is already in the
      selected mode's form: it exits 0 when the file is in canonical form
      and 1 when formatting it would change it (errors exit 2). Without an
      explicit --mode, --check verifies the canonical (c14n) form; pass
      --mode pretty to check the pretty-printed form instead. A single
      trailing newline at end of file is not significant to the check.

      --in-place (-w) rewrites the input file with the formatted result
      (terminated by a newline). It writes the canonical (c14n) form by
      default — so `format --in-place` followed by `format --check`
      round-trips — and the pretty-printed form with --mode pretty.
      --stdout is the default output and is rejected together with
      --check, --in-place or --output.

      --recursive (-r) runs --check or --in-place over every file under a
      directory: relative paths sorted in byte order with "/" separators,
      symlinks skipped, hidden files included, and --ignore glob patterns
      (repeatable, same matching as `canon digest --tree`) excluding
      entries. Files whose extension names no supported format are
      skipped unless --format forces a format for every file. With --check
      each file that is not in canonical form is listed as
      `Not in canonical form: <relative path>` (silenced by --quiet).

      Exit status: 0 success / canonical, 1 not in canonical form (--check),
      2 error.

      Examples:

        $ canon format input.xml
        $ canon format input.xml --mode pretty --indent 4
        $ canon format input.json --output output.json
        $ canon format data.xml --with-comments
        $ canon format file.txt --format xml

        # Verify canonical form in CI (exit 1 when formatting would change it)
        $ canon format spec/fixture.xml --check

        # Verify the pretty-printed form instead
        $ canon format spec/fixture.xml --check --mode pretty

        # Rewrite files in place
        $ canon format spec/fixture.xml --in-place

        # Check a whole directory tree, ignoring build artifacts
        $ canon format --check --recursive fixtures/ --ignore "*.tmp"
    DESC
    method_option :format,
                  aliases: "-f",
                  type: :string,
                  enum: %w[xml json yaml html],
                  desc: "Format type (xml, json, yaml, or html)"
    method_option :mode,
                  aliases: "-m",
                  type: :string,
                  enum: %w[c14n pretty],
                  desc: "Output mode: pretty (default) or c14n (canonical)"
    method_option :indent,
                  aliases: "-i",
                  type: :numeric,
                  default: 2,
                  desc: "Indentation amount for pretty mode (default: 2)"
    method_option :indent_type,
                  type: :string,
                  enum: %w[space tab],
                  default: "space",
                  desc: "Indentation type: space or tab (default: space)"
    method_option :output,
                  aliases: "-o",
                  type: :string,
                  desc: "Output file (default: stdout)"
    method_option :with_comments,
                  aliases: "-c",
                  type: :boolean,
                  default: false,
                  desc: "Include comments in canonical XML output"
    method_option :check,
                  type: :boolean,
                  default: false,
                  desc: "Check that input is in canonical form (exit 1 when it is not)"
    method_option :in_place,
                  aliases: "-w",
                  type: :boolean,
                  default: false,
                  desc: "Rewrite the input file in place"
    method_option :stdout,
                  type: :boolean,
                  default: false,
                  desc: "Write output to stdout (default; conflicts with --check, --in-place, --output)"
    method_option :recursive,
                  aliases: "-r",
                  type: :boolean,
                  default: false,
                  desc: "Run over every file under a directory (with --check or --in-place)"
    method_option :ignore,
                  type: :array,
                  repeatable: true,
                  desc: "Glob pattern to exclude from a recursive run (repeatable)"
    method_option :quiet,
                  aliases: "-q",
                  type: :boolean,
                  default: false,
                  desc: "Suppress per-file messages (exit status carries the result)"
    def format(file)
      Commands::FormatCommand.new(options).run(file)
    end

    desc "diff FILE1 FILE2", "Compare two files semantically"
    long_desc <<~DESC
      Compare two files using semantic comparison (not text-based line diffs).

      Supports XML, HTML, JSON, and YAML formats with intelligent structural
      comparison. The format is auto-detected from file extensions, or can be
      explicitly specified with --format (for both files) or --format1 and
      --format2 (for different formats).

      Diff Algorithms:
      - dom: DOM-based positional comparison (default)
      - semantic: Tree-based semantic diff with move/insert/delete/update operations

      Diff Modes:
      - by_object: Semantic tree-based diff (default for JSON/YAML/XML)
      - by_line: Line-by-line diff (default for HTML)

      Match Profiles:
      - strict: Exact matching (all whitespace significant)
      - rendered: Mimics browser/CSS rendering (HTML default)
      - spec_friendly: Ignores formatting differences (test-friendly)
      - content_only: Ignores all structural differences

      Keyed matching (--match-by):
      Aligns XML/HTML element children by an identity attribute (@id, id,
      xml:id, @name, @key) and JSON/YAML array object items by a field path
      (id, name, metadata.name). A mid-list insertion produces one
      insert/missing diff instead of a positional cascade; reorders produce
      move diffs.

      Preprocessing Options:
      - none: No preprocessing (default)
      - c14n: Canonicalize before comparison
      - normalize: Normalize whitespace before comparison
      - format: Pretty-print before comparison

      Output formats (--output-format):
      - text (default): the human-readable diff
      - json: machine-readable diff-v1 JSON report (schema version 1)
      - unified: standard unified diff of the pretty-printed documents
      - sarif: SARIF 2.1.0 log for GitHub code scanning
      - rdf-patch: RDF Patch (TX/A/D/TC) over two N-Quads datasets
      - sparql-update: simple SPARQL Update (DELETE DATA / INSERT DATA)
        over two N-Quads datasets

      Recursive mode (--recursive DIR1 DIR2) compares two directory trees
      file by file: relative paths sorted in byte order with "/" separators,
      symlinks skipped, hidden files included, --ignore globs excluding
      entries (same matching as `canon digest --tree`). A path present in
      one tree only is reported only-in-left / only-in-right; unknown
      extensions compare as raw bytes. The report ends with the canonical
      tree digest of each side.

      Exit status: 0 equivalent, 1 differences (or missing files in
      recursive mode; --no-exit-code exits 0 on differences), 2 error.

      Examples:

        # Basic semantic comparison (uses format defaults)
        $ canon diff file1.xml file2.xml

        # Machine-readable JSON report (diff-v1)
        $ canon diff old.xml new.xml --output-format json

        # SARIF 2.1.0 for GitHub code scanning
        $ canon diff old.xml new.xml --output-format sarif > canon.sarif

        # Unified diff text of the pretty-printed documents
        $ canon diff old.xml new.xml --output-format unified

        # Compare two directory trees, ignoring build artifacts
        $ canon diff --recursive fixtures-old/ fixtures-new/ --ignore "*.tmp"

        # Exit 0 even when the documents differ (reporting mode)
        $ canon diff a.json b.json --no-exit-code

        # Use semantic tree diff algorithm
        $ canon diff file1.xml file2.xml --diff-algorithm semantic

        # Use DOM algorithm with by-line mode
        $ canon diff file1.xml file2.xml --diff-algorithm dom --diff-mode by_line

        # Use semantic algorithm with by-object mode
        $ canon diff file1.json file2.json --diff-algorithm semantic --diff-mode by_object

        # Use match profile for test-friendly comparison
        $ canon diff file1.xml file2.xml --match-profile spec_friendly

        # Align keyed XML elements by their id attribute
        $ canon diff old.xml new.xml --match-by @id

        # Align JSON array items / Kubernetes YAML lists by identity key
        $ canon diff old.json new.json --match-by id
        $ canon diff old.yaml new.yaml --match-by metadata.name

        # Schema-aware comparison (typed equality, ordering, identity,
        # annotations) against a JSON Schema or XML schema
        $ canon diff old.json new.json --schema schema.json
        $ canon diff old.xml new.xml --schema schema.xsd
        $ canon diff old.toml new.toml --schema schema.json --format toml

        # Preprocess with normalization, then compare
        $ canon diff file1.xml file2.xml --preprocessing normalize

        # Match text content flexibly but keep structural whitespace strict
        $ canon diff file1.xml file2.xml --text-content normalize --structural-whitespace strict

        # Verbose mode with detailed differences
        $ canon diff file1.json file2.json --verbose

        # Compare different formats (same structure)
        $ canon diff config.json config.yaml --format1 json --format2 yaml

        # Disable color output
        $ canon diff file1.xml file2.xml --no-color

        # Show raw file contents (for copying to specs)
        $ canon diff file1.xml file2.xml --show-raw-inputs

        # Show preprocessed contents (what was actually compared)
        $ canon diff file1.xml file2.xml --show-preprocessed-inputs

        # Show both raw and preprocessed (full trace)
        $ canon diff file1.xml file2.xml --show-raw-inputs --show-preprocessed-inputs

        # Preprocess with normalization and show what was compared
        $ canon diff file1.xml file2.xml --preprocessing normalize --show-preprocessed-inputs

        # Show raw inputs with line numbers (RSpec-style)
        $ canon diff file1.xml file2.xml --show-line-numbered-inputs

        # Verbose mode (shows all three input displays)
        $ canon diff file1.xml file2.xml --verbose

        # Self-contained HTML redline report (unified view)
        $ canon diff old.xml new.xml --report redline --output report.html

        # Side-by-side redline HTML report
        $ canon diff old.xml new.xml --report html --side-by-side --output report.html

        # Redline report showing only normative changes
        $ canon diff old.json new.json --report redline --show-diffs normative --output report.html
    DESC
    method_option :format,
                  aliases: "-f",
                  type: :string,
                  enum: %w[xml html json yaml toml nquads],
                  desc: "Format type for both files (nquads for RDF Patch/SPARQL Update output)"
    method_option :format1,
                  type: :string,
                  enum: %w[xml html json yaml toml nquads],
                  desc: "Format type for first file"
    method_option :format2,
                  type: :string,
                  enum: %w[xml html json yaml toml nquads],
                  desc: "Format type for second file"
    method_option :profile,
                  type: :string,
                  desc: "E-invoicing profile for faceted compare: auto, ubl, " \
                        "ubl-invoice, ubl-credit-note, cii, facturx, ksef-fa3"
    method_option :tolerance,
                  type: :string,
                  desc: "Monetary tolerance for --profile compare (e.g. 0.01)"
    method_option :json,
                  type: :boolean,
                  default: false,
                  desc: "Emit the --profile compare report as JSON"
    method_option :validator_command,
                  type: :string,
                  desc: "External validator command for --profile diff " \
                        "(XML on stdin)"
    method_option :exit_code,
                  type: :boolean,
                  default: true,
                  desc: "Exit 1 when documents differ (--no-exit-code exits 0 on differences)"
    method_option :output_format,
                  type: :string,
                  enum: %w[text json unified sarif rdf-patch sparql-update],
                  default: "text",
                  desc: "Output format: text, json (diff-v1), unified, sarif (SARIF 2.1.0), rdf-patch, or sparql-update"
    method_option :recursive,
                  aliases: "-r",
                  type: :boolean,
                  default: false,
                  desc: "Compare two directory trees file by file (DIR1 DIR2)"
    method_option :ignore,
                  type: :array,
                  repeatable: true,
                  desc: "Glob pattern to exclude from a recursive comparison (repeatable)"
    method_option :color,
                  type: :boolean,
                  desc: "Colorize diff output (auto-detected by default)"
    method_option :verbose,
                  aliases: "-v",
                  type: :boolean,
                  default: false,
                  desc: "Show detailed differences"
    method_option :diff_algorithm,
                  aliases: "-a",
                  type: :string,
                  enum: %w[dom semantic],
                  default: "dom",
                  desc: "Diff algorithm: dom (positional) or semantic (tree-based)"
    method_option :diff_mode,
                  type: :string,
                  enum: %w[by_line by_object],
                  desc: "Diff output mode: by_line or by_object (default: format-specific)"
    method_option :by_line,
                  type: :boolean,
                  default: false,
                  desc: "DEPRECATED: Use --diff-mode by_line instead"
    # New match options
    method_option :match_profile,
                  aliases: "-p",
                  type: :string,
                  enum: %w[strict rendered spec_friendly content_only],
                  desc: "Match profile: strict, rendered, spec_friendly, or content_only"
    method_option :match_by,
                  type: :string,
                  desc: "Identity key for keyed matching: XML/HTML attribute " \
                        "(e.g. @id, id, xml:id) or JSON/YAML/TOML field path " \
                        "(e.g. id, metadata.name)"
    method_option :schema,
                  type: :string,
                  desc: "Schema file for schema-aware comparison (XSD, DTD, " \
                        "RELAX NG or JSON Schema 2020-12)"
    method_option :schema_dialect,
                  type: :string,
                  enum: %w[auto xsd dtd relax_ng json_schema],
                  default: "auto",
                  desc: "Schema dialect override for --schema (default: auto-detect)"
    method_option :numeric_tolerance,
                  type: :string,
                  desc: "Numeric tolerance override for schema-aware typed " \
                        "values (e.g. 0.01 or absolute=0.01,relative=0.001)"
    method_option :unicode_normalization,
                  type: :string,
                  enum: %w[none nfc nfd nfkc nfkd],
                  desc: "Unicode normalization override for schema-aware " \
                        "typed string values"
    method_option :yaml_schema,
                  type: :string,
                  enum: %w[core json failsafe],
                  default: "core",
                  desc: "YAML scalar tag resolution schema for schema-aware " \
                        "YAML comparison: core, json or failsafe"
    method_option :preprocessing,
                  type: :string,
                  enum: %w[none c14n normalize format],
                  desc: "Preprocessing: none, c14n, normalize, or format"
    method_option :text_content,
                  type: :string,
                  enum: %w[strict normalize ignore],
                  desc: "Text content matching: strict, normalize, or ignore"
    method_option :structural_whitespace,
                  type: :string,
                  enum: %w[strict normalize ignore],
                  desc: "Structural whitespace matching: strict, normalize, or ignore"
    method_option :attribute_whitespace,
                  type: :string,
                  enum: %w[strict normalize ignore],
                  desc: "Attribute whitespace matching (XML/HTML only): strict, normalize, or ignore"
    method_option :attribute_order,
                  type: :string,
                  enum: %w[strict ignore],
                  desc: "Attribute ordering (XML/HTML only): strict or ignore"
    method_option :attribute_values,
                  type: :string,
                  enum: %w[strict normalize ignore],
                  desc: "Attribute value matching (XML/HTML only): strict, normalize, or ignore"
    method_option :key_order,
                  type: :string,
                  enum: %w[strict ignore],
                  desc: "Key ordering (JSON/YAML only): strict or ignore"
    method_option :comments,
                  type: :string,
                  enum: %w[strict normalize ignore],
                  desc: "Comment matching: strict, normalize, or ignore"
    method_option :whitespace_type,
                  type: :string,
                  enum: %w[strict normalize],
                  desc: "Whitespace type sensitivity: strict (default) or normalize"
    method_option :show_diffs,
                  type: :string,
                  enum: %w[all normative informative],
                  default: "all",
                  desc: "Control which diffs to display: all, normative, or informative"
    method_option :context_lines,
                  type: :numeric,
                  default: 3,
                  desc: "Number of context lines around changes (default: 3)"
    method_option :diff_grouping_lines,
                  type: :numeric,
                  desc: "Group diffs within N lines into context blocks (default: no grouping)"
    method_option :show_raw_inputs,
                  type: :boolean,
                  default: false,
                  desc: "Show raw/original file contents before diff"
    method_option :show_preprocessed_inputs,
                  type: :boolean,
                  default: false,
                  desc: "Show preprocessed contents (what was actually compared)"
    method_option :show_preprocessed_expected,
                  type: :boolean,
                  default: false,
                  desc: "Show only the EXPECTED (fixture) block in the preprocessed-inputs section"
    method_option :show_preprocessed_received,
                  type: :boolean,
                  default: false,
                  desc: "Show only the RECEIVED (actual) block in the preprocessed-inputs section"
    method_option :show_prettyprint_inputs,
                  type: :boolean,
                  default: false,
                  desc: "Show fixture-ready pretty-printed form of both inputs (no whitespace visualization)"
    method_option :show_prettyprint_expected,
                  type: :boolean,
                  default: false,
                  desc: "Show only the EXPECTED block in the fixture-ready pretty-printed section"
    method_option :show_prettyprint_received,
                  type: :boolean,
                  default: false,
                  desc: "Show only the RECEIVED block in the fixture-ready pretty-printed section"
    method_option :show_line_numbered_inputs,
                  type: :boolean,
                  default: false,
                  desc: "Show raw inputs with line numbers (RSpec-style)"
    method_option :report,
                  type: :string,
                  enum: %w[redline html],
                  desc: "Emit a self-contained HTML redline report (redline or html) instead of terminal diff"
    method_option :side_by_side,
                  type: :boolean,
                  default: false,
                  desc: "Render the redline report document view side-by-side (requires --report)"
    method_option :output,
                  aliases: "-o",
                  type: :string,
                  desc: "Write the redline report to FILE instead of stdout (requires --report)"
    def diff(file1, file2)
      if options[:profile]
        Profiles::Einvoice::Command.new(options).diff(file1, file2)
      else
        Commands::DiffCommand.new(options).run(file1, file2)
      end
    end

    desc "explain FILE1 FILE2",
         "Summarize the changes between two documents in plain language"
    long_desc <<~DESC
      Print a deterministic change summary derived strictly from canon's
      diff between FILE1 and FILE2 (XML, HTML, JSON or YAML). The
      explanation layer never changes equivalence, canonical form or
      digest results.

      The default is fully offline: the summary is generated locally with
      no network access. With --provider-endpoint URL (or the
      CANON_EXPLAIN_ENDPOINT environment variable) the structured change
      summary is POSTed to an LLM provider and the returned narrative is
      printed; CANON_EXPLAIN_MODEL and CANON_EXPLAIN_API_KEY configure
      the request. Only the structured summary is sent — never the
      documents themselves — and --redact masks the given values.

      Exit status: 0 when the documents are equivalent, 1 when they differ
      (and on errors).

      Examples:

        $ canon explain old.json new.json
        $ canon explain a.xml b.xml --profile spec_friendly
        $ canon explain a.yaml b.yaml --json
        $ canon explain old.json new.json --redact "secret-token"
        $ canon explain old.json new.json --provider-endpoint http://localhost:8080/explain
    DESC
    method_option :format,
                  aliases: "-f",
                  type: :string,
                  enum: %w[xml html json yaml],
                  desc: "Format type (auto-detected from FILE1's extension)"
    method_option :profile,
                  aliases: "-p",
                  type: :string,
                  desc: "Match profile: strict, rendered, spec_friendly, content_only"
    method_option :json,
                  type: :boolean,
                  default: false,
                  desc: "Emit the deterministic structured summary as JSON"
    method_option :provider_endpoint,
                  type: :string,
                  desc: "POST the structured summary to this LLM endpoint (opt-in)"
    method_option :redact,
                  type: :array,
                  repeatable: true,
                  desc: "Value to mask as [REDACTED] before sending or printing (repeatable)"
    def explain(file1, file2)
      Commands::ExplainCommand.new(options).run(file1, file2)
    end

    desc "patch FILE1 FILE2",
         "Emit the standard patch between two JSON, YAML or XML files " \
         "(RFC 6902 JSON Patch, RFC 5261 XML Patch)"
    long_desc <<~DESC
      Emit the patch that turns FILE1 into FILE2, in a standard format.

      Default: RFC 6902 JSON Patch over the RFC 6901 JSON Pointer model —
      add, remove, replace and move operations (re-ordered array elements
      become move operations). With --merge: RFC 7396 JSON Merge Patch
      (objects merge recursively, null deletes a member, arrays replace).
      XML files emit an RFC 5261 XML diff document — a <diff> of <add>,
      <replace> and <remove> operations with XPath selectors.

      The patch is computed over canon's canonical data model: values that
      canonicalize identically are never patched, so two documents canon
      deems equivalent yield an empty patch.

      Round trip: `canon apply FILE1 patch.json` prints the canonical form
      of FILE2.

      Examples:

        $ canon patch a.json b.json
        $ canon patch config.yml config.new.yml
        $ canon patch a.xml b.xml
        $ canon patch a.json b.json --merge
        $ canon patch a.json b.json --output patch.json
    DESC
    method_option :format,
                  aliases: "-f",
                  type: :string,
                  enum: %w[json yaml xml],
                  desc: "Format type (json, yaml or xml; auto-detected from FILE1's extension)"
    method_option :merge,
                  type: :boolean,
                  default: false,
                  desc: "Emit an RFC 7396 merge patch instead of RFC 6902 operations"
    method_option :output,
                  aliases: "-o",
                  type: :string,
                  desc: "Output file (default: stdout)"
    def patch(file1, file2)
      Commands::PatchCommand.new(options).generate(file1, file2)
    end

    desc "apply FILE PATCH",
         "Apply a patch document to a JSON, YAML or XML file and print the " \
         "canonical result"
    long_desc <<~DESC
      Apply a patch document produced by `canon patch` to FILE and print the
      canonical form of the result.

      The patch document is an RFC 6902 JSON Patch array (or, with --merge,
      an RFC 7396 merge patch object; an RFC 5261 XML diff for XML files).
      A patch operation that cannot be applied (an unresolvable pointer, an
      out-of-range index, a failed test, an unlocated selector) aborts with
      the failing operation named.

      Examples:

        $ canon apply a.json patch.json
        $ canon apply config.yml patch.yml --output result.yml
        $ canon apply a.xml patch.xml
        $ canon apply a.json merge-patch.json --merge
    DESC
    method_option :format,
                  aliases: "-f",
                  type: :string,
                  enum: %w[json yaml xml],
                  desc: "Format type (json, yaml or xml; auto-detected from FILE's extension)"
    method_option :merge,
                  type: :boolean,
                  default: false,
                  desc: "Apply an RFC 7396 merge patch instead of RFC 6902 operations"
    method_option :output,
                  aliases: "-o",
                  type: :string,
                  desc: "Output file (default: stdout)"
    def apply(file, patch_file)
      Commands::PatchCommand.new(options).apply(file, patch_file)
    end

    desc "schema-diff OLD NEW",
         "Compare two schema versions for compatibility (JSON Schema, XSD, " \
         "DTD, RELAX NG)"
    long_desc <<~DESC
      Compare two schema versions structurally and report compatibility
      changes (moxml/canon#544).

      Supported schemas:

      - JSON Schema 2020-12 (.json)
      - XSD 1.0/1.1 (.xsd, .xml)
      - DTD (.dtd)
      - RELAX NG XML syntax (.rng, .rnc)

      The dialect is detected from the documents or forced with --dialect.
      Each change carries an impact (:widening, :narrowing, :incompatible,
      :neutral or :unknown). The backward verdict reports whether instances
      valid under OLD remain valid under NEW; the forward verdict reports
      whether instances valid under NEW remain valid under OLD. Changes
      that cannot be decided soundly are reported as unknown rather than
      guessed; direction-specific application policies (producer/consumer
      rules) belong to Canon::Policy.

      Output formats:

      - unified: human-readable summary and change list (default)
      - json: result object including verdicts and granular changes
      - sarif: SARIF 2.1.0 log for code scanning

      Exit status: 0 compatible (old instances remain valid under NEW),
      1 incompatible or unknown, 2 error.

      Examples:

        $ canon schema-diff old.schema.json new.schema.json
        $ canon schema-diff old.xsd new.xsd --format json
        $ canon schema-diff old.xsd new.xsd --format sarif > schema.sarif
        $ canon schema-diff old.dtd new.dtd --output report.txt
        $ canon schema-diff old.rng new.rng --dialect relax_ng
    DESC
    method_option :format,
                  aliases: "-f",
                  type: :string,
                  enum: %w[unified json sarif],
                  default: "unified",
                  desc: "Output format: unified, json, or sarif"
    method_option :dialect,
                  type: :string,
                  enum: %w[auto json_schema xsd dtd relax_ng],
                  default: "auto",
                  desc: "Schema dialect (default: auto-detect)"
    method_option :output,
                  aliases: "-o",
                  type: :string,
                  desc: "Output file (default: stdout)"
    def schema_diff(old_file, new_file)
      exit Commands::SchemaDiffCommand.new(options).run(old_file, new_file)
    end

    desc "digest [FILE]",
         "Compute the canonical digest of a file or a directory tree"
    long_desc <<~DESC
      Compute the canonical digest of FILE — the OpenSSL hash of its
      canonical form — or of a directory tree with --tree DIR (a
      directory argument also selects tree mode).

      Formats are detected from the file extension (.xml, .html/.htm,
      .json, .yaml/.yml); use --format to override. In tree mode each
      file is detected individually and files with other extensions are
      hashed as raw bytes. A tree digest walks deterministically:
      relative paths are sorted, "/" is the path separator, symlinks
      are never followed and are skipped, hidden files are included
      unless excluded by --ignore, and empty directories do not
      contribute.

      Examples:

        $ canon digest document.xml
        $ canon digest document.json --algorithm sha512
        $ canon digest --tree fixtures/
        $ canon digest fixtures/
        $ canon digest --tree fixtures/ --ignore "*.tmp" --json
        $ canon digest document.xml --check <expected-digest>

      With --check EXPECTED the computed digest (file or tree) is compared
      with EXPECTED (hex, case-insensitive): the command exits 0 when they
      match and 1 when they differ (2 on error); --json adds the
      `expected` and `match` fields to the report.
    DESC
    method_option :format,
                  aliases: "-f",
                  type: :string,
                  enum: %w[xml json yaml html html4 html5],
                  desc: "Format type (auto-detected from the file extension by default)"
    method_option :algorithm,
                  aliases: "-a",
                  type: :string,
                  default: Canon::Digest::DEFAULT_ALGORITHM,
                  desc: "OpenSSL digest algorithm (default: sha256)"
    method_option :tree,
                  type: :string,
                  desc: "Digest the directory tree at DIR instead of a single file"
    method_option :ignore,
                  type: :array,
                  repeatable: true,
                  desc: "Glob pattern to exclude from a tree digest (repeatable)"
    method_option :json,
                  type: :boolean,
                  default: false,
                  desc: "Emit the result as JSON (tree mode includes the file manifest)"
    method_option :profile,
                  type: :string,
                  desc: "E-invoicing profile: auto, ubl, ubl-invoice, " \
                        "ubl-credit-note, cii, facturx, ksef-fa3"
    method_option :schematron_result,
                  type: :string,
                  desc: "Schematron SVRL result file to ingest with --profile"
    method_option :xsd_result,
                  type: :string,
                  desc: "XSD result file (error text or JSON) to ingest " \
                        "with --profile"
    method_option :validator_command,
                  type: :string,
                  desc: "External validator command for --profile " \
                        "(XML on stdin)"
    method_option :check,
                  type: :string,
                  desc: "Expected digest: exit 0 when the digest matches, 1 when it differs"
    def digest(file = nil)
      if options[:profile]
        Profiles::Einvoice::Command.new(options).digest(file)
      else
        Commands::DigestCommand.new(options).run(file)
      end
    end

    desc "merge",
         "Structurally merge BASE, OURS and THEIRS (JSON, YAML, XML or " \
         "HTML) with conflict reporting"
    long_desc <<~DESC
      Structurally merge two divergent edits of a common base document at
      the data-model level — not textually, so reformatting, key/attribute
      reordering and other canonical-equivalent differences are never
      conflicts. JSON, YAML and TOML are merged over RFC 6901 JSON
      Pointers; XML and HTML are merged over the element tree, with
      conflict paths as XPath/selector paths (`doc/item[2]/@status`,
      `doc/a/text()[1]`).
      XML and HTML inputs are normalized through the format's canonical
      form first (C14N 1.1 with comments for XML, the HTML canonical form
      for HTML), elements align by an identity attribute (`xml:id` for
      XML, `id` for HTML) with a positional fallback, and attributes
      merge as an expanded-name-keyed map.

      A conflicted merge still writes a deterministic best-effort document
      (ours wins at every conflict; every non-conflicting theirs change is
      applied) and reports each conflict.

      Passing --schema FILE selects schema-aware merge for JSON, YAML, TOML
      and XML: schema declarations drive ordering (xs:sequence vs xs:all),
      identity (xs:key/xs:unique/xml:id, JSON Schema/TOML hints, --match-by),
      choice/substitution conflicts, typed scalar comparison and
      defaults/fixed/required/nil handling. Conflicts carry schema_path,
      schema_type, schema_required, schema_change_kind and identity_key
      annotations (and a schema object in --conflict-style json). Schema-
      less TOML merge is supported too (it requires the TOML engine:
      the teptris gem or the native extension).

      Conflict styles:
      - report (default): the canonical merged document; conflicts are
        listed on stderr
      - markers: the merged document followed by git conflict-marker
        blocks, one per conflict (for a git merge driver)
      - json: a JSON report { "merged", "clean", "conflicts" } for tooling

      Exit status: 0 on a clean merge, 1 when conflicts remain, 2 on
      errors (usage errors, missing or malformed input).

      Examples:

        $ canon merge --base base.json --ours ours.json --theirs theirs.json
        $ canon merge --base b.yml --ours a.yml --theirs t.yml --output merged.yml
        $ canon merge --base b.xml --ours a.xml --theirs t.xml
        $ canon merge --base b.html --ours a.html --theirs t.html --conflict-style markers
        $ canon merge --base b.json --ours a.json --theirs t.json --conflict-style json
        $ canon merge --base b.json --ours a.json --theirs t.json --schema schema.json
        $ canon merge --base b.xml --ours a.xml --theirs t.xml --schema schema.xsd --conflict-style json
    DESC
    method_option :base,
                  type: :string,
                  required: true,
                  desc: "Common ancestor document (BASE)"
    method_option :ours,
                  type: :string,
                  required: true,
                  desc: "Our document (OURS)"
    method_option :theirs,
                  type: :string,
                  required: true,
                  desc: "Their document (THEIRS)"
    method_option :format,
                  aliases: "-f",
                  type: :string,
                  enum: %w[json yaml toml xml html],
                  desc: "Format type (json, yaml, toml, xml or html; " \
                        "auto-detected from the file extension)"
    method_option :output,
                  aliases: "-o",
                  type: :string,
                  desc: "Output file (default: stdout)"
    method_option :conflict_style,
                  type: :string,
                  enum: %w[report markers json],
                  default: "report",
                  desc: "Conflict output style: report, markers, or json"
    method_option :marker_size,
                  type: :numeric,
                  default: Canon::Merge::DEFAULT_MARKER_SIZE,
                  desc: "Conflict marker width for --conflict-style markers (git %L)"
    method_option :path,
                  type: :string,
                  desc: "Repository pathname hint for format detection (git %P)"
    method_option :schema,
                  type: :string,
                  desc: "Schema file for schema-aware merge (XSD, DTD, " \
                        "RELAX NG or JSON Schema 2020-12)"
    method_option :schema_dialect,
                  type: :string,
                  enum: %w[auto xsd dtd relax_ng json_schema],
                  default: "auto",
                  desc: "Schema dialect override for --schema (default: auto-detect)"
    method_option :numeric_tolerance,
                  type: :string,
                  desc: "Numeric tolerance override for schema-aware typed values"
    method_option :unicode_normalization,
                  type: :string,
                  enum: %w[none nfc nfd nfkc nfkd],
                  desc: "Unicode normalization override for schema-aware typed strings"
    method_option :yaml_schema,
                  type: :string,
                  enum: %w[core json failsafe],
                  default: "core",
                  desc: "YAML scalar tag resolution schema for schema-aware merge"
    method_option :match_by,
                  type: :string,
                  desc: "Identity key override (XML attribute or JSON/YAML/TOML field path)"
    def merge
      Commands::MergeCommand.new(options).run
    end

    desc "tracked FILE",
         "List Office tracked changes (w:ins/w:del/w:moveFrom/w:moveTo) " \
         "in a DOCX file"
    long_desc <<~DESC
      Read the WordprocessingML tracked changes in a DOCX package and
      list every w:ins, w:del, w:moveFrom and w:moveTo revision in
      document order, including paragraph-mark revisions.

      Each text line prints tab-separated fields: kind, author, date,
      path, text. `--json` emits the structured report:
      { "path", "entries": [{ "path", "kind", "text", "author", "date",
      "revision_id", "paragraph_index", "scope", "name" }], "summary" }.

      Kinds: insert, delete, move_from, move_to. Scopes: run,
      paragraph_mark.

      Exit status: 0 success, 2 error (malformed or non-DOCX input).

      Examples:

        $ canon tracked contract.docx
        $ canon tracked contract.docx --json
    DESC
    method_option :json,
                  type: :boolean,
                  default: false,
                  desc: "Emit tracked changes as JSON"
    def tracked(file)
      Commands::TrackedCommand.new(options).run(file)
    end

    desc "verify FILE",
         "Verify a signing envelope or inspect its canonical preimage"
    long_desc <<~DESC
      Inspect and verify an offline signing envelope (moxml/canon#527).

      Supported envelope types (--type; auto-detected by default):

      - auto: detect the type from the file content
      - jcs: JSON Canonicalization Scheme (RFC 8785 / OSTERA TS 1000)
      - jws: compact or JSON JWS with EdDSA, ES256/384/512, RS256/384/512
        or PS256/384/512
      - agent-card: A2A Agent Card with detached signatures
      - data-integrity: W3C Data Integrity proof (eddsa-jcs-2022,
        eddsa-rdfc-2022 and the post-quantum suites)
      - cose: COSE_Sign1 / COSE_Sign1_Tagged
      - scitt-statement: SCITT Signed Statement (RFC 9943)
      - scitt-receipt: SCITT inclusion or consistency receipt (RFC 9942)
      - c2pa: C2PA 2.2 detached claim signature (requires --payload CLAIM)

      Public keys come from --key FILE (PEM/DER, raw Ed25519 bytes, or a
      Multibase/did:key string) or --key-hex HEX (raw key bytes). Detached
      payloads, SCITT receipt roots, and C2PA claim documents come from
      --payload FILE; a .json claim file is canonicalized with
      Canon::Cose::C2pa.claim_cbor before verification.

      --json emits a machine-readable report including, where applicable,
      the verified signing preimage (preimage_hex) and decoded envelope
      fields.

      Exit status: 0 when the envelope verifies, 1 when the signature or
      payload is invalid, 2 when the input is malformed, unsupported, or
      the command cannot run.

      Examples:

        $ canon verify signed-statement.json
        $ canon verify signed.cose --type cose --key public.pem
        $ canon verify claim.c2pa --type c2pa --payload claim.cbor --key public.pem
        $ canon verify receipt.cbor --type scitt-receipt --payload root.bin --json
        $ canon verify envelope.json --type jws --key key.pem --payload payload.bin
    DESC
    method_option :type,
                  type: :string,
                  enum: %w[auto jcs jws data-integrity agent-card cose
                           scitt-statement scitt-receipt c2pa],
                  default: "auto",
                  desc: "Envelope type (default: auto)"
    method_option :key,
                  type: :string,
                  desc: "Public key file (PEM/DER, raw bytes, or Multibase text)"
    method_option :key_hex,
                  type: :string,
                  desc: "Public key as hexadecimal raw bytes"
    method_option :payload,
                  type: :string,
                  desc: "Detached payload, receipt root, or C2PA claim file"
    method_option :json,
                  type: :boolean,
                  default: false,
                  desc: "Emit the verification report as JSON"
    def verify(file)
      Commands::VerifyCommand.new(options).run(file)
    end

    desc "version",
         "Print the Canon version and the engine versions"
    long_desc <<~DESC
      Print the version of the canon gem and of the engines it runs on:
      moxml, leptris, yeptris, and nokogiri when it is installed.

      `canon --version` and `canon -V` are aliases for this command.

      Examples:

        $ canon version
        $ canon --version
        $ canon -V
        $ canon version --json
    DESC
    method_option :json,
                  type: :boolean,
                  default: false,
                  desc: "Emit the version report as JSON"
    def version
      Commands::VersionCommand.new(options).run
    end

    desc "serve",
         "Start the HTTP API service (canonicalize, digest, diff, merge, patch)"
    long_desc <<~DESC
      Start a minimal, stdlib-only HTTP/1.1 service exposing canon's
      operations as JSON endpoints (moxml/canon#483):

      - GET  /health           service status and version
      - POST /v1/canonicalize  canonical form or pretty print
      - POST /v1/digest        canonical digest
      - POST /v1/diff          semantic comparison
      - POST /v1/merge         structural three-way merge
      - POST /v1/patch         generate or apply a standard patch

      Each POST endpoint takes a JSON object body and returns JSON.
      Request bodies are limited to --max-size bytes (default 5 MB) and
      each connection carries a read/write --timeout. Malformed requests
      receive JSON error responses with proper HTTP status codes (400,
      404, 405, 408, 411, 413, 415, 422, 431, 500, 501).

      --port 0 binds an ephemeral port; the bound address is printed to
      stdout. SIGINT/SIGTERM shut the server down with a bounded grace
      period.

      Examples:

        $ canon serve
        $ canon serve --port 8080 --host 0.0.0.0
        $ canon serve --port 0 --max-size 1048576
    DESC
    method_option :host,
                  type: :string,
                  default: Canon::Server::DEFAULT_HOST,
                  desc: "Interface to bind (default: 127.0.0.1)"
    method_option :port,
                  type: :numeric,
                  default: Canon::Server::DEFAULT_PORT,
                  desc: "Port to listen on; 0 picks an ephemeral port (default: 4567)"
    method_option :max_size,
                  type: :numeric,
                  default: Canon::Server::DEFAULT_MAX_SIZE,
                  desc: "Maximum request body size in bytes (default: 5242880)"
    method_option :timeout,
                  type: :numeric,
                  default: Canon::Server::DEFAULT_TIMEOUT,
                  desc: "Per-connection read/write timeout in seconds (default: 30)"
    def serve
      Commands::ServeCommand.new(options).run
    end
  end
end
