# frozen_string_literal: true

require "set"

module Canon
  module Xml
    # Parse-time whitespace policy: whether a character-data node
    # survives conversion. One home for the keep/strip rules so the
    # DOM/SAX/HTML differences are visible here instead of implied by
    # copy-paste across conversion sites.
    #
    # Document-level character data (outside the root element) can only
    # be whitespace per the XML grammar, and the XPath data model —
    # which canon's tree and C14N follow — has no root text children at
    # all. Every policy therefore drops whitespace-only document-level
    # text; engines that report it (libxml2 does not, libleptris 1.9.38+
    # does) stay byte-compatible through here.
    module WhitespacePolicy
      # Zero-allocation forms of the `content.strip.empty?` /
      # `content.gsub(...).empty?` checks these policies used to run
      # per text node. STRIP_ONLY is exactly String#strip's set
      # (ASCII whitespace plus null); SAX drops space/tab/CR/LF runs.
      STRIP_ONLY = /\A[\0\t\n\v\f\r ]*\z/
      SAX_DROPPED = /\A[ \t\r\n]*\z/

      module_function

      # DOM conversion rule: whitespace-only text is dropped unless
      # preserving. Non-ASCII whitespace (NBSP, U+3000) survives —
      # String#strip only removes ASCII whitespace.
      #
      # NOTE: CR-only nodes are dropped on this path; the SAX rule keeps
      # them (character references must survive for C14N).
      def keep_dom_text?(content, preserve_whitespace:,
element_parent: true)
        # The XPath data model has no root text children — drop
        # whitespace-only document-level text even when preserving
        # (engines that report it stay byte-compatible with libxml2).
        return false if !element_parent && content.match?(STRIP_ONLY)

        return true if preserve_whitespace

        !content.match?(STRIP_ONLY)
      end

      # SAX rule: same shape, plus CR-bearing content is always kept
      # (&#xD; must survive parsing for C14N) — only runs of pure ASCII
      # whitespace (space, tab, CR, LF) are dropped when not preserving.
      def keep_sax_text?(content, preserve_whitespace:,
element_parent: true)
        return false if !element_parent && content.match?(STRIP_ONLY)

        return true if preserve_whitespace
        return true if content.include?("\r")

        !content.match?(SAX_DROPPED)
      end

      # C14N parse rule (libxml2 XML_PARSE_NOBLANKS's areBlanks
      # heuristic): given a tree built with `preserve_whitespace: true`,
      # drop the whitespace-only text nodes that are formatting between
      # elements. A blank text node survives when it is the element's
      # only child (a whitespace-only leaf such as `<spec>\n</spec>`),
      # when its immediately preceding kept sibling is a text node, or
      # when the element's first kept child is a text node (libxml2's
      # areBlanks last-child-text / first-child-text mixed-content
      # checks: text that appeared between elements without being the
      # first child does not keep a later blank run), or when the
      # element is under `xml:space="preserve"` — inherited from an
      # ancestor until a descendant sets `xml:space="default"`. A CDATA
      # section is literal content, never a blank-run candidate, never
      # counts as a text node for the two text checks, and does not
      # enter the mixed-content state. A blank node dropped earlier
      # never counts as a child; a blank run kept under preserve counts
      # as the text child it is.
      def prune_ignorable_blanks(node, preserve: false)
        children = node.children
        return if children.empty?

        preserve = xml_space_preserve(node, preserve)

        kept = []
        first_text = false
        prev_text = false
        only_child = children.size == 1
        children.each do |child|
          text_node = child.node_type == :text && !child.cdata?
          if text_node && child.text_content.match?(SAX_DROPPED) &&
              !preserve && !(only_child || prev_text || first_text)
            next
          end

          kept << child
          first_text = text_node if kept.size == 1
          prev_text = text_node
          prune_ignorable_blanks(child, preserve: preserve) if child.node_type == :element
        end
        node.children = kept if kept.size != children.size
      end

      # Effective xml:space state for +node+: an xml:space attribute on
      # an element overrides the inherited state ("preserve" true,
      # "default" false); any other value — or no attribute — inherits.
      # The document root carries no attributes and inherits. The
      # attribute is identified by its XML-namespace binding, not its
      # lexical prefix (the tree's attributes are namespace-resolved).
      def xml_space_preserve(node, inherited)
        return inherited unless node.node_type == :element

        node.attribute_nodes.each do |attribute|
          next unless attribute.xml_attribute? && attribute.name == "space"

          return true if attribute.value == "preserve"
          return false if attribute.value == "default"

          return inherited
        end
        inherited
      end

      # HTML conversion rule: whitespace-only text is dropped except in
      # whitespace-sensitive elements (pre/code/textarea/script/style),
      # between inline siblings (semantically significant), and when it
      # carries NBSP (U+00A0 — never insignificant; strip is ASCII-only
      # so it is checked explicitly).
      HTML_WHITESPACE_SENSITIVE_TAGS = %w[pre code textarea script style].freeze
      # Set form for the hot lookup; element names arrive lowercased
      # from the HTML parser, so the downcase fallback only allocates
      # for unusual (non-lowercased) names.
      HTML_SENSITIVE_TAG_SET = HTML_WHITESPACE_SENSITIVE_TAGS.to_set

      def keep_html_text?(content, parent_name:, text_node: nil)
        return true unless content.match?(STRIP_ONLY)
        return true if content.include?(" ")

        parent_name = parent_name.to_s
        return true if HTML_SENSITIVE_TAG_SET.include?(parent_name)
        return true if HTML_SENSITIVE_TAG_SET.include?(parent_name.downcase)

        # Computed last: the sibling scan is O(siblings), so it must
        # not run for the content-bearing text nodes that fail the
        # whitespace-only check above.
        return true if text_node &&
          Canon::Comparison::WhitespaceSensitivity.inline_whitespace_significant?(text_node)

        false
      end
    end
  end
end
