# frozen_string_literal: true

module Canon
  # Change-marked diff rendering: inline word-level redline marks and a
  # self-contained side-by-side / unified HTML report.
  #
  # == Word-level change marking
  #
  # {tokenize} splits text into lossless word, whitespace, and punctuation
  # tokens; {word_diff} aligns them with a deterministic LCS and returns
  # coalesced {Segment} runs (+:equal+, +:delete+, +:insert+).
  #
  #   Canon::Redline.word_diff("Hello world", "Hello brave world")
  #   # => [#<Segment equal "Hello ">, #<Segment insert "brave ">,
  #   #     #<Segment equal "world">]
  #
  # {mark} computes a {MarkSet} for a DiffNode's before/after text and
  # attaches it to the node (+diff_node.redline+); {mark_all} marks every
  # DiffNode in a differences array.
  #
  # == HTML report
  #
  # {report} compares two documents, builds a {Report}, and renders a
  # self-contained HTML document (inline CSS, no external assets, no
  # JavaScript, deterministic bytes):
  #
  #   html = Canon::Redline.report(xml1, xml2, format: :xml)
  #   html = Canon::Redline.report(xml1, xml2, format: :xml,
  #                                view: :side_by_side)
  #   html = Canon::Redline.report(json1, json2, format: :json,
  #                                show_diffs: :normative)
  #
  # The report includes a summary header (counts, dimensions, normative-
  # only toggle), a structured change list with element paths (XML/HTML)
  # or RFC 6901 JSON Pointers (JSON/YAML), moved-block annotations, and a
  # document redline with inline +<ins>+/+<del>+ word-level marks. All
  # document content is HTML-escaped.
  #
  # For an already-computed comparison result, construct {Report}
  # directly with +comparison_result:+.
  module Redline
    autoload :ChangeEntry, "canon/redline/change_entry"
    autoload :DiffNodeMarker, "canon/redline/diff_node_marker"
    autoload :HtmlEscaper, "canon/redline/html_escaper"
    autoload :HtmlRenderer, "canon/redline/html_renderer"
    autoload :LineDiff, "canon/redline/line_diff"
    autoload :MarkSet, "canon/redline/mark_set"
    autoload :PointerPath, "canon/redline/pointer_path"
    autoload :Report, "canon/redline/report"
    autoload :Segment, "canon/redline/segment"
    autoload :SequenceDiff, "canon/redline/sequence_diff"
    autoload :Tokenizer, "canon/redline/tokenizer"
    autoload :WordDiff, "canon/redline/word_diff"

    # Supported document-redline views.
    VIEWS = %i[unified side_by_side both].freeze

    # Supported +show_diffs+ filters.
    SHOW_DIFFS_MODES = %i[all normative informative].freeze

    # Accepted CLI --report values (both emit the HTML redline report).
    REPORT_FORMATS = %w[redline html].freeze

    # Tokenize text for word-level diffing.
    #
    # @param text [String, nil] text to tokenize
    # @return [Array<String>] lossless tokens
    def self.tokenize(text)
      Tokenizer.tokenize(text)
    end

    # Compute the word-level edit script between two text strings.
    #
    # @param before [String, nil] the before text
    # @param after [String, nil] the after text
    # @return [Array<Segment>] coalesced change segments
    def self.word_diff(before, after)
      WordDiff.diff(before, after)
    end

    # Compute a word-level mark set for a before/after text pair.
    #
    # @param before [String, nil] the before text
    # @param after [String, nil] the after text
    # @return [MarkSet] the change marks
    def self.mark_text(before, after)
      MarkSet.from(before, after)
    end

    # Compute and attach word-level marks to one DiffNode.
    #
    # @param diff_node [Canon::Diff::DiffNode] the node to mark
    # @return [MarkSet] the attached marks
    def self.mark(diff_node)
      DiffNodeMarker.mark(diff_node)
    end

    # Mark every DiffNode in a differences list in place.
    #
    # @param differences [Array] differences from a comparison result
    # @return [Array] the same differences array
    def self.mark_all(differences)
      DiffNodeMarker.mark_all(differences)
    end

    # Compare two documents and render the redline HTML report.
    #
    # @param before [String] the before document
    # @param after [String] the after document
    # @param format [Symbol, String, nil] document format (:xml, :html,
    #   :json, :yaml); auto-detected from +before+ when nil
    # @param show_diffs [Symbol, String] :all, :normative, or :informative
    # @param view [Symbol, String] :unified, :side_by_side, or :both
    # @param title [String, nil] report title
    # @param match_profile [Symbol, String, nil] match profile passed to
    #   the comparison
    # @param diff_algorithm [Symbol, String, nil] comparison algorithm
    #   (:dom or :semantic)
    # @return [String] self-contained HTML report
    def self.report(before, after, format: nil, show_diffs: :all,
                    view: :unified, title: nil, match_profile: nil,
                    diff_algorithm: nil)
      resolved_format = resolve_report_format(before, format)
      result = compare(before, after, resolved_format, match_profile,
                       diff_algorithm)
      Report.new(
        before: before,
        after: after,
        format: resolved_format,
        comparison_result: result,
        show_diffs: show_diffs,
        view: view,
        title: title,
      ).to_html
    end

    # Build a {Report} from an already-computed comparison result.
    #
    # @param before [String] the before document
    # @param after [String] the after document
    # @param comparison_result [Canon::Comparison::ComparisonResult] the
    #   verbose comparison result
    # @param format [Symbol, String, nil] document format
    # @param show_diffs [Symbol, String] :all, :normative, or :informative
    # @param view [Symbol, String] :unified, :side_by_side, or :both
    # @param title [String, nil] report title
    # @return [Report] the report
    def self.report_for(before, after, comparison_result, format: nil,
                        show_diffs: :all, view: :unified, title: nil)
      Report.new(
        before: before,
        after: after,
        format: format,
        comparison_result: comparison_result,
        show_diffs: show_diffs,
        view: view,
        title: title,
      )
    end

    # Resolve the document format for a report.
    #
    # @param before [String] the before document
    # @param format [Symbol, String, nil] explicit format
    # @return [Symbol] the resolved format
    def self.resolve_report_format(before, format)
      if format
        resolved = format.to_sym
        return %i[html4 html5].include?(resolved) ? :html : resolved
      end

      detected = Canon::Comparison::FormatDetector.detect(before)
      detected == :string ? :xml : detected
    end

    # Run the comparison behind {report}.
    #
    # @param before [String] the before document
    # @param after [String] the after document
    # @param format [Symbol] document format
    # @param match_profile [Symbol, String, nil] match profile
    # @param diff_algorithm [Symbol, String, nil] comparison algorithm
    # @return [Canon::Comparison::ComparisonResult] verbose result
    # rubocop:disable-next Naming/PredicateMethod
    def self.compare(before, after, format, match_profile, diff_algorithm)
      options = { verbose: true, format: format }
      options[:match_profile] = match_profile if match_profile
      options[:diff_algorithm] = diff_algorithm if diff_algorithm
      Canon::Comparison.equivalent?(before, after, options)
    end
  end
end
