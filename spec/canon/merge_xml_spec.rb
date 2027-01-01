# frozen_string_literal: true

require "spec_helper"

# Deterministic 64-bit LCG mirroring the canon-rs XML/HTML merge property
# test generator (tests/xml_merge.rs).
class MergeMarkupSpecRng
  def initialize(seed)
    @state = seed
  end

  def next_value
    @state = (((@state * 6_364_136_223_846_793_005) +
      1_442_695_040_888_963_407) & 0xFFFF_FFFF_FFFF_FFFF)
    @state >> 33
  end

  def below(limit)
    next_value % limit
  end
end

# XML and HTML structural three-way merge (moxml/canon#478,
# moxml/canon-rs#41): clean merges, the four conflict reasons, identity
# alignment, selector paths, canonical output, symmetry, HTML, conflict
# styles, errors and seeded property invariants.
RSpec.describe Canon::Merge do
  def merge_markup(base, ours, theirs, format: :xml, **options)
    described_class.merge(base, ours, theirs, format: format, native: false,
                                              **options)
  end

  def merge_xml(base, ours, theirs, **options)
    merge_markup(base, ours, theirs, format: :xml, **options)
  end

  def merge_html(base, ours, theirs, **options)
    merge_markup(base, ours, theirs, format: :html, **options)
  end

  def xml_canonical(source)
    Canon::Xml::C14n.canonicalize(source, with_comments: true)
  end

  def html_canonical(source)
    Canon.format_html(source)
  end

  def expect_clean_xml(result, expected)
    expect(result.clean?).to be(true)
    expect(result.conflicts).to eq([])
    expect(result.merged).to eq(xml_canonical(result.merged))
    expect(result.merged).to eq(xml_canonical(expected))
  end

  def expect_clean_html(result, expected)
    expect(result.clean?).to be(true)
    expect(result.conflicts).to eq([])
    expect(result.merged).to eq(html_canonical(result.merged))
    expect(result.merged).to eq(html_canonical(expected))
  end

  def expect_markup_symmetric(format, base, ours, theirs)
    forward = described_class.merge(base, ours, theirs, format: format,
                                                        native: false)
    reverse = described_class.merge(base, theirs, ours, format: format,
                                                        native: false)
    expect(forward.clean?).to eq(reverse.clean?)
    expect(forward.conflicts.map { |c| c.except(:ours, :theirs) })
      .to eq(reverse.conflicts.map { |c| c.except(:ours, :theirs) })
    forward.conflicts.zip(reverse.conflicts).each do |left, right|
      expect(left[:ours]).to eq(right[:theirs])
      expect(left[:theirs]).to eq(right[:ours])
    end
    expect(forward.merged).to eq(reverse.merged) if forward.clean?
    forward
  end

  describe "XML clean merges" do
    it "composes disjoint element edits" do
      result = merge_xml("<doc><a>1</a><b>2</b></doc>",
                         "<doc><a>10</a><b>2</b></doc>",
                         "<doc><a>1</a><b>20</b></doc>")
      expect_clean_xml(result, "<doc><a>10</a><b>20</b></doc>")
      expect_markup_symmetric(:xml, "<doc><a>1</a><b>2</b></doc>",
                              "<doc><a>10</a><b>2</b></doc>",
                              "<doc><a>1</a><b>20</b></doc>")
    end

    it "composes disjoint attribute edits" do
      result = merge_xml(
        '<doc><item id="a" x="1" y="2">t</item></doc>',
        '<doc><item id="a" x="10" y="2">t</item></doc>',
        '<doc><item id="a" x="1" y="20">t</item></doc>',
      )
      expect_clean_xml(result,
                       '<doc><item id="a" x="10" y="20">t</item></doc>')
    end

    it "applies one-sided changes and deletions and identical edits" do
      result = merge_xml("<doc><a>1</a><b>2</b></doc>",
                         "<doc><a>1</a><b>2</b></doc>",
                         "<doc><a>1</a></doc>")
      expect_clean_xml(result, "<doc><a>1</a></doc>")

      result = merge_xml("<doc><a>1</a><b>2</b></doc>",
                         "<doc><a>1</a><b>2</b></doc>",
                         "<doc><a/>text<b>2</b></doc>")
      expect_clean_xml(result, "<doc><a></a>text<b>2</b></doc>")

      result = merge_xml("<doc><a>1</a><b>2</b></doc>",
                         "<doc><a>9</a><b>2</b></doc>",
                         "<doc><a>9</a><b>2</b></doc>")
      expect_clean_xml(result, "<doc><a>9</a><b>2</b></doc>")
    end

    it "treats reformatting, attribute order and entity spelling as no change" do
      base = '<doc><item a="1" b="2">x &amp; y</item></doc>'
      ours = "<doc>\n  <item b='2' a='1'>x &#38; y</item>\n</doc>\n"
      theirs = '<doc><item a="1" b="2">changed</item></doc>'
      result = merge_xml(base, ours, theirs)
      expect_clean_xml(result,
                       '<doc><item a="1" b="2">changed</item></doc>')
      expect_markup_symmetric(:xml, base, ours, theirs)
    end

    it "treats namespace-prefix-only differences as no change" do
      base = '<doc xmlns:p="urn:x"><p:a>1</p:a><p:b>2</p:b></doc>'
      ours = '<doc xmlns:q="urn:x"><q:a>10</q:a><q:b>2</q:b></doc>'
      theirs = '<doc xmlns:p="urn:x"><p:a>1</p:a><p:b>20</p:b></doc>'
      result = merge_xml(base, ours, theirs)
      expect(result.clean?).to be(true)
      expect(result.merged).to eq(xml_canonical(result.merged))
      expect(result.merged).to include(">10</q:a>")
      expect(result.merged).to include("<p:b>20</p:b>")
      expect_markup_symmetric(:xml, base, ours, theirs)
    end

    it "keeps comments and processing instructions through a clean merge" do
      result = merge_xml("<doc><!-- keep --><a>1</a></doc>",
                         "<doc><!-- keep --><a>10</a></doc>",
                         "<doc><!-- keep --><a>1</a></doc>")
      expect_clean_xml(result, "<doc><!-- keep --><a>10</a></doc>")
      expect(result.merged).to include("<!-- keep -->")

      pi = merge_xml("<doc><?pi data?><a>1</a></doc>",
                     "<doc><?pi data?><a>2</a></doc>",
                     "<doc><?pi data?><a>1</a></doc>")
      expect_clean_xml(pi, "<doc><?pi data?><a>2</a></doc>")
    end

    it "accepts XML documents carrying an XML declaration" do
      result = merge_xml(
        '<?xml version="1.0" encoding="UTF-8"?><doc><a>1</a></doc>',
        '<?xml version="1.0" encoding="UTF-8"?><doc><a>2</a></doc>',
        '<?xml version="1.0" encoding="UTF-8"?><doc><a>1</a></doc>',
      )
      expect(result.format).to eq(:xml)
      expect(result.merged).to eq("<doc><a>2</a></doc>")
    end
  end

  describe "XML conflicts" do
    it "reports attribute and text value conflicts with selectors and keeps ours" do
      attr = expect_markup_symmetric(:xml, '<doc><a x="1">old</a></doc>',
                                     '<doc><a x="2">old</a></doc>',
                                     '<doc><a x="3">old</a></doc>')
      expect(attr.clean?).to be(false)
      expect(attr.merged).to eq(xml_canonical('<doc><a x="2">old</a></doc>'))
      expect(attr.conflicts).to eq([{
                                     path: "doc/a/@x", base: "1", ours: "2",
                                     theirs: "3", reason: :value
                                   }])

      text = expect_markup_symmetric(:xml, "<doc><a>old</a></doc>",
                                     "<doc><a>ours</a></doc>",
                                     "<doc><a>theirs</a></doc>")
      expect(text.clean?).to be(false)
      expect(text.merged).to eq(xml_canonical("<doc><a>ours</a></doc>"))
      expect(text.conflicts).to eq([{
                                     path: "doc/a/text()[1]", base: "old",
                                     ours: "ours", theirs: "theirs",
                                     reason: :value
                                   }])
    end

    it "reports a value conflict for an element renamed differently on both sides" do
      result = expect_markup_symmetric(:xml, "<doc><a>1</a></doc>",
                                       "<doc><x>1</x></doc>",
                                       "<doc><y>1</y></doc>")
      expect(result.clean?).to be(false)
      expect(result.conflicts.first[:path]).to eq("doc/a")
      expect(result.conflicts.first[:reason]).to eq(:value)
      expect(result.merged).to eq(xml_canonical("<doc><x>1</x></doc>"))
    end

    it "reports an add_add conflict for an attribute added on both sides" do
      result = expect_markup_symmetric(:xml, "<doc><a/></doc>",
                                       '<doc><a x="1"/></doc>',
                                       '<doc><a x="2"/></doc>')
      expect(result.clean?).to be(false)
      expect(result.merged).to eq(xml_canonical('<doc><a x="1"></a></doc>'))
      expect(result.conflicts).to eq([{
                                       path: "doc/a/@x", base: nil, ours: "1",
                                       theirs: "2", reason: :add_add
                                     }])

      clean = merge_xml("<doc><a/></doc>", '<doc><a x="1"/></doc>',
                        '<doc><a x="1"/></doc>')
      expect_clean_xml(clean, '<doc><a x="1"></a></doc>')
    end

    it "reports an add_add conflict for an identity-keyed element added on both sides" do
      base = '<doc><item xml:id="a">1</item></doc>'
      ours = '<doc><item xml:id="a">1</item><item xml:id="b">ours</item></doc>'
      theirs = '<doc><item xml:id="a">1</item><item xml:id="b">theirs</item></doc>'
      result = expect_markup_symmetric(:xml, base, ours, theirs)
      expect(result.clean?).to be(false)
      expect(result.merged).to eq(xml_canonical(ours))
      expect(result.conflicts).to eq([{
                                       path: "doc/item[2]", base: nil,
                                       ours: '<item xml:id="b">ours</item>',
                                       theirs: '<item xml:id="b">theirs</item>',
                                       reason: :add_add
                                     }])

      clean = merge_xml(
        base,
        '<doc><item xml:id="a">1</item><item xml:id="ours">o</item></doc>',
        '<doc><item xml:id="a">1</item><item xml:id="theirs">t</item></doc>',
      )
      expect(clean.clean?).to be(true)
      expect(clean.merged).to include('<item xml:id="ours">o</item>')
      expect(clean.merged).to include('<item xml:id="theirs">t</item>')
    end

    it "reports modify_delete attribute conflicts in both directions" do
      theirs_deletes = expect_markup_symmetric(:xml, '<doc><a x="1"/></doc>',
                                               '<doc><a x="2"/></doc>',
                                               "<doc><a/></doc>")
      expect(theirs_deletes.clean?).to be(false)
      expect(theirs_deletes.merged)
        .to eq(xml_canonical('<doc><a x="2"></a></doc>'))
      expect(theirs_deletes.conflicts).to eq([{
                                               path: "doc/a/@x", base: "1",
                                               ours: "2", theirs: nil,
                                               reason: :modify_delete
                                             }])

      ours_deletes = expect_markup_symmetric(:xml, '<doc><a x="1"/></doc>',
                                             "<doc><a/></doc>",
                                             '<doc><a x="2"/></doc>')
      expect(ours_deletes.clean?).to be(false)
      expect(ours_deletes.merged).to eq(xml_canonical("<doc><a></a></doc>"))
      expect(ours_deletes.conflicts).to eq([{
                                             path: "doc/a/@x", base: "1",
                                             ours: nil, theirs: "2",
                                             reason: :modify_delete
                                           }])
    end

    it "reports modify_delete conflicts for identity-keyed elements in both directions" do
      base = '<doc><item xml:id="a">1</item><item xml:id="b">2</item></doc>'
      ours = '<doc><item xml:id="b">2</item></doc>'
      theirs = '<doc><item xml:id="a">10</item><item xml:id="b">2</item></doc>'
      result = expect_markup_symmetric(:xml, base, ours, theirs)
      expect(result.clean?).to be(false)
      expect(result.merged).to eq(xml_canonical(ours))
      expect(result.conflicts).to eq([{
                                       path: "doc/item[1]",
                                       base: '<item xml:id="a">1</item>',
                                       ours: nil,
                                       theirs: '<item xml:id="a">10</item>',
                                       reason: :modify_delete,
                                     }])

      reverse = merge_xml(
        base,
        '<doc><item xml:id="a">10</item><item xml:id="b">2</item></doc>',
        ours,
      )
      expect(reverse.clean?).to be(false)
      expect(reverse.conflicts).to eq([{
                                        path: "doc/item[1]",
                                        base: '<item xml:id="a">1</item>',
                                        ours: '<item xml:id="a">10</item>',
                                        theirs: nil,
                                        reason: :modify_delete,
                                      }])
    end

    it "reports an unkeyed sequence_overlap conflict at the parent selector" do
      result = expect_markup_symmetric(:xml, "<doc><p>a</p><p>b</p></doc>",
                                       "<doc><p>b</p></doc>",
                                       "<doc><p>A</p><p>b</p></doc>")
      expect(result.clean?).to be(false)
      expect(result.merged).to eq(xml_canonical("<doc><p>b</p></doc>"))
      expect(result.conflicts).to eq([{
                                       path: "doc", base: ["<p>a</p>"],
                                       ours: [], theirs: ["<p>A</p>"],
                                       reason: :sequence_overlap
                                     }])

      both_insert = expect_markup_symmetric(:xml, "<doc><p>a</p></doc>",
                                            "<doc><p>new-ours</p><p>a</p></doc>",
                                            "<doc><p>new-theirs</p><p>a</p></doc>")
      expect(both_insert.clean?).to be(false)
      expect(both_insert.merged)
        .to eq(xml_canonical("<doc><p>new-ours</p><p>a</p></doc>"))
      expect(both_insert.conflicts.first[:path]).to eq("doc")
      expect(both_insert.conflicts.first[:reason]).to eq(:sequence_overlap)
    end

    it "orders conflicts by selector path" do
      result = merge_xml('<doc z="1"><a x="1">t</a></doc>',
                         '<doc z="2"><a x="2">ours</a></doc>',
                         '<doc z="3"><a x="3">theirs</a></doc>')
      expect(result.clean?).to be(false)
      expect(result.conflicts.map { |conflict| conflict[:path] })
        .to eq(["doc/@z", "doc/a/@x", "doc/a/text()[1]"])
      expect(result.conflicts.map { |conflict| conflict[:reason] }.uniq)
        .to eq([:value])
      expect(result.merged).to eq(xml_canonical(
                                    '<doc z="2"><a x="2">ours</a></doc>',
                                  ))
    end

    it "keeps the ours comment on a comment conflict" do
      result = expect_markup_symmetric(:xml,
                                       "<doc><!-- old --><a>1</a></doc>",
                                       "<doc><!-- ours --><a>1</a></doc>",
                                       "<doc><!-- theirs --><a>1</a></doc>")
      expect(result.clean?).to be(false)
      expect(result.conflicts).to eq([{
                                       path: "doc/comment()[1]", base: " old ",
                                       ours: " ours ", theirs: " theirs ",
                                       reason: :value
                                     }])
      expect(result.merged)
        .to eq(xml_canonical("<doc><!-- ours --><a>1</a></doc>"))
    end

    it "reports a processing-instruction conflict at its selector" do
      result = expect_markup_symmetric(:xml, "<doc><?pi one?><a/></doc>",
                                       "<doc><?pi ours?><a/></doc>",
                                       "<doc><?pi theirs?><a/></doc>")
      expect(result.conflicts).to eq([{
                                       path: "doc/processing-instruction('pi')",
                                       base: "<?pi one?>",
                                       ours: "<?pi ours?>",
                                       theirs: "<?pi theirs?>",
                                       reason: :value,
                                     }])
    end

    it "coalesces adjacent character data into one text node" do
      result = expect_markup_symmetric(:xml, "<doc>a<![CDATA[b]]>c</doc>",
                                       "<doc>a<![CDATA[b]]>C</doc>",
                                       "<doc>A<![CDATA[b]]>c</doc>")
      expect(result.conflicts).to eq([{
                                       path: "doc/text()[1]", base: "abc",
                                       ours: "abC", theirs: "Abc",
                                       reason: :value
                                     }])
    end
  end

  describe "XML identity alignment" do
    it "matches moved and edited elements by xml:id" do
      base = '<doc><item xml:id="a">1</item><item xml:id="b">2</item>' \
             '<item xml:id="c">3</item></doc>'
      ours = '<doc><item xml:id="c">3</item><item xml:id="a">1</item>' \
             '<item xml:id="b">2</item></doc>'
      theirs = '<doc><item xml:id="a">10</item><item xml:id="b">2</item>' \
               '<item xml:id="c">3</item></doc>'
      result = expect_markup_symmetric(:xml, base, ours, theirs)
      expect_clean_xml(
        result,
        '<doc><item xml:id="c">3</item><item xml:id="a">10</item>' \
        '<item xml:id="b">2</item></doc>',
      )
    end

    it "merges children of the same keyed element" do
      base = '<doc><item xml:id="a"><title>t</title><desc>d</desc></item></doc>'
      ours = '<doc><item xml:id="a"><title>T</title><desc>d</desc></item></doc>'
      theirs = '<doc><item xml:id="a"><title>t</title><desc>D</desc></item></doc>'
      result = expect_markup_symmetric(:xml, base, ours, theirs)
      expect_clean_xml(
        result,
        '<doc><item xml:id="a"><title>T</title><desc>D</desc></item></doc>',
      )
    end

    it "reports the child path for a conflict inside a keyed element" do
      base = '<doc><item xml:id="a"><title>t</title></item></doc>'
      ours = '<doc><item xml:id="a"><title>ours</title></item></doc>'
      theirs = '<doc><item xml:id="a"><title>theirs</title></item></doc>'
      result = expect_markup_symmetric(:xml, base, ours, theirs)
      expect(result.clean?).to be(false)
      expect(result.conflicts).to eq([{
                                       path: "doc/item/title/text()[1]",
                                       base: "t", ours: "ours",
                                       theirs: "theirs", reason: :value
                                     }])
    end

    it "selects a caller-chosen identity attribute" do
      base = '<doc><item id="a">1</item><item id="b">2</item></doc>'
      ours = '<doc><item id="b">2</item><item id="a">1</item></doc>'
      theirs = '<doc><item id="a">10</item><item id="b">2</item></doc>'
      default = merge_xml(base, ours, theirs)
      expect(default.clean?).to be(false)

      result = merge_xml(base, ours, theirs, identity_attribute: "id")
      expect(result.clean?).to be(true)
      expect(result.merged)
        .to eq(xml_canonical('<doc><item id="b">2</item>' \
                             '<item id="a">10</item></doc>'))

      disabled = merge_xml(
        '<doc><item xml:id="a">1</item><item xml:id="b">2</item></doc>',
        '<doc><item xml:id="b">2</item><item xml:id="a">1</item></doc>',
        '<doc><item xml:id="a">10</item><item xml:id="b">2</item></doc>',
        identity_attribute: "",
      )
      expect(disabled.clean?).to be(false)
    end

    it "accepts Clark notation and prefixed identity attributes" do
      base = '<doc xmlns:x="urn:id"><item x:key="a">1</item>' \
             '<item x:key="b">2</item></doc>'
      ours = '<doc xmlns:x="urn:id"><item x:key="b">2</item>' \
             '<item x:key="a">1</item></doc>'
      theirs = '<doc xmlns:x="urn:id"><item x:key="a">10</item>' \
               '<item x:key="b">2</item></doc>'
      result = merge_xml(base, ours, theirs,
                         identity_attribute: "{urn:id}key")
      expect(result.clean?).to be(true)
      expect(result.merged)
        .to eq(xml_canonical('<doc xmlns:x="urn:id"><item x:key="b">2</item>' \
                             '<item x:key="a">10</item></doc>'))
    end
  end

  describe "HTML merges" do
    it "merges a clean HTML document with id alignment" do
      base = '<div><p id="a">one</p><p id="b">two</p></div>'
      ours = '<div><p id="a" class="lead">one</p><p id="b">two</p></div>'
      theirs = '<div><p id="a">one</p><p id="b">TWO</p></div>'
      result = merge_html(base, ours, theirs)
      expect_clean_html(
        result,
        '<div><p id="a" class="lead">one</p><p id="b">TWO</p></div>',
      )
      expect_markup_symmetric(:html, base, ours, theirs)
    end

    it "treats attribute order and case differences as no change" do
      base = '<div><p id="a" class="c">one</p></div>'
      ours = '<DIV><P CLASS="c" ID="a">one</P></DIV>'
      theirs = '<div><p id="a" class="c">ONE</p></div>'
      result = merge_html(base, ours, theirs)
      expect(result.clean?).to be(true)
      expect_clean_html(result, '<div><p id="a" class="c">ONE</p></div>')
      expect_markup_symmetric(:html, base, ours, theirs)
    end

    it "reports HTML value, add_add and modify_delete conflicts with selectors" do
      value = expect_markup_symmetric(:html, '<p id="a">one</p>',
                                      '<p id="a">ours</p>',
                                      '<p id="a">theirs</p>')
      expect(value.clean?).to be(false)
      expect(value.conflicts).to eq([{
                                      path: "html/body/p/text()[1]",
                                      base: "one", ours: "ours",
                                      theirs: "theirs", reason: :value
                                    }])
      expect(value.merged)
        .to eq(html_canonical('<p id="a">ours</p>'))

      add_add = expect_markup_symmetric(:html, '<p id="a">x</p>',
                                        '<p id="a" class="ours">x</p>',
                                        '<p id="a" class="theirs">x</p>')
      expect(add_add.conflicts).to eq([{
                                        path: "html/body/p/@class",
                                        base: nil, ours: "ours",
                                        theirs: "theirs", reason: :add_add
                                      }])

      modify_delete = expect_markup_symmetric(
        :html, '<p id="a" class="c">one</p>',
        '<p id="a" class="ours">one</p>', '<p id="a">one</p>'
      )
      expect(modify_delete.conflicts).to eq([{
                                              path: "html/body/p/@class",
                                              base: "c", ours: "ours",
                                              theirs: nil,
                                              reason: :modify_delete
                                            }])
      expect(modify_delete.merged)
        .to eq(html_canonical('<p id="a" class="ours">one</p>'))
    end

    it "aligns id-keyed moves and deletes HTML elements" do
      base = '<div><p id="a">one</p><p id="b">two</p></div>'
      ours = '<div><p id="b">two</p><p id="a">one</p></div>'
      theirs = '<div><p id="a">ONE</p><p id="b">two</p></div>'
      moved = expect_markup_symmetric(:html, base, ours, theirs)
      expect(moved.clean?).to be(true)
      expect_clean_html(
        moved, '<div><p id="b">two</p><p id="a">ONE</p></div>'
      )

      deleted = expect_markup_symmetric(
        :html, base, '<div><p id="b">two</p></div>',
        '<div><p id="a">ONE</p><p id="b">two</p></div>'
      )
      expect(deleted.clean?).to be(false)
      expect(deleted.conflicts).to eq([{
                                        path: "html/body/div/p[1]",
                                        base: '<p id="a">one</p>',
                                        ours: nil,
                                        theirs: '<p id="a">ONE</p>',
                                        reason: :modify_delete,
                                      }])
      expect(deleted.merged)
        .to eq(html_canonical('<div><p id="b">two</p></div>'))
    end

    it "round-trips script and void elements through the merge" do
      script = 'if (a < b) { x("&amp;"); }'
      base = "<div><img src=\"a.png\"><p id=\"a\">one</p>" \
             "<script>#{script}</script></div>"
      ours = "<div><img src=\"a.png\"><p id=\"a\">ours</p>" \
             "<script>#{script}</script></div>"
      theirs = "<div><img src=\"b.png\"><p id=\"a\">one</p>" \
               "<script>#{script}</script></div>"
      result = merge_html(base, ours, theirs)
      expect(result.clean?).to be(true)
      expect_clean_html(
        result,
        "<div><img src=\"b.png\"><p id=\"a\">ours</p>" \
        "<script>#{script}</script></div>",
      )
    end

    it "merges html4 and html5 formats too" do
      %i[html html4 html5].each do |format|
        result = merge_markup('<div><p id="a">one</p></div>',
                              '<div><p id="a" class="x">one</p></div>',
                              '<div><p id="a">ONE</p></div>', format: format)
        expect(result.clean?).to be(true)
        expect(result.merged).to eq(
          html_canonical('<div><p id="a" class="x">ONE</p></div>'),
        )
      end
    end

    it "preserves the HTML doctype through a merge" do
      base = '<!DOCTYPE html><html><body><p id="a">one</p></body></html>'
      ours = '<!DOCTYPE html><html><body><p id="a">ours</p></body></html>'
      theirs = '<!DOCTYPE html><html><body><p id="a">one</p>' \
               '<p id="b">two</p></body></html>'
      result = merge_html(base, ours, theirs)
      expect(result.clean?).to be(true)
      expect(result.merged).to start_with("<!DOCTYPE html>")
      expect(result.merged).to include('<p id="a">ours</p>')
      expect(result.merged).to include('<p id="b">two</p>')
    end
  end

  describe "XML and HTML result and conflict styles" do
    it "exposes the structured report with selector paths" do
      result = merge_xml('<doc><a x="1">old</a></doc>',
                         '<doc><a x="2">old</a></doc>',
                         '<doc><a x="3">old</a></doc>')
      expect(result.format).to eq(:xml)
      expect(result.report).to eq(
        merged: '<doc><a x="2">old</a></doc>',
        clean: false,
        conflicts: [{ path: "doc/a/@x", base: "1", ours: "2", theirs: "3",
                      reason: :value }],
      )
    end

    it "renders XML conflict markers with the merged document" do
      result = merge_xml('<doc><a x="1">old</a></doc>',
                         '<doc><a x="2">old</a></doc>',
                         '<doc><a x="3">old</a></doc>',
                         conflict_style: :markers)
      expect(result.render).to eq(<<~MARKERS)
        <doc><a x="2">old</a></doc>
        <<<<<<< ours "doc/a/@x" (value)
        2
        ||||||| base
        1
        =======
        3
        >>>>>>> theirs
      MARKERS
    end

    it "omits absent XML marker sections and renders sequence slices" do
      add_add = merge_xml("<doc><a/></doc>", '<doc><a x="1"/></doc>',
                          '<doc><a x="2"/></doc>')
      expect(add_add.markers).to eq(<<~MARKERS)
        <doc><a x="1"></a></doc>
        <<<<<<< ours "doc/a/@x" (add_add)
        1
        ||||||| base
        =======
        2
        >>>>>>> theirs
      MARKERS

      modify_delete = merge_xml('<doc><a x="1"/></doc>', "<doc><a/></doc>",
                                '<doc><a x="2"/></doc>')
      expect(modify_delete.markers).to eq(<<~MARKERS)
        <doc><a></a></doc>
        <<<<<<< ours "doc/a/@x" (modify_delete)
        ||||||| base
        1
        =======
        2
        >>>>>>> theirs
      MARKERS

      overlap = merge_xml("<doc><p>a</p><p>b</p></doc>",
                          "<doc><p>b</p></doc>",
                          "<doc><p>A</p><p>b</p></doc>")
      expect(overlap.markers).to include("<<<<<<< ours \"doc\" " \
                                         "(sequence_overlap)\n||||||| base\n" \
                                         "<p>a</p>\n=======\n<p>A</p>\n" \
                                         ">>>>>>> theirs\n")
    end

    it "renders the JSON report for an XML merge" do
      result = merge_xml('<doc><a x="1"/></doc>', '<doc><a x="2"/></doc>',
                         '<doc><a x="3"/></doc>', conflict_style: :json)
      parsed = Canon::JsonParsing.parse(result.render)
      expect(parsed).to eq(
        "merged" => '<doc><a x="2"></a></doc>',
        "clean" => false,
        "conflicts" => [{
          "path" => "doc/a/@x", "base" => "1", "ours" => "2",
          "theirs" => "3", "reason" => "value"
        }],
      )
    end

    it "returns the plain merged document from markers when clean" do
      result = merge_xml("<doc><a>1</a></doc>", "<doc><a>2</a></doc>",
                         "<doc><a>1</a></doc>", conflict_style: :markers)
      expect(result.markers).to eq("<doc><a>2</a></doc>")
    end
  end

  describe "XML and HTML errors and shorthand" do
    it "raises Canon::Error for malformed XML and empty input" do
      expect { merge_xml("<doc>", "<doc/>", "<doc/>") }
        .to raise_error(Canon::Error, /XML parse error/)
      expect { merge_xml("<doc/>", "<doc><a></doc>", "<doc/>") }
        .to raise_error(Canon::Error, /XML parse error/)
      expect { merge_xml("<doc/>", "<doc/>", "") }
        .to raise_error(Canon::Error, /XML parse error/)
    end

    it "rejects relative namespace URIs" do
      expect do
        merge_xml('<doc xmlns:p="relative"/>', "<doc/>", "<doc/>")
      end.to raise_error(Canon::Error, /Relative namespace URI/)
    end

    it "rejects non-String inputs for markup formats" do
      expect { merge_xml({}, {}, {}) }
        .to raise_error(Canon::Error, /must be Strings/)
    end

    it "merges through the top-level Canon.merge shorthand" do
      result = Canon.merge("<doc><a>1</a></doc>", "<doc><a>2</a></doc>",
                           "<doc><a>1</a></doc>", native: false)
      expect(result).to be_a(described_class::Result)
      expect(result.format).to eq(:xml)
      expect(result.merged).to eq("<doc><a>2</a></doc>")
    end
  end

  describe "XML and HTML property invariants" do
    it "satisfies the seeded XML property invariants" do
      expect(xml_property_failures(24)).to eq([])
    end

    it "satisfies the HTML property invariants" do
      expect(html_property_failures).to eq([])
    end
  end

  describe "native vs pure-Ruby parity for markup" do
    before do
      skip "Canon::Native extension not available (run: bundle exec rake native:build)" unless Canon::Native.available?
    end

    it "matches the pure lane through the native lane" do
      base = '<doc><item xml:id="a" x="1">t</item></doc>'
      ours = '<doc><item xml:id="a" x="2">t</item></doc>'
      theirs = '<doc><item xml:id="a" x="3">t</item></doc>'
      ruby = described_class.merge(base, ours, theirs,
                                   format: :xml, native: false)
      native = described_class.merge(base, ours, theirs,
                                     format: :xml, native: true)
      auto = described_class.merge(base, ours, theirs, format: :xml)
      expect(native.report).to eq(ruby.report)
      expect(auto.report).to eq(ruby.report)

      html_base = '<div><p id="a">one</p><p id="b">two</p></div>'
      html_ours = '<div><p id="a" class="lead">one</p><p id="b">two</p></div>'
      html_theirs = '<div><p id="a">one</p><p id="b">TWO</p></div>'
      html_ruby = described_class.merge(html_base, html_ours, html_theirs,
                                        format: :html, native: false)
      html_native = described_class.merge(html_base, html_ours, html_theirs,
                                          format: :html, native: true)
      expect(html_native.report).to eq(html_ruby.report)
    end

    it "uses the native lane for a caller-chosen identity attribute" do
      base = '<doc><item id="a">1</item><item id="b">2</item></doc>'
      ours = '<doc><item id="b">2</item><item id="a">1</item></doc>'
      theirs = '<doc><item id="a">10</item><item id="b">2</item></doc>'
      ruby = described_class.merge(base, ours, theirs, format: :xml,
                                                       native: false,
                                                       identity_attribute: "id")
      native = described_class.merge(base, ours, theirs, format: :xml,
                                                         native: true,
                                                         identity_attribute: "id")
      auto = described_class.merge(base, ours, theirs, format: :xml,
                                                       identity_attribute: "id")
      expect(native.report).to eq(ruby.report)
      expect(auto.report).to eq(ruby.report)
      expect(native.clean?).to be(true)
    end
  end

  private

  def render_items(items)
    out = +"<doc>"
    items.each do |item|
      out << "<item"
      out << " xml:id=\"#{item[:id]}\"" if item[:id]
      out << " a=\"#{item[:a]}\" b=\"#{item[:b]}\">#{item[:text]}</item>"
    end
    out << "</doc>"
    out
  end

  def render_items_shuffled(items, rng)
    out = +"<doc>"
    out << "\n" unless items.empty?
    items.each do |item|
      attrs = shuffled_attributes(item, rng)
      out << "  <item"
      attrs.each { |name, value| out << " #{name}='#{value}'" }
      out << ">#{item[:text]}</item>\n"
    end
    out << "</doc>"
    out
  end

  def shuffled_attributes(item, rng)
    attrs = []
    attrs << ["xml:id", item[:id]] if item[:id]
    attrs << ["a", item[:a]]
    attrs << ["b", item[:b]]
    (1...attrs.length).to_a.reverse_each do |index|
      swap = rng.below(index + 1)
      attrs[index], attrs[swap] = attrs[swap], attrs[index]
    end
    attrs
  end

  def random_items(rng)
    ids = %w[x1 x2 x3 x4 x5 x6]
    values = %w[1 2 3 V W]
    used = []
    Array.new(rng.below(5)) do
      { id: pick_identity(rng, ids, used),
        a: values[rng.below(values.length)],
        b: values[rng.below(values.length)],
        text: values[rng.below(values.length)] }
    end
  end

  def pick_identity(rng, ids, used)
    return nil if rng.below(4).zero?

    pick = rng.below(ids.length)
    tries = 0
    while used.include?(pick) && tries < ids.length
      pick = (pick + 1) % ids.length
      tries += 1
    end
    return nil if used.include?(pick)

    used << pick
    ids[pick]
  end

  def xml_property_failures(iterations)
    rng = MergeMarkupSpecRng.new(20_260_101)
    failures = []
    iterations.times do |index|
      base_items = random_items(rng)
      base = render_items(base_items)
      ours_items = random_items(rng)
      ours = render_items(ours_items)
      theirs = render_items(random_items(rng))
      failure = xml_property_iteration_failure(index, base_items, base,
                                               ours_items, ours, theirs)
      failures << failure if failure
    end
    failures
  end

  def xml_property_iteration_failure(index, base_items, base, ours_items, ours,
                                     theirs)
    canonical_ours = xml_canonical(ours)
    canonical_theirs = xml_canonical(theirs)
    checks = xml_self_merge_checks(base_items, base, ours_items, ours,
                                   canonical_ours, theirs, canonical_theirs)
    forward = merge_xml(base, ours, theirs)
    reverse = merge_xml(base, theirs, ours)
    checks.concat(symmetry_failures(forward, reverse))
    again = merge_xml(base, ours, theirs)
    checks << "nondeterministic" unless again.merged == forward.merged &&
      again.conflicts == forward.conflicts
    checks << "not canonical" unless forward.merged ==
      xml_canonical(forward.merged)
    return nil if checks.empty?

    "iteration #{index}: #{checks.join(', ')} " \
      "(base=#{base} ours=#{ours} theirs=#{theirs})"
  end

  def xml_self_merge_checks(base_items, base, ours_items, ours, canonical_ours,
                            theirs, canonical_theirs)
    checks = []
    checks << check_self_merge(base, ours, ours, "merge(base,x,x)",
                               canonical_ours)
    shuffled_ours = render_items_shuffled(ours_items,
                                          MergeMarkupSpecRng.new(7))
    checks << check_self_merge(base, ours, shuffled_ours,
                               "formatting variant", canonical_ours)
    checks << check_self_merge(base, base, theirs, "merge(base,base,theirs)",
                               canonical_theirs)
    shuffled_base = render_items_shuffled(base_items,
                                          MergeMarkupSpecRng.new(9))
    checks << check_self_merge(shuffled_base, base, theirs,
                               "shuffled base", canonical_theirs)
    checks << check_self_merge(base, ours, base, "merge(base,ours,base)",
                               canonical_ours)
    checks.compact
  end

  def check_self_merge(base, ours, theirs, label, canonical_expected)
    result = merge_xml(base, ours, theirs)
    return "#{label} conflicted: #{result.conflicts.inspect}" unless
      result.clean?

    return "#{label} merged mismatch" unless
      result.merged == canonical_expected

    nil
  end

  def render_paragraphs(values)
    body = values.each_with_index.map do |value, index|
      "<p id=\"i#{index}\">#{value}</p>"
    end.join
    Canon.format_html("<div>#{body}</div>")
  end

  def html_property_failures
    failures = html_self_merge_failures
    rng = MergeMarkupSpecRng.new(20_260_102)
    variants = %w[one two three]
    12.times do |iteration|
      count = rng.below(4)
      random_values = lambda do
        Array.new(count) { variants[rng.below(variants.length)] }
      end
      base = render_paragraphs(random_values.call)
      ours = render_paragraphs(random_values.call)
      theirs = render_paragraphs(random_values.call)
      failure = html_property_iteration_failure(iteration, base, ours, theirs)
      failures << failure if failure
    end
    failures
  end

  def html_self_merge_failures
    cases = [
      '<div><p id="a">one</p><p id="b">two</p></div>',
      '<section><h1 id="t">Title</h1><p id="p">Body <b>bold</b> text</p></section>',
      '<ul><li id="i1">one</li><li id="i2">two</li></ul>',
      '<p id="x">a <a href="#f">link</a> b</p>',
    ].map { |input| Canon.format_html(input) }
    failures = []
    cases.each_with_index do |canonical, index|
      result = merge_html(canonical, canonical, canonical)
      unless result.clean? && result.merged == canonical
        failures << "html self case #{index}: #{result.conflicts.inspect}"
      end
    end
    failures
  end

  def html_property_iteration_failure(iteration, base, ours, theirs)
    checks = []
    result = merge_html(base, base, theirs)
    checks << "merge(base,base,theirs)" unless
      result.clean? && result.merged == theirs
    result = merge_html(base, ours, ours)
    checks << "merge(base,x,x)" unless result.clean? && result.merged == ours
    forward = merge_html(base, ours, theirs)
    reverse = merge_html(base, theirs, ours)
    checks.concat(symmetry_failures(forward, reverse))
    again = merge_html(base, ours, theirs)
    checks << "nondeterministic" unless again.merged == forward.merged &&
      again.conflicts == forward.conflicts
    checks << "not canonical" unless again.merged ==
      Canon.format_html(again.merged)
    return nil if checks.empty?

    "html iteration #{iteration}: #{checks.join(', ')}"
  end

  def symmetry_failures(forward, reverse)
    failures = []
    failures << "clean flag asymmetric" unless
      forward.clean? == reverse.clean?
    failures << "conflict count asymmetric" unless
      forward.conflicts.length == reverse.conflicts.length
    forward.conflicts.zip(reverse.conflicts).each do |left, right|
      failures << "path asymmetric" unless left[:path] == right[:path]
      failures << "reason asymmetric" unless left[:reason] == right[:reason]
      failures << "base asymmetric" unless left[:base] == right[:base]
      failures << "values not swapped" unless left[:ours] == right[:theirs] &&
        left[:theirs] == right[:ours]
    end
    failures << "clean merge not commutative" if forward.clean? &&
      forward.merged != reverse.merged
    failures
  end
end
