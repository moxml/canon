# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Patch::Xml do
  def generate(from, to)
    Canon::Patch.generate(from, to, format: :xml)
  end

  def apply(document, patch)
    Canon::Patch.apply(document, patch, format: :xml)
  end

  describe "RFC 5261 generation" do
    it "emits a replace for a changed text node" do
      diff = generate("<doc><a>1</a></doc>", "<doc><a>2</a></doc>")
      expect(diff).to eq(
        "<diff>\n  <replace sel=\"doc/a/text()[1]\">2</replace>\n</diff>",
      )
      expect(apply("<doc><a>1</a></doc>", diff))
        .to eq(Canon.format_xml("<doc><a>2</a></doc>"))
    end

    it "emits add and remove for children added and dropped" do
      expect(generate("<doc><a>1</a></doc>", "<doc><a>1</a><b>2</b></doc>"))
        .to eq("<diff>\n  <add sel=\"doc\"><b>2</b></add>\n</diff>")
      expect(generate("<doc><a>1</a><b>2</b></doc>", "<doc><a>1</a></doc>"))
        .to eq("<diff>\n  <remove sel=\"doc/b\"/>\n</diff>")
    end

    it "replaces an element whose name changed" do
      expect(generate("<doc><a>1</a></doc>", "<doc><b>1</b></doc>"))
        .to eq("<diff>\n  <replace sel=\"doc/a\"><b>1</b></replace>\n</diff>")
    end

    it "replaces the root when the root name changed" do
      diff = generate("<a><x/></a>", "<b><x/></b>")
      expect(diff).to eq("<diff>\n  <replace sel=\"a\"><b><x></x></b></replace>\n</diff>")
      expect(apply("<a><x/></a>", diff)).to eq(Canon.format_xml("<b><x/></b>"))
    end

    it "addresses repeated same-name siblings by position" do
      expect(generate("<doc><a>1</a><a>2</a></doc>", "<doc><a>1</a><a>3</a></doc>"))
        .to eq(
          "<diff>\n  <replace sel=\"doc/a[2]/text()[1]\">3</replace>\n</diff>",
        )
      expect(generate("<r><a>1</a><a>2</a></r>", "<r><a>2</a></r>"))
        .to eq("<diff>\n  <remove sel=\"r/a[1]\"/>\n</diff>")
    end

    it "emits attribute add, replace and remove operations" do
      expect(generate("<doc><a x=\"1\">t</a></doc>", "<doc><a x=\"2\" y=\"3\">t</a></doc>"))
        .to eq(
          "<diff>\n  " \
          "<replace sel=\"doc/a/@x\">2</replace>\n  " \
          "<add sel=\"doc/a\" type=\"@y\">3</add>\n" \
          "</diff>",
        )
      expect(generate("<r a=\"1\" b=\"2\"/>", "<r b=\"2\"/>"))
        .to eq("<diff>\n  <remove sel=\"r/@a\"/>\n</diff>")
    end

    it "declares the selector prefixes on the diff element" do
      diff = generate(
        '<root xmlns="urn:u" xmlns:x="urn:x"><item x:k="1">a</item></root>',
        '<root xmlns="urn:u" xmlns:x="urn:x"><item x:k="2">b</item></root>',
      )
      expect(diff).to eq(
        "<diff xmlns:ns1=\"urn:u\" xmlns:x=\"urn:x\">\n  " \
        "<replace sel=\"ns1:root/ns1:item/@x:k\">2</replace>\n  " \
        "<replace sel=\"ns1:root/ns1:item/text()[1]\">b</replace>\n" \
        "</diff>",
      )
      expect(apply('<root xmlns="urn:u" xmlns:x="urn:x"><item x:k="1">a</item></root>', diff))
        .to eq(Canon.format_xml('<root xmlns="urn:u" xmlns:x="urn:x"><item x:k="2">b</item></root>'))
    end

    it "emits added content self-contained with its namespace declarations" do
      diff = generate(
        '<root xmlns="urn:u" xmlns:x="urn:x"/>',
        '<root xmlns="urn:u" xmlns:x="urn:x"><extra x:z="9"/></root>',
      )
      expect(diff).to eq(
        "<diff xmlns:ns1=\"urn:u\">\n  " \
        "<add sel=\"ns1:root\"><extra xmlns=\"urn:u\" xmlns:x=\"urn:x\" x:z=\"9\">" \
        "</extra></add>\n" \
        "</diff>",
      )
    end

    it "emits an empty diff for equivalent documents" do
      expect(generate("<doc><a>1</a></doc>", "<doc><a>1</a></doc>")).to eq("<diff/>")
      expect(generate('<a x="1" y="2"/>', '<a y="2" x="1"/>')).to eq("<diff/>")
    end

    it "emits comment and processing-instruction operations" do
      expect(generate("<r><a/></r>", "<r><!--hi--><a/></r>"))
        .to eq("<diff>\n  <add sel=\"r/a\" pos=\"before\"><!--hi--></add>\n</diff>")
      expect(generate("<r><?pi one?></r>", "<r><?pi two?></r>"))
        .to eq(
          "<diff>\n  <replace sel=\"r/processing-instruction('pi')\"><?pi two?>" \
          "</replace>\n</diff>",
        )
    end

    it "escapes the operation attribute values" do
      diff = generate("<r a=\"x&amp;y\"/>", "<r a=\"x&lt;y\"/>")
      expect(diff).to include(%(sel="r/@a"))
      expect(diff).to include("x&lt;y")
    end
  end

  describe "RFC 5261 application" do
    it "applies add, replace and remove in document order" do
      patch = <<~XML
        <diff>
          <replace sel="doc/a/text()[1]">10</replace>
          <add sel="doc"><c>3</c></add>
          <add sel="doc" type="@n">2</add>
          <remove sel="doc/b"/>
        </diff>
      XML
      expect(apply("<doc><a>1</a><b>2</b></doc>", patch))
        .to eq(Canon.format_xml('<doc n="2"><a>10</a><c>3</c></doc>'))
    end

    it "honours pos=before, pos=after and pos=prepend" do
      patch = <<~XML
        <diff>
          <add sel="r/b" pos="before"><x/></add>
          <add sel="r/b" pos="after"><y/></add>
          <add sel="r" pos="prepend"><z/></add>
        </diff>
      XML
      expect(apply("<r><b/></r>", patch))
        .to eq(Canon.format_xml("<r><z/><x/><b/><y/></r>"))
    end

    it "adds an attribute in a namespace the element does not declare" do
      patch = '<diff xmlns:x="urn:x"><add sel="r" type="@x:k">v</add></diff>'
      expect(apply("<r/>", patch)).to eq(Canon.format_xml('<r xmlns:x="urn:x" x:k="v"/>'))
    end

    it "resolves selector prefixes through the diff declarations" do
      patch = <<~XML
        <diff xmlns:p="urn:u">
          <replace sel="p:r/p:a/text()[1]">new</replace>
        </diff>
      XML
      expect(apply('<r xmlns="urn:u"><a>old</a></r>', patch))
        .to eq(Canon.format_xml('<r xmlns="urn:u"><a>new</a></r>'))
    end

    it "raises a PatchError naming the selector that matched nothing" do
      expect { apply("<doc/>", '<diff><remove sel="doc/nope"/></diff>') }
        .to raise_error(Canon::PatchError, /nope/)
    end

    it "raises a PatchError for an ambiguous selector" do
      expect do
        apply("<doc><a/><a/></doc>", '<diff><remove sel="doc/a"/></diff>')
      end.to raise_error(Canon::PatchError, /ambiguous/)
    end

    it "raises a PatchError for an undefined selector prefix" do
      expect do
        apply("<doc/>", '<diff><remove sel="p:doc"/></diff>')
      end.to raise_error(Canon::PatchError, /undefined namespace prefix/)
    end

    it "raises a PatchError for a node type mismatch" do
      expect do
        apply("<doc><a/></doc>", '<diff><replace sel="doc/a">text</replace></diff>')
      end.to raise_error(Canon::PatchError, /type mismatch/)
    end

    it "raises a PatchError for a non-diff root" do
      expect { apply("<doc/>", "<patch/>") }
        .to raise_error(Canon::PatchError, /must have a <diff> root/)
    end

    it "raises a PatchError for an unknown operation element" do
      expect { apply("<doc/>", '<diff><move sel="doc"/></diff>') }
        .to raise_error(Canon::PatchError, /unknown XML patch operation/)
    end

    it "refuses to remove the document root" do
      expect { apply("<doc/>", '<diff><remove sel="doc"/></diff>') }
        .to raise_error(Canon::PatchError, /cannot remove the document root/)
    end

    it "returns the canonical form of an untouched document for an empty diff" do
      expect(apply("<doc><b>2</b><a>1</a></doc>", "<diff/>"))
        .to eq(Canon.format_xml("<doc><b>2</b><a>1</a></doc>"))
    end
  end

  describe "the round-trip property" do
    def random_word(rng)
      %w[alpha beta gamma delta].sample(random: rng)
    end

    def random_xml(rng, depth)
      name = %w[a b c].sample(random: rng)
      attributes = %w[x y z].sample(rng.rand(3), random: rng).map do |key|
        %( #{key}="#{random_word(rng)}")
      end.join
      return "<#{name}#{attributes}/>" if depth.zero?

      children = Array.new(rng.rand(4)) do
        case rng.rand(6)
        when 1 then random_word(rng)
        when 2 then "<!--#{random_word(rng)}-->"
        when 3 then "<?pi #{random_word(rng)}?>"
        else random_xml(rng, depth - 1)
        end
      end.join
      "<#{name}#{attributes}>#{children}</#{name}>"
    end

    it "holds across seeded random document pairs" do
      rng = Random.new(20_261_227)
      100.times do
        from = random_xml(rng, 3)
        to = random_xml(rng, 3)
        expect(Canon::Comparison.equivalent?(apply(from, generate(from, to)), to))
          .to be(true)
      end
    end

    it "yields an empty diff for every fixture against itself" do
      Dir[File.expand_path("../../fixtures/xml/*.xml", __dir__)].each do |path|
        document = File.read(path)
        expect(generate(document, document)).to eq("<diff/>")
      end
    end

    it "holds for every ordered pair of the XML fixture corpus" do
      paths = Dir[File.expand_path("../../fixtures/xml/*.xml", __dir__)]
      expect(paths.length).to be_positive
      paths.repeated_permutation(2) do |from_path, to_path|
        next if from_path == to_path

        from = File.read(from_path)
        to = File.read(to_path)
        patched = apply(from, generate(from, to))
        expect(Canon::Comparison.equivalent?(patched, to)).to be(true)
      end
    end
  end

  describe "the Canon shorthands" do
    it "expose patch and apply_patch for XML" do
      diff = Canon.patch("<doc><a>1</a></doc>", "<doc><a>2</a></doc>", format: :xml)
      expect(diff).to include(%(<replace sel="doc/a/text()[1]">2</replace>))
      expect(Canon.apply_patch("<doc><a>1</a></doc>", diff, format: :xml))
        .to eq(Canon.format_xml("<doc><a>2</a></doc>"))
    end
  end
end
