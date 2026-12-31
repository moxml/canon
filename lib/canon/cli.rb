# frozen_string_literal: true

require "thor"

module Canon
  # Command-line interface for Canon
  class Cli < Thor
    def self.exit_on_failure?
      true
    end

    desc "format FILE",
         "Canonicalize or pretty-print a file (XML, JSON, or YAML)"
    long_desc <<~DESC
      Canonicalize or pretty-print a file in XML, JSON, or YAML format.

      The format is auto-detected from the file extension (.xml, .json, .yaml, .yml),
      or can be explicitly specified with --format.

      Mode options:
      - pretty (default): Pretty-printed with indentation
      - c14n: Canonical XML 1.1 for XML, canonical form for JSON/YAML/HTML

      Examples:

        $ canon format input.xml
        $ canon format input.xml --mode pretty --indent 4
        $ canon format input.json --output output.json
        $ canon format data.xml --with-comments
        $ canon format file.txt --format xml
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
                  default: "pretty",
                  desc: "Output mode: c14n (canonical) or pretty (indented)"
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

      Preprocessing Options:
      - none: No preprocessing (default)
      - c14n: Canonicalize before comparison
      - normalize: Normalize whitespace before comparison
      - format: Pretty-print before comparison

      Examples:

        # Basic semantic comparison (uses format defaults)
        $ canon diff file1.xml file2.xml

        # Use semantic tree diff algorithm
        $ canon diff file1.xml file2.xml --diff-algorithm semantic

        # Use DOM algorithm with by-line mode
        $ canon diff file1.xml file2.xml --diff-algorithm dom --diff-mode by_line

        # Use semantic algorithm with by-object mode
        $ canon diff file1.json file2.json --diff-algorithm semantic --diff-mode by_object

        # Use match profile for test-friendly comparison
        $ canon diff file1.xml file2.xml --match-profile spec_friendly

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
                  enum: %w[xml html json yaml],
                  desc: "Format type for both files"
    method_option :format1,
                  type: :string,
                  enum: %w[xml html json yaml],
                  desc: "Format type for first file"
    method_option :format2,
                  type: :string,
                  enum: %w[xml html json yaml],
                  desc: "Format type for second file"
    method_option :profile,
                  type: :string,
                  desc: "E-invoicing profile for faceted compare: auto, ubl, " \
                        "ubl-invoice, ubl-credit-note, cii, facturx"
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
                        "ubl-credit-note, cii, facturx"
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
      conflicts. JSON and YAML are merged over RFC 6901 JSON Pointers;
      XML and HTML are merged over the element tree, with conflict paths
      as XPath/selector paths (`doc/item[2]/@status`, `doc/a/text()[1]`).
      XML and HTML inputs are normalized through the format's canonical
      form first (C14N 1.1 with comments for XML, the HTML canonical form
      for HTML), elements align by an identity attribute (`xml:id` for
      XML, `id` for HTML) with a positional fallback, and attributes
      merge as an expanded-name-keyed map.

      A conflicted merge still writes a deterministic best-effort document
      (ours wins at every conflict; every non-conflicting theirs change is
      applied) and reports each conflict.

      Conflict styles:
      - report (default): the canonical merged document; conflicts are
        listed on stderr
      - markers: the merged document followed by git conflict-marker
        blocks, one per conflict (for a git merge driver)
      - json: a JSON report { "merged", "clean", "conflicts" } for tooling

      Exit status: 0 on a clean merge, 1 when conflicts remain (and on
      errors).

      Examples:

        $ canon merge --base base.json --ours ours.json --theirs theirs.json
        $ canon merge --base b.yml --ours a.yml --theirs t.yml --output merged.yml
        $ canon merge --base b.xml --ours a.xml --theirs t.xml
        $ canon merge --base b.html --ours a.html --theirs t.html --conflict-style markers
        $ canon merge --base b.json --ours a.json --theirs t.json --conflict-style json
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
                  enum: %w[json yaml xml html],
                  desc: "Format type (json, yaml, xml or html; " \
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
    def merge
      Commands::MergeCommand.new(options).run
    end
  end
end
