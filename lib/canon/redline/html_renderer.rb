# frozen_string_literal: true

module Canon
  module Redline
    # Renderer for {Report}: emits a self-contained HTML5 redline report.
    #
    # The output is a single HTML document with inline CSS and no external
    # assets, no JavaScript, no timestamps, and no random identifiers, so
    # the same report inputs always produce byte-identical output.
    #
    # The report contains:
    #
    # * a summary header - change counts (total, normative, informative,
    #   formatting), dimensions, format, algorithm, and a CSS-only
    #   "normative only" toggle;
    # * a structured change list - one entry per difference with its
    #   element path (XML/HTML) or RFC 6901 JSON Pointer (JSON/YAML), the
    #   keyed member, badges, the reason, and inline +<del>+/+<ins>+
    #   word-level marks;
    # * moved blocks - semantic MOVE operations annotated with old and new
    #   paths;
    # * the document redline - a line-level diff of the two documents with
    #   word-level +<del>+/+<ins>+ marks on changed lines, rendered as a
    #   unified view (default), a side-by-side table, or both (with a
    #   CSS-only view switch).
    #
    # All document-derived text is escaped with {HtmlEscaper}; document
    # content can never introduce markup, scripts, or attributes.
    class HtmlRenderer
      STYLESHEET = <<~CSS
        :root {
          color-scheme: light dark;
          --bg: #ffffff;
          --fg: #1f2328;
          --muted: #59636e;
          --border: #d1d9e0;
          --surface: #f6f8fa;
          --ins-bg: #ccffd8;
          --ins-fg: #116329;
          --ins-soft: #e6ffec;
          --del-bg: #ffd7d5;
          --del-fg: #82071e;
          --del-soft: #ffebe9;
          --accent: #0969da;
          --mono: ui-monospace, SFMono-Regular, "SF Mono", Menlo, Consolas, "Liberation Mono", monospace;
          --sans: -apple-system, BlinkMacSystemFont, "Segoe UI", Helvetica, Arial, sans-serif;
        }
        @media (prefers-color-scheme: dark) {
          :root {
            --bg: #0d1117;
            --fg: #e6edf3;
            --muted: #8b949e;
            --border: #30363d;
            --surface: #161b22;
            --ins-bg: #1a7f37;
            --ins-fg: #dafbe1;
            --ins-soft: #12261e;
            --del-bg: #b62324;
            --del-fg: #ffebe9;
            --del-soft: #2d1214;
            --accent: #58a6ff;
          }
        }
        * { box-sizing: border-box; }
        body { margin: 0; background: var(--bg); color: var(--fg); font-family: var(--sans); line-height: 1.5; }
        .canon-redline { max-width: 1200px; margin: 0 auto; padding: 24px; }
        .report-header { border-bottom: 1px solid var(--border); padding-bottom: 16px; margin-bottom: 24px; }
        .report-header h1 { font-size: 1.5rem; margin: 0 0 8px; }
        .summary { font-size: 1rem; margin: 0 0 12px; color: var(--muted); }
        .summary[data-equivalent="true"] { color: var(--ins-fg); }
        .stats { display: flex; flex-wrap: wrap; gap: 12px; margin: 0 0 12px; }
        .stat { border: 1px solid var(--border); border-radius: 6px; padding: 6px 12px; background: var(--surface); min-width: 96px; }
        .stat dt { font-size: 0.75rem; color: var(--muted); margin: 0; text-transform: uppercase; letter-spacing: 0.04em; }
        .stat dd { font-size: 1.25rem; font-weight: 600; margin: 0; }
        .meta, .dimensions { font-size: 0.875rem; color: var(--muted); margin: 0 0 8px; }
        .dimension { display: inline-block; margin-right: 8px; }
        .dimension-count { color: var(--muted); }
        .normative-toggle { display: inline-block; margin-top: 4px; padding: 4px 10px; border: 1px solid var(--border); border-radius: 6px; cursor: pointer; font-size: 0.875rem; user-select: none; }
        .canon-normative-checkbox, .canon-view-radio { position: absolute; opacity: 0; pointer-events: none; }
        #canon-normative-only:checked ~ .canon-redline .entry:not(.is-normative) { display: none; }
        .canon-redline h2 { font-size: 1.125rem; margin: 24px 0 8px; }
        .entry-list { list-style: none; margin: 0; padding: 0; }
        .entry { border: 1px solid var(--border); border-radius: 6px; padding: 12px; margin-bottom: 12px; background: var(--surface); }
        .entry-header { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; margin-bottom: 6px; }
        .path { font-family: var(--mono); font-size: 0.8125rem; background: var(--bg); border: 1px solid var(--border); border-radius: 4px; padding: 1px 6px; word-break: break-all; }
        .badge { font-size: 0.6875rem; padding: 1px 6px; border-radius: 10px; border: 1px solid var(--border); background: var(--bg); color: var(--muted); }
        .badge-normative { color: var(--del-fg); border-color: var(--del-bg); }
        .badge-informative, .badge-formatting { color: var(--accent); border-color: var(--accent); }
        .reason { font-size: 0.875rem; color: var(--muted); margin: 0 0 8px; }
        .redline-text, .unified td.code pre, .side-by-side td pre { font-family: var(--mono); font-size: 0.8125rem; margin: 0; white-space: pre-wrap; word-break: break-word; }
        .redline-text { background: var(--bg); border: 1px solid var(--border); border-radius: 4px; padding: 8px; overflow-x: auto; }
        del { background: var(--del-bg); color: var(--del-fg); text-decoration: line-through; border-radius: 2px; }
        ins { background: var(--ins-bg); color: var(--ins-fg); text-decoration: underline; border-radius: 2px; }
        .unified { width: 100%; border-collapse: collapse; table-layout: fixed; font-family: var(--mono); font-size: 0.8125rem; border: 1px solid var(--border); }
        .unified td { padding: 1px 6px; vertical-align: top; }
        .unified td.ln { width: 3.5em; color: var(--muted); text-align: right; user-select: none; }
        .unified td.mark { width: 1.5em; text-align: center; user-select: none; color: var(--muted); }
        .unified td.code { width: auto; }
        .unified tr.row-delete td { background: var(--del-soft); }
        .unified tr.row-insert td { background: var(--ins-soft); }
        .side-by-side { width: 100%; border-collapse: collapse; table-layout: fixed; border: 1px solid var(--border); font-family: var(--mono); font-size: 0.8125rem; }
        .side-by-side th, .side-by-side td { width: 50%; padding: 2px 8px; vertical-align: top; text-align: left; border-bottom: 1px solid var(--border); }
        .side-by-side th { background: var(--surface); font-family: var(--sans); font-size: 0.8125rem; }
        .side-by-side td.old { border-right: 1px solid var(--border); }
        .side-by-side td.empty { background: var(--surface); }
        .side-by-side tr.row-delete td.old { background: var(--del-soft); }
        .side-by-side tr.row-insert td.new { background: var(--ins-soft); }
        .side-by-side tr.row-change td.old { background: var(--del-soft); }
        .side-by-side tr.row-change td.new { background: var(--ins-soft); }
        .side-by-side .ln { display: inline-block; min-width: 2.5em; color: var(--muted); user-select: none; }
        .view-switch { display: flex; gap: 8px; margin-bottom: 12px; }
        .view-switch label { cursor: pointer; padding: 4px 10px; border: 1px solid var(--border); border-radius: 6px; font-size: 0.875rem; }
        .view-toggle .view-unified, .view-toggle .view-side-by-side { display: none; }
        .view-toggle #canon-view-unified:checked ~ .view-unified { display: block; }
        .view-toggle #canon-view-side-by-side:checked ~ .view-side-by-side { display: block; }
        .no-entries { color: var(--muted); font-size: 0.875rem; }
      CSS

      # @param report [Report] the report to render
      def initialize(report)
        @report = report
      end

      # Render the report as a complete HTML document.
      #
      # @param view [Symbol] :unified, :side_by_side, or :both
      # @param title [String, nil] document title (defaults to the report
      #   title or "Canon redline report")
      # @return [String] the HTML document
      # @raise [ArgumentError] when +view+ is not a known view
      def render(view: :unified, title: nil)
        resolved_view = normalize_view(view)
        resolved_title = title || @report.title || "Canon redline report"

        lines = []
        lines << "<!DOCTYPE html>"
        lines << "<html lang=\"en\">"
        lines << render_head(resolved_title)
        lines << "<body>"
        lines << render_normative_checkbox
        lines << render_main_open(resolved_view)
        lines << render_header(resolved_title)
        lines << render_changes_section
        lines << render_moves_section
        lines << render_document_section(resolved_view)
        lines << "</main>"
        lines << "</body>"
        lines << "</html>"
        "#{lines.compact.join("\n")}\n"
      end

      private

      def normalize_view(view)
        symbol = view.to_sym
        unless Redline::VIEWS.include?(symbol)
          raise ArgumentError, "Unknown redline view: #{view.inspect}"
        end

        symbol
      end

      def escape(value)
        HtmlEscaper.escape(value)
      end

      def attr(value)
        HtmlEscaper.escape_attribute(value)
      end

      def plural(count, singular)
        count == 1 ? singular : "#{singular}s"
      end

      def render_head(title)
        [
          "<head>",
          "<meta charset=\"utf-8\">",
          "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
          "<title>#{escape(title)}</title>",
          "<style>",
          STYLESHEET.chomp,
          "</style>",
          "</head>",
        ].join("\n")
      end

      def render_normative_checkbox
        "<input class=\"canon-normative-checkbox\" type=\"checkbox\" " \
          "id=\"canon-normative-only\" " \
          "aria-label=\"Show normative changes only\">"
      end

      def render_main_open(view)
        "<main class=\"canon-redline\" " \
          "data-format=\"#{attr(@report.format)}\" " \
          "data-algorithm=\"#{attr(@report.algorithm_name)}\" " \
          "data-view=\"#{attr(view)}\" " \
          "data-equivalent=\"#{@report.equivalent?}\">"
      end

      def render_header(title)
        summary = @report.summary
        lines = []
        lines << "<header class=\"report-header\">"
        lines << "<h1>#{escape(title)}</h1>"
        lines << render_summary_line(summary)
        lines << render_stats(summary)
        lines << render_meta
        lines << render_dimensions(summary)
        lines << "<label class=\"normative-toggle\" " \
                 "for=\"canon-normative-only\">Normative only</label>"
        lines << "</header>"
        lines.join("\n")
      end

      def render_summary_line(summary)
        status = @report.equivalent? ? "Equivalent" : "Not equivalent"
        count = summary[:changes]
        changes = "#{count} #{plural(count, 'change')}"
        "<p class=\"summary\" data-equivalent=\"#{@report.equivalent?}\">" \
          "#{status} &middot; #{changes} shown</p>"
      end

      def render_stats(summary)
        stats = [
          ["changes", "Changes", summary[:changes]],
          ["normative", "Normative", summary[:normative]],
          ["informative", "Informative", summary[:informative]],
          ["formatting", "Formatting", summary[:formatting]],
        ]
        lines = ["<dl class=\"stats\">"]
        stats.each do |key, label, value|
          lines << "  <div class=\"stat stat-#{key}\">" \
                   "<dt>#{escape(label)}</dt><dd>#{value}</dd></div>"
        end
        lines << "</dl>"
        lines.join("\n")
      end

      def render_meta
        parts = ["<span class=\"meta-format\">Format: " \
                 "<strong>#{escape(@report.format_name)}</strong></span>"]
        algorithm = @report.algorithm_name
        if algorithm
          parts << "<span class=\"meta-algorithm\">Algorithm: " \
                   "<strong>#{escape(algorithm)}</strong></span>"
        end
        parts << "<span class=\"meta-show-diffs\">Showing: " \
                 "<strong>#{escape(@report.show_diffs)}</strong></span>"
        "<p class=\"meta\">#{parts.join(' &middot; ')}</p>"
      end

      def render_dimensions(summary)
        dimensions = summary[:dimensions]
        return nil if dimensions.empty?

        items = dimensions.map do |name, count|
          "<span class=\"dimension\" data-dimension=\"#{attr(name)}\">" \
            "#{escape(name)} " \
            "<span class=\"dimension-count\">(#{count})</span></span>"
        end
        "<p class=\"dimensions\"><span class=\"dimensions-label\">" \
          "Dimensions:</span> #{items.join(' ')}</p>"
      end

      def render_changes_section
        entries = @report.entries
        lines = []
        lines << "<section class=\"changes\" aria-labelledby=\"changes-heading\">"
        lines << "<h2 id=\"changes-heading\">Changes</h2>"
        if entries.empty?
          lines << "<p class=\"no-entries\">" \
                   "No structured changes to display.</p>"
        else
          lines << "<ol class=\"entry-list\">"
          entries.each { |entry| lines << render_entry(entry) }
          lines << "</ol>"
        end
        lines << "</section>"
        lines.join("\n")
      end

      def render_moves_section
        moves = @report.moves
        return nil if moves.empty?

        lines = []
        lines << "<section class=\"moved\" aria-labelledby=\"moved-heading\">"
        lines << "<h2 id=\"moved-heading\">Moved blocks</h2>"
        lines << "<ul class=\"moved-list\">"
        moves.each { |entry| lines << render_entry(entry) }
        lines << "</ul>"
        lines << "</section>"
        lines.join("\n")
      end

      def render_entry(entry)
        lines = []
        lines << "  <li #{entry_attributes(entry)}>"
        lines << render_entry_header(entry)
        if entry.reason
          lines << "    <p class=\"reason\">#{escape(entry.reason)}</p>"
        end
        redline = render_entry_redline(entry)
        lines << "    <pre class=\"redline-text\">#{redline}</pre>" if redline
        if entry.word_diff?
          lines << "    <pre class=\"word-diff\">#{render_segments(entry.word_diff.segments)}</pre>"
        end
        lines << "  </li>"
        lines.join("\n")
      end

      def entry_attributes(entry)
        classes = ["entry", "is-#{entry.kind}"]
        classes << "is-normative" if entry.normative?
        classes << "is-informative" if entry.informative?
        classes << "is-formatting" if entry.formatting?

        attrs = [
          "class=\"#{classes.join(' ')}\"",
          "data-path=\"#{attr(entry.path)}\"",
          "data-kind=\"#{attr(entry.kind)}\"",
          "data-source=\"#{attr(entry.source)}\"",
        ]
        attrs << "data-dimension=\"#{attr(entry.dimension)}\"" if entry.dimension
        attrs << "data-key=\"#{attr(entry.key)}\"" if entry.key
        attrs.join(" ")
      end

      def render_entry_header(entry)
        parts = ["<code class=\"path\">#{escape(entry.path)}</code>"]
        parts << badge("kind", entry.kind)
        parts << badge("normative", "normative") if entry.normative?
        parts << badge("informative", "informative") if entry.informative?
        parts << badge("formatting", "formatting") if entry.formatting?
        parts << badge("dimension", entry.dimension) if entry.dimension
        parts << badge("key", "key: #{entry.key}") if entry.key
        "    <div class=\"entry-header\">#{parts.join(' ')}</div>"
      end

      def badge(kind, text)
        "<span class=\"badge badge-#{kind}\">#{escape(text)}</span>"
      end

      def render_entry_redline(entry)
        if entry.marks?
          render_segments(entry.marks.segments)
        elsif entry.before || entry.after
          parts = []
          parts << "<del>#{escape(entry.before)}</del>" if entry.before
          parts << "<ins>#{escape(entry.after)}</ins>" if entry.after
          parts.join
        end
      end

      def render_document_section(view)
        lines = []
        lines << "<section class=\"document-diff\" " \
                 "aria-labelledby=\"document-heading\">"
        lines << "<h2 id=\"document-heading\">Document redline</h2>"
        lines << render_views(view)
        lines << "</section>"
        lines.join("\n")
      end

      def render_views(view)
        if view == :both
          lines = ["<div class=\"views view-toggle\">"]
          lines << render_view_switch
          lines << render_view_radios
          lines << "<div class=\"view-unified\">"
          lines << render_unified
          lines << "</div>"
          lines << "<div class=\"view-side-by-side\">"
          lines << render_side_by_side
          lines << "</div>"
          lines << "</div>"
          lines.join("\n")
        else
          css_class = view == :unified ? "view-unified" : "view-side-by-side"
          html = view == :unified ? render_unified : render_side_by_side
          "<div class=\"views\"><div class=\"#{css_class}\">\n" \
            "#{html}\n</div></div>"
        end
      end

      def render_view_switch
        "<div class=\"view-switch\">" \
          "<label for=\"canon-view-unified\">Unified</label>" \
          "<label for=\"canon-view-side-by-side\">Side-by-side</label></div>"
      end

      def render_view_radios
        [
          "<input class=\"canon-view-radio\" type=\"radio\" " \
          "name=\"canon-view\" id=\"canon-view-unified\" checked>",
          "<input class=\"canon-view-radio\" type=\"radio\" " \
          "name=\"canon-view\" id=\"canon-view-side-by-side\">",
        ].join("\n")
      end

      def render_unified
        lines = ["<table class=\"unified\">", "<tbody>"]
        @report.rows.each { |row| lines.concat(unified_rows_for(row)) }
        lines << "</tbody>"
        lines << "</table>"
        lines.join("\n")
      end

      def unified_rows_for(row)
        case row.status
        when :equal
          [unified_row("row row-equal", row.old_number, row.new_number, "",
                       escape(row.old_text))]
        when :delete
          [unified_row("row row-delete", row.old_number, nil, "-",
                       "<del>#{escape(row.old_text)}</del>")]
        when :insert
          [unified_row("row row-insert", nil, row.new_number, "+",
                       "<ins>#{escape(row.new_text)}</ins>")]
        else
          [
            unified_row("row row-delete row-change-old", row.old_number, nil,
                        "-", render_segments(row.marks.before_segments)),
            unified_row("row row-insert row-change-new", nil, row.new_number,
                        "+", render_segments(row.marks.after_segments)),
          ]
        end
      end

      def unified_row(css_classes, old_number, new_number, mark, html)
        "  <tr class=\"#{css_classes}\">" \
          "<td class=\"ln\">#{old_number}</td>" \
          "<td class=\"ln\">#{new_number}</td>" \
          "<td class=\"mark\">#{escape(mark)}</td>" \
          "<td class=\"code\"><pre>#{html}</pre></td></tr>"
      end

      def render_side_by_side
        lines = []
        lines << "<table class=\"side-by-side\">"
        lines << "<thead><tr>" \
                 "<th scope=\"col\" class=\"col-old\">Before</th>" \
                 "<th scope=\"col\" class=\"col-new\">After</th>" \
                 "</tr></thead>"
        lines << "<tbody>"
        @report.rows.each { |row| lines << side_by_side_row(row) }
        lines << "</tbody>"
        lines << "</table>"
        lines.join("\n")
      end

      def side_by_side_row(row)
        old_cell, new_cell = side_by_side_cells(row)
        "  <tr class=\"row row-#{row.status}\">#{old_cell}#{new_cell}</tr>"
      end

      def side_by_side_cells(row)
        case row.status
        when :equal
          [side_cell("old", row.old_number, escape(row.old_text)),
           side_cell("new", row.new_number, escape(row.new_text))]
        when :delete
          [side_cell("old", row.old_number,
                     "<del>#{escape(row.old_text)}</del>"),
           "<td class=\"new empty\"></td>"]
        when :insert
          ["<td class=\"old empty\"></td>",
           side_cell("new", row.new_number,
                     "<ins>#{escape(row.new_text)}</ins>")]
        else
          [side_cell("old", row.old_number,
                     render_segments(row.marks.before_segments)),
           side_cell("new", row.new_number,
                     render_segments(row.marks.after_segments))]
        end
      end

      def side_cell(side, number, html)
        "<td class=\"#{side}\"><span class=\"ln\">#{number}</span>" \
          "<pre>#{html}</pre></td>"
      end

      def render_segments(segments)
        segments.map do |segment|
          text = escape(segment.text)
          if segment.delete?
            "<del>#{text}</del>"
          elsif segment.insert?
            "<ins>#{text}</ins>"
          else
            text
          end
        end.join
      end
    end
  end
end
