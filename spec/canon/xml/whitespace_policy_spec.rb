# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Xml::WhitespacePolicy do
  def dom_keep?(content, preserve: false)
    described_class.keep_dom_text?(content, preserve_whitespace: preserve)
  end

  def sax_keep?(content, preserve: false)
    described_class.keep_sax_text?(content, preserve_whitespace: preserve)
  end

  describe "shared shape" do
    it "keeps non-whitespace content" do
      expect(dom_keep?("text")).to be true
      expect(sax_keep?("text")).to be true
    end

    it "keeps anything when preserving" do
      expect(dom_keep?("   ", preserve: true)).to be true
      expect(sax_keep?("   ", preserve: true)).to be true
    end

    it "drops whitespace-only content at document level even when preserving (XPath data model has no root text children)" do
      expect(described_class.keep_dom_text?("  ", preserve_whitespace: true, element_parent: false)).to be false
      expect(described_class.keep_sax_text?("  ", preserve_whitespace: true, element_parent: false)).to be false
    end

    it "drops pure ASCII whitespace runs under elements" do
      expect(dom_keep?(" \t\n ")).to be false
      expect(sax_keep?(" \t\n ")).to be false
    end

    it "keeps non-ASCII whitespace (NBSP, U+3000) as meaningful content" do
      expect(dom_keep?(" ")).to be true
      expect(dom_keep?("　")).to be true
      expect(sax_keep?(" ")).to be true
      expect(sax_keep?("　")).to be true
    end
  end

  describe "the DOM/SAX delta: CR-bearing content" do
    it "SAX keeps CR-only nodes (&#xD; must survive for C14N)" do
      expect(sax_keep?("\r")).to be true
      expect(sax_keep?("x\ry")).to be true
    end

    it "DOM drops CR-only nodes (pre-existing behavior, now visible here)" do
      expect(dom_keep?("\r")).to be false
    end
  end

  describe ".prune_ignorable_blanks" do
    def element_after_prune(xml)
      root = Canon::Xml::SaxBuilder.parse(xml, preserve_whitespace: true)
      described_class.prune_ignorable_blanks(root)
      root.children.find { |child| child.node_type == :element }
    end

    def child_types(element)
      element.children.map(&:node_type)
    end

    it "drops formatting blank runs under the areBlanks rule" do
      root = element_after_prune("<r>\n  <a/>\n</r>")
      expect(child_types(root)).to eq([:element])
    end

    it "keeps blank runs under xml:space=\"preserve\"" do
      root = element_after_prune(%(<r xml:space="preserve">\n  <a/>\n</r>))
      expect(child_types(root)).to eq(%i[text element text])
    end

    it "inherits preserve into descendant elements" do
      root = element_after_prune(
        %(<r xml:space="preserve">\n  <a>\n    <b/>\n  </a>\n</r>),
      )
      a = root.children.find { |child| child.node_type == :element }
      expect(child_types(a)).to eq(%i[text element text])
    end

    it "ends inherited preserve at a descendant xml:space=\"default\"" do
      root = element_after_prune(
        %(<r xml:space="preserve">\n  <a/>\n  <b xml:space="default">\n    <c/>\n  </b>\n</r>),
      )
      b = root.children.find do |child|
        child.node_type == :element && child.name == "b"
      end
      expect(child_types(root)).to eq(%i[text element text element text])
      expect(child_types(b)).to eq([:element])
    end

    it "restores preserve below a default override" do
      root = element_after_prune(
        %(<r xml:space="preserve">\n  <b xml:space="default">\n    <c xml:space="preserve">\n      <d/>\n    </c>\n  </b>\n</r>),
      )
      b = root.children.find { |child| child.node_type == :element }
      expect(child_types(b)).to eq([:element])
      c = b.children.first
      expect(child_types(c)).to eq(%i[text element text])
    end

    it "ignores xml:space values other than preserve and default" do
      ["true", "PRESERVE", "preserve "].each do |value|
        root = element_after_prune(
          %(<r xml:space="#{value}">\n  <a/>\n</r>),
        )
        expect(child_types(root)).to eq([:element]), value
      end
    end

    it "ignores a space attribute outside the XML namespace" do
      root = element_after_prune(
        %(<r xmlns:f="urn:f" f:space="preserve">\n  <a/>\n</r>),
      )
      expect(child_types(root)).to eq([:element])
    end

    it "keeps a whitespace-only leaf" do
      root = element_after_prune("<r>\n</r>")
      expect(child_types(root)).to eq([:text])
    end

    it "drops a later blank run when text is not the first child (libxml2 areBlanks)" do
      root = element_after_prune("<a><b/>x<c/>\n</a>")
      expect(child_types(root)).to eq(%i[element text element])
    end

    it "keeps later blank runs when the element's first kept child is text" do
      root = element_after_prune("<a>x<b/>\n<c/>\n</a>")
      expect(child_types(root)).to eq(%i[text element text element text])
    end

    it "keeps a blank run whose preceding kept sibling is text" do
      root = element_after_prune("<a><b/>x\n</a>")
      expect(child_types(root)).to eq(%i[element text])
    end

    it "keeps later blank runs under xml:space=\"preserve\" even after mid-content text" do
      root = element_after_prune(%(<a xml:space="preserve"><b/>x<c/>\n</a>))
      expect(child_types(root)).to eq(%i[element text element text])
    end

    it "does not treat comments, PIs or CDATA as text for the blank-run checks" do
      root = element_after_prune("<a><!--c-->\n</a>")
      expect(child_types(root)).to eq([:comment])

      root = element_after_prune("<a><b/><![CDATA[x]]>\n</a>")
      kinds = root.children.map do |c|
        c.node_type == :text && c.cdata? ? :cdata : c.node_type
      end
      expect(kinds).to eq(%i[element cdata])

      root = element_after_prune("<a><b/>x<!--c-->\n</a>")
      expect(child_types(root)).to eq(%i[element text comment])
    end
  end
end
