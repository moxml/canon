# frozen_string_literal: true

require "spec_helper"
require "canon/redline"

RSpec.describe Canon::Redline do
  describe Canon::Redline::Tokenizer do
    it "splits words, whitespace runs, and punctuation characters" do
      expect(described_class.tokenize("Hello, world!")).to eq(
        ["Hello", ",", " ", "world", "!"],
      )
    end

    it "keeps whitespace runs together" do
      expect(described_class.tokenize("a  \n\tb")).to eq(["a", "  \n\t", "b"])
    end

    it "splits punctuation characters one by one" do
      expect(described_class.tokenize("-->")).to eq(["-", "-", ">"])
    end

    it "keeps unicode words as single tokens" do
      expect(described_class.tokenize("café naïve")).to eq(
        ["café", " ", "naïve"],
      )
      expect(described_class.tokenize("e\u0301t\u00e9")).to eq(
        ["e\u0301t\u00e9"],
      )
    end

    it "splits unsegmented-script characters one per token" do
      expect(described_class.tokenize("漢字abc")).to eq(["漢", "字", "abc"])
      expect(described_class.tokenize("abc漢字")).to eq(["abc", "漢", "字"])
      expect(described_class.tokenize("カタカナ")).to eq(%w[カ タ カ ナ])
    end

    it "is lossless for every input" do
      [
        "Hello, world!",
        "  a  b\n\tc  ",
        "café naïve",
        "漢字abc",
        "",
        "-->>",
        "e\u0301t\u00e9",
        "a\r\nb",
      ].each do |input|
        expect(described_class.tokenize(input).join).to eq(input)
      end
    end

    it "handles empty and nil input" do
      expect(described_class.tokenize("")).to eq([])
      expect(described_class.tokenize(nil)).to eq([])
    end

    it "classifies tokens" do
      expect(described_class.kind("hello")).to eq(:word)
      expect(described_class.kind(" ")).to eq(:space)
      expect(described_class.kind("!")).to eq(:punct)
      expect(described_class.kind("漢")).to eq(:word)
    end
  end

  describe Canon::Redline::Segment do
    it "exposes predicates and a plain hash form" do
      equal = described_class.new(operation: :equal, text: "a")
      deleted = described_class.new(operation: :delete, text: "b")
      inserted = described_class.new(operation: :insert, text: "c")

      expect(equal).to be_equal
      expect(equal).not_to be_delete
      expect(equal).not_to be_insert
      expect(equal).not_to be_changed
      expect(deleted).to be_delete
      expect(deleted).to be_changed
      expect(inserted).to be_insert
      expect(inserted).to be_changed
      expect(equal.to_h).to eq({ operation: :equal, text: "a" })
    end

    it "compares by operation and text" do
      one = described_class.new(operation: :insert, text: "x")
      two = described_class.new(operation: :insert, text: "x")
      three = described_class.new(operation: :delete, text: "x")

      expect(one).to eq(two)
      expect(one.hash).to eq(two.hash)
      expect(one).not_to eq(three)
    end

    it "rejects unknown operations" do
      expect do
        described_class.new(operation: :bogus, text: "x")
      end.to raise_error(ArgumentError, /Unknown segment operation/)
    end
  end

  describe ".tokenize and .word_diff" do
    it "exposes tokenization and word diff on the module" do
      expect(described_class.tokenize("a b")).to eq(["a", " ", "b"])
      expect(described_class.word_diff("a", "b")).to eq(
        [
          Canon::Redline::Segment.new(operation: :delete, text: "a"),
          Canon::Redline::Segment.new(operation: :insert, text: "b"),
        ],
      )
    end
  end

  describe Canon::Redline::WordDiff do
    def segments(before, after)
      described_class.diff(before, after).map do |segment|
        [segment.operation, segment.text]
      end
    end

    it "returns one equal segment for identical text" do
      expect(segments("Hello world", "Hello world")).to eq(
        [[:equal, "Hello world"]],
      )
    end

    it "marks an inserted word" do
      expect(segments("Hello world", "Hello brave world")).to eq(
        [[:equal, "Hello "], [:insert, "brave "], [:equal, "world"]],
      )
    end

    it "marks a deleted word" do
      expect(segments("Hello brave world", "Hello world")).to eq(
        [[:equal, "Hello "], [:delete, "brave "], [:equal, "world"]],
      )
    end

    it "marks a replaced word as delete then insert" do
      expect(segments("Hello world", "Hello universe")).to eq(
        [[:equal, "Hello "], [:delete, "world"], [:insert, "universe"]],
      )
    end

    it "marks punctuation changes separately from words" do
      expect(segments("Hello, world!", "Hello world!")).to eq(
        [[:equal, "Hello"], [:delete, ","], [:equal, " world!"]],
      )
    end

    it "handles unicode words" do
      expect(segments("Le café est", "Le thé est")).to eq(
        [
          [:equal, "Le "],
          [:delete, "café"],
          [:insert, "thé"],
          [:equal, " est"],
        ],
      )
    end

    it "marks changes inside unsegmented scripts at character granularity" do
      expect(segments("漢字です", "漢語です")).to eq(
        [
          [:equal, "漢"],
          [:delete, "字"],
          [:insert, "語"],
          [:equal, "です"],
        ],
      )
    end

    it "handles empty before and after strings" do
      expect(segments("", "")).to eq([])
      expect(segments("", "abc")).to eq([[:insert, "abc"]])
      expect(segments("abc", "")).to eq([[:delete, "abc"]])
    end

    it "breaks LCS ties deterministically with delete before insert" do
      expect(segments("a", "b")).to eq([[:delete, "a"], [:insert, "b"]])
      expect(segments("a b", "b a")).to eq(
        [[:delete, "a "], [:equal, "b"], [:insert, " a"]],
      )
    end

    it "reconstructs both inputs from the segments" do
      pairs = [
        ["Hello world", "Hello brave world"],
        ["Hello, world!", "Hello world!"],
        ["Le café est", "Le thé est"],
        ["漢字です", "漢語です"],
        ["a b", "b a"],
      ]
      pairs.each do |before, after|
        result = described_class.diff(before, after)
        old_text = result.reject(&:insert?).map(&:text).join
        new_text = result.reject(&:delete?).map(&:text).join

        expect(old_text).to eq(before)
        expect(new_text).to eq(after)
      end
    end

    it "is deterministic across calls" do
      first = described_class.diff("a b c", "a x c")
      second = described_class.diff("a b c", "a x c")

      expect(first).to eq(second)
    end

    it "builds marks with .marks" do
      marks = described_class.marks("Hello world", "Hello brave world")

      expect(marks).to be_a(Canon::Redline::MarkSet)
      expect(marks.insertions).to eq(["brave "])
    end
  end

  describe Canon::Redline::MarkSet do
    let(:marks) { described_class.from("Hello world", "Hello brave world") }

    it "projects segments onto each side" do
      expect(marks.before_segments.map(&:text).join).to eq("Hello world")
      expect(marks.after_segments.map(&:text).join).to eq("Hello brave world")
    end

    it "reports changes, insertions, and deletions" do
      expect(marks).to be_changed
      expect(marks.insertions).to eq(["brave "])
      expect(marks.deletions).to eq([])

      removed = described_class.from("Hello brave world", "Hello world")
      expect(removed.deletions).to eq(["brave "])
      expect(removed.insertions).to eq([])
    end

    it "reports identical text as unchanged" do
      same = described_class.from("same", "same")

      expect(same).not_to be_changed
      expect(same.deletions).to eq([])
      expect(same.insertions).to eq([])
    end

    it "exposes a plain hash form" do
      expect(marks.to_h[:before]).to eq("Hello world")
      expect(marks.to_h[:after]).to eq("Hello brave world")
      expect(marks.to_h[:segments]).to eq(
        [
          { operation: :equal, text: "Hello " },
          { operation: :insert, text: "brave " },
          { operation: :equal, text: "world" },
        ],
      )
    end
  end

  describe Canon::Redline::SequenceDiff do
    it "computes a deterministic edit script" do
      ops = described_class.edit_ops(%w[a b c], %w[a x c])

      expect(ops).to eq(
        [[:equal, "a"], [:delete, "b"], [:insert, "x"], [:equal, "c"]],
      )
    end

    it "matches common prefixes and suffixes" do
      ops = described_class.edit_ops(%w[a b c d], %w[a c d])

      expect(ops).to eq(
        [[:equal, "a"], [:delete, "b"], [:equal, "c"], [:equal, "d"]],
      )
    end

    it "falls back to a coarse script past the DP budget" do
      ops = described_class.edit_ops(%w[a b c], %w[c b a], max_cells: 1)

      expect(ops).to eq(
        [
          [:delete, "a"], [:delete, "b"], [:delete, "c"],
          [:insert, "c"], [:insert, "b"], [:insert, "a"]
        ],
      )
    end

    it "handles identical and empty sequences" do
      expect(described_class.edit_ops(%w[a b], %w[a b])).to eq(
        [[:equal, "a"], [:equal, "b"]],
      )
      expect(described_class.edit_ops([], [])).to eq([])
      expect(described_class.edit_ops(%w[a], [])).to eq([[:delete, "a"]])
    end
  end

  describe Canon::Redline::LineDiff do
    def statuses(rows)
      rows.map(&:status)
    end

    it "marks identical documents as all-equal rows" do
      rows = described_class.rows("a\nb\n", "a\nb")

      expect(statuses(rows)).to eq(%i[equal equal])
      expect(rows.map(&:old_number)).to eq([1, 2])
      expect(rows.map(&:new_number)).to eq([1, 2])
      expect(rows).to all(be_equal)
    end

    it "pairs a changed line with word-level marks" do
      rows = described_class.rows("a\nb\nc", "a\nB\nc")

      expect(statuses(rows)).to eq(%i[equal change equal])
      change = rows[1]
      expect(change.old_number).to eq(2)
      expect(change.new_number).to eq(2)
      expect(change.old_text).to eq("b")
      expect(change.new_text).to eq("B")
      expect(change.marks.insertions).to eq(["B"])
      expect(change.marks.deletions).to eq(["b"])
      expect(change).to be_change
      expect(change).to be_changed
    end

    it "marks a deleted line" do
      rows = described_class.rows("a\nb\nc", "a\nc")

      expect(statuses(rows)).to eq(%i[equal delete equal])
      expect(rows[1].old_number).to eq(2)
      expect(rows[1].new_number).to be_nil
      expect(rows[1].old_text).to eq("b")
      expect(rows[1]).to be_delete
      expect(rows[2].new_number).to eq(2)
    end

    it "marks an inserted line" do
      rows = described_class.rows("a\nc", "a\nb\nc")

      expect(statuses(rows)).to eq(%i[equal insert equal])
      expect(rows[1].old_number).to be_nil
      expect(rows[1].new_number).to eq(2)
      expect(rows[1].new_text).to eq("b")
      expect(rows[1]).to be_insert
    end

    it "pairs surplus lines in a changed hunk" do
      rows = described_class.rows("a\nb1\nb2\nz", "a\nb1x\nz")

      expect(statuses(rows)).to eq(%i[equal change delete equal])
      expect(rows[1].old_text).to eq("b1")
      expect(rows[1].new_text).to eq("b1x")
      expect(rows[2].old_text).to eq("b2")
      expect(rows[2].new_number).to be_nil
    end

    it "normalizes CRLF and trailing newlines" do
      rows = described_class.rows("a\r\nb\r\n", "a\nb\n")

      expect(statuses(rows)).to eq(%i[equal equal])
    end

    it "handles empty documents" do
      expect(described_class.rows("", "")).to eq([])

      rows = described_class.rows("", "x")
      expect(statuses(rows)).to eq([:insert])
      expect(rows.first.new_number).to eq(1)
    end

    it "produces rows that reconstruct both documents" do
      before = "a\nb\nc\nd"
      after = "a\nB\nc\ne\nf"
      rows = described_class.rows(before, after)
      old_text = rows.reject(&:empty_old?).map(&:old_text).join("\n")
      new_text = rows.reject(&:empty_new?).map(&:new_text).join("\n")

      expect(old_text).to eq(before)
      expect(new_text).to eq(after)
    end

    it "exposes a plain hash form for rows" do
      rows = described_class.rows("a\nb", "a\nB")

      expect(rows[0].to_h).to eq(
        {
          status: :equal, old_number: 1, new_number: 1,
          old_text: "a", new_text: "a", marks: nil
        },
      )
      expect(rows[1].to_h[:marks][:segments]).to eq(
        [
          { operation: :delete, text: "b" },
          { operation: :insert, text: "B" },
        ],
      )
    end
  end

  describe Canon::Redline::PointerPath do
    it "converts flattened paths to RFC 6901 JSON Pointers" do
      expect(described_class.to_pointer("a.b")).to eq("/a/b")
      expect(described_class.to_pointer("outer.inner")).to eq("/outer/inner")
      expect(described_class.to_pointer("[1]")).to eq("/1")
      expect(described_class.to_pointer("list[1]")).to eq("/list/1")
      expect(described_class.to_pointer("a[1].b")).to eq("/a/1/b")
      expect(described_class.to_pointer("")).to eq("/")
      expect(described_class.to_pointer(nil)).to eq("/")
    end

    it "escapes reference tokens per RFC 6901" do
      expect(described_class.escape("a~b")).to eq("a~0b")
      expect(described_class.escape("a/b")).to eq("a~1b")
      expect(described_class.to_pointer("a~b")).to eq("/a~0b")
    end

    it "reports the final keyed token" do
      expect(described_class.key_for("a.b")).to eq("b")
      expect(described_class.key_for("list[1]")).to eq("1")
      expect(described_class.key_for("")).to be_nil
    end
  end

  describe Canon::Redline::HtmlEscaper do
    it "escapes the five HTML metacharacters" do
      expect(described_class.escape("<a href=\"x\">&'</a>")).to eq(
        "&lt;a href=&quot;x&quot;&gt;&amp;&#39;&lt;/a&gt;",
      )
      expect(described_class.escape_attribute("\" onmouseover=\"x")).to eq(
        "&quot; onmouseover=&quot;x",
      )
    end

    it "keeps tabs and newlines and replaces disallowed control characters" do
      expect(described_class.escape("a\tb\nc")).to eq("a\tb\nc")
      expect(described_class.escape("a\u0000b")).to eq("a\uFFFDb")
    end

    it "replaces invalid UTF-8 bytes" do
      result = described_class.escape("\xFF".b)

      expect(result).to eq("\uFFFD")
      expect(result.valid_encoding?).to be(true)
    end

    it "converts non-string values" do
      expect(described_class.escape(42)).to eq("42")
      expect(described_class.escape(nil)).to eq("")
    end
  end

  describe ".mark and .mark_all" do
    it "attaches word-level marks to a DiffNode" do
      result = Canon::Comparison.equivalent?(
        "<root><item>Hello world</item></root>",
        "<root><item>Hello brave world</item></root>",
        verbose: true,
      )
      node = result.differences.first

      expect(node.redline).to be_nil

      marks = described_class.mark(node)

      expect(node.redline).to equal(marks)
      expect(marks).to be_a(Canon::Redline::MarkSet)
      expect(marks.insertions).to eq(["brave "])
      expect(marks.before_segments.map(&:text).join).to eq("Hello world")
    end

    it "marks every DiffNode in a differences list" do
      result = Canon::Comparison.equivalent?(
        "<root><item>A</item><gone>1</gone></root>",
        "<root><item>B</item></root>",
        verbose: true,
      )
      differences = result.differences
      nodes = differences.grep(Canon::Diff::DiffNode)

      expect(nodes).not_to be_empty
      expect(described_class.mark_all(differences)).to equal(differences)
      expect(nodes.map(&:redline)).to all(be_a(Canon::Redline::MarkSet))
    end

    it "leaves legacy hash differences untouched" do
      result = Canon::Comparison.equivalent?(
        '{"a":1}', '{"a":2}', verbose: true
      )
      differences = result.differences

      expect(described_class.mark_all(differences)).to equal(differences)
      expect(differences.first).to be_a(Hash)
    end
  end

  describe Canon::Redline::ChangeEntry do
    it "builds an XML text change entry from a DiffNode" do
      before = "<root>\n  <item>Hello world</item>\n</root>"
      after = "<root>\n  <item>Hello brave world</item>\n</root>"
      result = Canon::Comparison.equivalent?(before, after, verbose: true)
      node = result.differences.first

      entry = described_class.from_diff_node(node, format: :xml)

      expect(entry.kind).to eq(:update)
      expect(entry.dimension).to eq("text_content")
      expect(entry.path).to eq(node.path)
      expect(entry.key).to eq("item")
      expect(entry.before).to eq("Hello world")
      expect(entry.after).to eq("Hello brave world")
      expect(entry.marks.insertions).to eq(["brave "])
      expect(entry).to be_normative
      expect(entry).not_to be_informative
      expect(entry).not_to be_formatting
      expect(entry.source).to eq(:diff_node)
    end

    it "builds delete and insert element entries" do
      result = Canon::Comparison.equivalent?(
        "<root><gone>1</gone></root>",
        "<root><new>2</new></root>",
        verbose: true,
      )
      entries = result.differences.map do |node|
        described_class.from_diff_node(node, format: :xml)
      end

      deleted = entries.find { |entry| entry.before == "<gone>1</gone>" }
      inserted = entries.find { |entry| entry.after == "<new>2</new>" }

      expect(deleted.kind).to eq(:delete)
      expect(deleted.marks.deletions).to eq(["<gone>1</gone>"])
      expect(inserted.kind).to eq(:insert)
      expect(inserted.marks.insertions).to eq(["<new>2</new>"])
    end

    it "builds JSON entries with pointer paths and keys" do
      before = '{"a":{"b":"hello world"},"gone":1}'
      after = '{"a":{"b":"hello brave world"}}'
      result = Canon::Comparison.equivalent?(before, after, verbose: true)
      entries = result.differences.map do |diff|
        described_class.from_legacy(diff)
      end

      changed = entries.find { |entry| entry.path == "/a/b" }
      gone = entries.find { |entry| entry.path == "/gone" }

      expect(changed.key).to eq("b")
      expect(changed.kind).to eq(:update)
      expect(changed.dimension).to eq("primitives differ")
      expect(changed.before).to eq("hello world")
      expect(changed.after).to eq("hello brave world")
      expect(changed.marks.insertions).to eq(["brave "])
      expect(gone.key).to eq("gone")
      expect(gone.kind).to eq(:delete)
      expect(gone.dimension).to eq("missing hash key")
    end

    it "builds YAML entries with pointer paths" do
      result = Canon::Comparison.equivalent?(
        "z: 3\na: 1\n", "z: 4\na: 1\n", verbose: true
      )
      entry = described_class.from_legacy(result.differences.first)

      expect(entry.path).to eq("/z")
      expect(entry.key).to eq("z")
      expect(entry.before).to eq("3")
      expect(entry.after).to eq("4")
      expect(entry.marks.deletions).to eq(["3"])
      expect(entry.marks.insertions).to eq(["4"])
    end

    it "builds an HTML entry with an element-level path" do
      before = "<div><p>Hello</p></div>"
      after = "<div><p>Hello world</p></div>"
      result = Canon::Comparison.equivalent?(
        before, after, verbose: true, format: :html
      )
      entry = described_class.from_diff_node(
        result.differences.first, format: :html
      )

      expect(entry.path).to start_with("/#document")
      expect(entry.key).to eq("p")
      expect(entry.dimension).to eq("text_content")
      expect(entry.marks.insertions.join).to eq(" world")
    end

    it "builds a moved-block entry from an operation" do
      operation = Canon::TreeDiff::Operations::Operation.new(
        type: :move, old_path: "/root/a[1]", new_path: "/root/b[2]",
      )

      entry = described_class.from_operation(operation)

      expect(entry.kind).to eq(:move)
      expect(entry).to be_moved
      expect(entry.path).to eq("/root/a[1] → /root/b[2]")
      expect(entry.reason).to eq("Moved from /root/a[1] to /root/b[2]")
      expect(entry.key).to eq("a")
    end
  end

  describe Canon::Redline::Report do
    let(:xml_before) { "<root>\n  <item>Hello world</item>\n</root>" }
    let(:xml_after) { "<root>\n  <item>Hello brave world</item>\n</root>" }

    def xml_report(**options)
      result = Canon::Comparison.equivalent?(
        xml_before, xml_after, verbose: true
      )
      described_class.new(
        before: xml_before, after: xml_after, format: :xml,
        comparison_result: result, **options
      )
    end

    it "exposes entries, rows, summary, and format metadata" do
      report = xml_report

      expect(report.format).to eq(:xml)
      expect(report.format_name).to eq("XML")
      expect(report.algorithm_name).to eq("dom")
      expect(report).not_to be_equivalent
      expect(report.entries.length).to eq(1)
      expect(report.rows.map(&:status)).to eq(%i[equal change equal])

      summary = report.summary
      expect(summary[:changes]).to eq(1)
      expect(summary[:normative]).to eq(1)
      expect(summary[:informative]).to eq(0)
      expect(summary[:formatting]).to eq(0)
      expect(summary[:dimensions]).to eq({ "text_content" => 1 })
      expect(summary[:rows]).to eq(3)
      expect(summary[:changed_rows]).to eq(1)
      expect(summary[:added_rows]).to eq(0)
      expect(summary[:removed_rows]).to eq(0)
    end

    it "filters entries by show_diffs" do
      before = "<root><!-- A --><x>v</x></root>"
      after = "<root><!-- B --><x>v</x></root>"
      result = Canon::Comparison.equivalent?(
        before, after, verbose: true, match: { comments: :ignore }
      )

      all = described_class.new(
        before: before, after: after, format: :xml,
        comparison_result: result, show_diffs: :all
      )
      normative = described_class.new(
        before: before, after: after, format: :xml,
        comparison_result: result, show_diffs: :normative
      )
      informative = described_class.new(
        before: before, after: after, format: :xml,
        comparison_result: result, show_diffs: :informative
      )

      expect(all.entries.length).to eq(1)
      expect(all.entries.first.dimension).to eq("comments")
      expect(all.entries.first).to be_informative
      expect(all).to be_equivalent
      expect(normative.entries).to be_empty
      expect(normative.summary[:changes]).to eq(0)
      expect(informative.entries.length).to eq(1)
      expect(informative.summary[:informative]).to eq(1)
    end

    it "rejects unknown show_diffs and view values" do
      expect do
        described_class.new(before: "a", after: "b", show_diffs: :bogus)
      end.to raise_error(ArgumentError, /Unknown show_diffs/)
      expect do
        described_class.new(before: "a", after: "b", view: :bogus)
      end.to raise_error(ArgumentError, /Unknown redline view/)
    end

    it "collects moved blocks from semantic operations" do
      operation = Canon::TreeDiff::Operations::Operation.new(
        type: :move, old_path: "/root/a[1]", new_path: "/root/b[2]",
      )
      result = Canon::Comparison::ComparisonResult.new(
        differences: [],
        preprocessed_strings: ["<root><a>1</a></root>",
                               "<root><b>1</b></root>"],
        format: :xml,
        match_options: { tree_diff_operations: [operation] },
      )
      report = described_class.new(
        before: "<root><a>1</a></root>",
        after: "<root><b>1</b></root>",
        format: :xml,
        comparison_result: result,
      )

      expect(report.moves.length).to eq(1)
      expect(report.moves.first.kind).to eq(:move)
      expect(report.summary[:changes]).to eq(1)
      expect(report.summary[:dimensions]).to eq({ "move" => 1 })
      expect(report.to_html).to include("Moved blocks")
    end

    it "derives the format from the comparison result or documents" do
      result = Canon::Comparison.equivalent?(
        '{"a":1}', '{"a":2}', verbose: true
      )
      report = described_class.new(
        before: '{"a":1}', after: '{"a":2}', comparison_result: result,
      )

      expect(report.format).to eq(:json)
      expect(report.format_name).to eq("JSON")

      detected = described_class.new(before: "<r/>", after: "<r/>")

      expect(detected.format).to eq(:xml)
      expect(
        described_class.new(before: "a", after: "b", format: :html4).format,
      ).to eq(:html)
    end

    it "works without a comparison result" do
      report = described_class.new(
        before: "a\nb", after: "a\nB", format: :xml,
      )

      expect(report.entries).to be_empty
      expect(report.rows.map(&:status)).to eq(%i[equal change])
      expect(report).not_to be_equivalent
      expect(report.to_html).to include("Document redline")
    end

    it "reports equivalent documents" do
      report = described_class.new(
        before: "<r/>", after: "<r/>", format: :xml,
      )

      expect(report).to be_equivalent
      expect(report.rows.map(&:status)).to eq([:equal])
      expect(report.summary[:changes]).to eq(0)
    end

    it "exposes a deterministic structured hash" do
      first = xml_report.to_h
      second = xml_report.to_h

      expect(first).to eq(second)
      expect(first.keys).to eq(
        %i[format algorithm equivalent title view show_diffs summary entries
           moves rows],
      )
      expect(first[:entries].first[:path]).to eq(
        "/#document[0]/root[0]/item[0]/item/text()[0]",
      )
      expect(first[:rows].map { |row| row[:status] }).to eq(
        %i[equal change equal],
      )
    end
  end

  describe "HTML report" do
    let(:xml_before) do
      "<root>\n  <item>Hello world</item>\n  <gone>1</gone>\n</root>"
    end
    let(:xml_after) { "<root>\n  <item>Hello brave world</item>\n</root>" }

    def report_html(**options)
      described_class.report(
        xml_before, xml_after, format: :xml, **options
      )
    end

    it "is a complete self-contained HTML document" do
      html = report_html

      expect(html).to start_with("<!DOCTYPE html>\n")
      expect(html).to include("<html lang=\"en\">")
      expect(html).to include("<meta charset=\"utf-8\">")
      expect(html).to include("<title>Canon redline report</title>")
      expect(html).to include("<style>")
      expect(html).to include("<main class=\"canon-redline\"")
      expect(html).to end_with("</html>\n")
      expect(html).not_to match(/<script/i)
      expect(html).not_to include("<link")
      expect(html).not_to include(" src=")
      expect(html).not_to match(%r{https?://})
    end

    it "renders the summary header with counts and dimensions" do
      html = report_html

      expect(html).to include("<header class=\"report-header\">")
      expect(html).to include("<div class=\"stat stat-changes\">" \
                              "<dt>Changes</dt><dd>2</dd></div>")
      expect(html).to include("<div class=\"stat stat-normative\">" \
                              "<dt>Normative</dt><dd>2</dd></div>")
      expect(html).to include("data-dimension=\"text_content\"")
      expect(html).to include("data-dimension=\"element_structure\"")
      expect(html).to include("Format: <strong>XML</strong>")
      expect(html).to include("Algorithm: <strong>dom</strong>")
      expect(html).to include("Showing: <strong>all</strong>")
    end

    it "renders a CSS-only normative-only toggle" do
      html = report_html

      expect(html).to include("id=\"canon-normative-only\"")
      expect(html).to include("for=\"canon-normative-only\"")
      expect(html).to include(
        "#canon-normative-only:checked ~ .canon-redline " \
        ".entry:not(.is-normative)",
      )
    end

    it "marks up changed values with inline ins and del elements" do
      html = described_class.report(
        "<root><item>Hello world</item></root>",
        "<root><item>Hello universe</item></root>",
        format: :xml,
      )

      expect(html).to include(
        "<pre class=\"redline-text\">Hello " \
        "<del>world</del><ins>universe</ins></pre>",
      )
    end

    it "renders the structured change list with element paths and keys" do
      html = report_html

      expect(html).to include("<section class=\"changes\"")
      expect(html).to include(
        "data-path=\"/#document[0]/root[0]/item[0]/item/text()[0]\"",
      )
      expect(html).to include("data-kind=\"update\"")
      expect(html).to include("data-key=\"item\"")
      expect(html).to include("key: item")
      expect(html).to include("<span class=\"badge badge-normative\">" \
                              "normative</span>")
      expect(html).to include("<code class=\"path\">")
      expect(html).to include("<pre class=\"redline-text\">Hello " \
                              "<ins>brave </ins>world</pre>")
    end

    it "renders JSON pointer paths and keys for JSON documents" do
      html = described_class.report(
        '{"a":{"b":"hello world"}}',
        '{"a":{"b":"hello brave world"}}',
        format: :json,
      )

      expect(html).to include("data-path=\"/a/b\"")
      expect(html).to include("data-key=\"b\"")
      expect(html).to include("key: b")
      expect(html).to include("<pre class=\"redline-text\">hello " \
                              "<ins>brave </ins>world</pre>")
    end

    it "renders YAML documents with pointer paths" do
      html = described_class.report(
        "z: 3\na: 1\n", "z: 4\na: 1\n", format: :yaml
      )

      expect(html).to include("data-path=\"/z\"")
      expect(html).to include("data-key=\"z\"")
      expect(html).to include(
        "<pre class=\"redline-text\"><del>3</del><ins>4</ins></pre>",
      )
    end

    it "renders HTML documents with element-level paths" do
      html = described_class.report(
        "<div><p>Hello</p></div>",
        "<div><p>Hello world</p></div>",
        format: :html,
      )

      expect(html).to include("data-format=\"html\"")
      expect(html).to include("data-path=\"/#document[0]/div[0]/p[0]")
      expect(html).to include("data-key=\"p\"")
      expect(html).to include("data-dimension=\"text_content\"")
    end

    describe "document redline views" do
      it "renders a unified view by default" do
        html = report_html

        expect(html).to include("data-view=\"unified\"")
        expect(html).to include("<table class=\"unified\">")
        expect(html).to include("class=\"row row-equal\"")
        expect(html).to include("class=\"row row-delete row-change-old\"")
        expect(html).to include("class=\"row row-insert row-change-new\"")
        expect(html).not_to include("<table class=\"side-by-side\">")
        expect(html).not_to include("id=\"canon-view-")
      end

      it "marks word changes inside unified change rows" do
        html = described_class.report(
          "<root><item>Hello world</item></root>",
          "<root><item>Hello brave world</item></root>",
          format: :xml,
          view: :unified,
        )

        expect(html).to include(
          "<td class=\"code\"><pre>&lt;root&gt;&lt;item&gt;Hello " \
          "world&lt;/item&gt;&lt;/root&gt;</pre></td>",
        )
        expect(html).to include(
          "<td class=\"code\"><pre>&lt;root&gt;&lt;item&gt;Hello " \
          "<ins>brave </ins>world&lt;/item&gt;&lt;/root&gt;</pre></td>",
        )
      end

      it "renders a side-by-side table" do
        html = report_html(view: :side_by_side)

        expect(html).to include("data-view=\"side_by_side\"")
        expect(html).to include("<table class=\"side-by-side\">")
        expect(html).to include(
          "<th scope=\"col\" class=\"col-old\">Before</th>",
        )
        expect(html).to include(
          "<th scope=\"col\" class=\"col-new\">After</th>",
        )
        expect(html).to include("class=\"row row-change\"")
        expect(html).to include("<td class=\"old\"><span class=\"ln\">2" \
                                "</span><pre>")
        expect(html).to include("<td class=\"new\"><span class=\"ln\">2" \
                                "</span><pre>")
        expect(html).not_to include("<table class=\"unified\">")
      end

      it "aligns deleted and inserted rows with empty placeholder cells" do
        html = described_class.report(
          "a\nb\nc\n", "a\nc\nz\n", format: :xml, view: :side_by_side
        )

        expect(html).to include(
          "<tr class=\"row row-delete\"><td class=\"old\">" \
          "<span class=\"ln\">2</span><pre><del>b</del></pre></td>" \
          "<td class=\"new empty\"></td></tr>",
        )
        expect(html).to include(
          "<tr class=\"row row-insert\"><td class=\"old empty\"></td>" \
          "<td class=\"new\"><span class=\"ln\">3</span>" \
          "<pre><ins>z</ins></pre></td></tr>",
        )
      end

      it "renders both views with a CSS-only view switch" do
        html = report_html(view: :both)

        expect(html).to include("class=\"views view-toggle\"")
        expect(html).to include("id=\"canon-view-unified\" checked")
        expect(html).to include("id=\"canon-view-side-by-side\"")
        expect(html).to include(
          ".view-toggle #canon-view-unified:checked ~ .view-unified",
        )
        expect(html).to include("<table class=\"unified\">")
        expect(html).to include("<table class=\"side-by-side\">")
      end

      it "rejects an unknown view rendered directly" do
        report = described_class::Report.new(
          before: "a", after: "b", format: :xml,
        )

        expect do
          Canon::Redline::HtmlRenderer.new(report).render(view: :bogus)
        end.to raise_error(ArgumentError, /Unknown redline view/)
      end
    end

    describe "escaping untrusted content" do
      it "escapes script-like document text" do
        before = "<r><x>&lt;script&gt;alert(1)&lt;/script&gt;</x></r>"
        after = "<r><x>&lt;script&gt;alert(2)&lt;/script&gt;</x></r>"
        html = described_class.report(before, after, format: :xml)

        expect(html.downcase).not_to include("<script")
        expect(html).to include("&lt;script&gt;alert(1)&lt;/script&gt;")
        expect(html).to include("&lt;script&gt;alert(2)&lt;/script&gt;")
      end

      it "escapes quotes in attribute values and reasons" do
        before = "<r a=\"&quot; onmouseover=&quot;x\"/>"
        after = "<r a=\"&quot; onmouseover=&quot;y\"/>"
        html = described_class.report(before, after, format: :xml)

        expect(html).to include("&quot; onmouseover=&quot;")
        expect(html).not_to include(" onmouseover=\"")
      end

      it "escapes the report title" do
        html = described_class.report(
          "<r><a>1</a></r>", "<r><a>2</a></r>",
          format: :xml, title: "</title><script>alert(1)</script>"
        )

        expect(html).to include(
          "<title>&lt;/title&gt;&lt;script&gt;alert(1)&lt;/script&gt;</title>",
        )
        expect(html.downcase).not_to include("<script")
      end

      it "escapes content that looks like closing style or pre tags" do
        before = "<r><x>&lt;/pre&gt;&lt;/style&gt;&lt;img src=x&gt;</x></r>"
        after = "<r><x>&lt;/pre&gt;&lt;/style&gt;&lt;img src=y&gt;</x></r>"
        html = described_class.report(before, after, format: :xml)

        expect(html).not_to include("</style><img")
        expect(html).to include("&lt;/pre&gt;&lt;/style&gt;&lt;img src=")
        expect(html).to include("&lt;/pre&gt;&lt;/style&gt;")
      end
    end

    it "is deterministic across calls" do
      first = report_html(view: :both)
      second = report_html(view: :both)

      expect(first).to eq(second)
      expect(described_class.report(xml_before, xml_after, format: :xml,
                                                           view: :both)).to eq(first)
    end

    it "renders equivalent documents with zero changes" do
      html = described_class.report("<r><a>1</a></r>", "<r><a>1</a></r>",
                                    format: :xml)

      expect(html).to include("data-equivalent=\"true\"")
      expect(html).to include("Equivalent")
      expect(html).to include("No structured changes to display.")
      expect(html).to include("class=\"row row-equal\"")
    end

    it "renders reports for JSON, YAML, and HTML via the public API" do
      json_html = described_class.report(
        '{"a":1}', '{"a":2}', format: :json
      )
      yaml_html = described_class.report("a: 1\n", "a: 2\n", format: :yaml)
      html_html = described_class.report(
        "<div><p>x</p></div>", "<div><p>y</p></div>", format: :html
      )

      reports = [json_html, yaml_html, html_html]
      expect(reports).to all(start_with("<!DOCTYPE html>\n"))
      expect(reports).to all(include("<del>"))
      expect(reports).to all(include("<ins>"))
      expect(json_html).to include("data-path=\"/a\"")
      expect(yaml_html).to include("data-path=\"/a\"")
      expect(html_html).to include("data-format=\"html\"")
    end

    it "honors match_profile and diff_algorithm options" do
      html = described_class.report(
        "<root><a>1</a></root>", "<root><a>2</a></root>",
        format: :xml, match_profile: :spec_friendly,
        diff_algorithm: :semantic
      )

      expect(html).to include("Algorithm: <strong>semantic</strong>")
      expect(html).to include("data-algorithm=\"semantic\"")
    end

    it "honors show_diffs filtering" do
      before = "<root><!-- A --><x>v</x></root>"
      after = "<root><!-- B --><x>v</x></root>"
      result = Canon::Comparison.equivalent?(
        before, after, verbose: true, match: { comments: :ignore }
      )
      html = described_class.report_for(
        before, after, result, format: :xml, show_diffs: :normative
      ).to_html

      expect(html).to include("Showing: <strong>normative</strong>")
      expect(html).to include("No structured changes to display.")
    end
  end

  describe "golden HTML fixtures" do
    let(:fixture_dir) do
      File.join(__dir__, "../fixtures/redline")
    end
    let(:before) { File.read(File.join(fixture_dir, "before.xml")) }
    let(:after) { File.read(File.join(fixture_dir, "after.xml")) }

    it "matches the unified golden report byte for byte" do
      expected = File.read(File.join(fixture_dir, "expected-unified.html"))
      html = described_class.report(before, after, format: :xml)

      expect(html).to eq(expected)
    end

    it "matches the side-by-side golden report byte for byte" do
      expected = File.read(
        File.join(fixture_dir, "expected-side-by-side.html"),
      )
      html = described_class.report(before, after, format: :xml,
                                                   view: :side_by_side)

      expect(html).to eq(expected)
    end
  end

  describe "rendering on the fixture corpus" do
    def report_pairs
      pairs = []
      xml_dir = File.join(__dir__, "../fixtures/xml")
      Dir.glob(File.join(xml_dir, "*-expected.xml")).each do |expected|
        actual = expected.sub("-expected.xml", "-actual.xml")
        pairs << [expected, actual, :xml] if File.exist?(actual)
      end
      html_dir = File.join(__dir__, "../fixtures/html")
      Dir.glob(File.join(html_dir, "*-expected.html")).each do |expected|
        actual = expected.sub("-expected.html", "-actual.html")
        pairs << [expected, actual, :html] if File.exist?(actual)
      end
      json_dir = File.join(__dir__, "../fixtures/json")
      pairs << [File.join(json_dir, "config1.json"),
                File.join(json_dir, "config2.json"), :json]
      pairs << [File.join(json_dir, "sample.raw.json"),
                File.join(json_dir, "sample.c14n.json"), :json]
      yaml_dir = File.join(__dir__, "../fixtures/yaml")
      pairs << [File.join(yaml_dir, "sample.raw.yaml"),
                File.join(yaml_dir, "sample.c14n.yaml"), :yaml]
      pairs
    end

    it "renders deterministic, self-contained reports for every pair" do
      pairs = report_pairs

      expect(pairs.length).to be >= 5
      pairs.each do |before_path, after_path, format|
        before = File.read(before_path)
        after = File.read(after_path)

        first = described_class.report(before, after, format: format)
        second = described_class.report(before, after, format: format)

        expect(first).to start_with("<!DOCTYPE html>\n"),
                         "#{before_path} did not render a document"
        expect(first).to eq(second),
                         "#{before_path} render was not deterministic"
        expect(first.downcase).not_to include("<script"),
                                      "#{before_path} leaked a script tag"
        expect(first).to end_with("</html>\n")
      end
    end
  end

  describe "DiffNode word-level spans" do
    it "renders MarkSet spans as inline html with escaping" do
      marks = Canon::Redline::MarkSet.from("a < b world", "a < b brave world")

      expect(marks.to_html).to eq("a &lt; b <ins>brave </ins>world")
      expect(Canon::Redline::MarkSet.from("Hello world",
                                          "Hello world").to_html)
        .to eq("Hello world")
      expect(Canon::Redline::MarkSet.from("old", "new").to_html)
        .to eq("<del>old</del><ins>new</ins>")
    end

    it "exposes the DiffNode spans on the redline change entry" do
      before = "<root><p>Hello brave world</p></root>"
      after = "<root><p>Hello world</p></root>"
      result = Canon::Comparison.equivalent?(
        before, after, verbose: true, diff_algorithm: :semantic,
                       format: :xml
      )
      node = result.differences.first
      entry = Canon::Redline::ChangeEntry.from_diff_node(node, format: :xml)

      expect(entry.word_diff?).to be true
      expect(entry.word_diff.segments.map { |s| [s.operation, s.text] })
        .to eq([[:equal, "Hello "], [:delete, "brave "],
                [:equal, "world"]])
      expect(entry.to_h[:word_diff][:segments]).to eq(
        [{ operation: :equal, text: "Hello " },
         { operation: :delete, text: "brave " },
         { operation: :equal, text: "world" }],
      )
    end

    it "renders the word-diff spans in the HTML report" do
      before = "<root><p>Hello brave world</p></root>"
      after = "<root><p>Hello world</p></root>"
      result = Canon::Comparison.equivalent?(
        before, after, verbose: true, diff_algorithm: :semantic,
                       format: :xml
      )
      html = described_class.report_for(
        before, after, result, format: :xml
      ).to_html

      expect(html).to include("class=\"word-diff\"")
      expect(html).to include("Hello <del>brave </del>world")
    end
  end
end
