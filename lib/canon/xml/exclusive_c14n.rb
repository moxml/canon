# frozen_string_literal: true

module Canon
  module Xml
    # Exclusive XML Canonicalization (W3C REC xml-exc-c14n-20080702),
    # the Ruby reference processor. Differs from C14N 1.1 only in the
    # namespace axis: namespaces render when VISIBLY UTILIZED (the
    # element's own prefix or an attribute's prefix) or named in the
    # InclusiveNamespaces PrefixList — see ExclusiveNamespaceHandler.
    #
    #     ExclusiveC14n.canonicalize(xml)
    #     ExclusiveC14n.canonicalize(xml, inclusive_ns_prefixes:
    #                                       ["#default", "ds"])
    #     ExclusiveC14n.canonicalize(xml, xpath: "(//. | //@*)
    #                                            [ancestor-or-self::x]")
    #
    # The canon-rs native engine ({Canon::Native.xml_excl_c14n}, canon-rs
    # 0.1.13) serves as the fast path when the magnus extension is
    # loaded and +xml+ is a String; `native: false` forces the pure-Ruby
    # lane and `native: true` forces the native lane. Any native failure
    # falls back to the pure-Ruby lane for `:auto`, so refusals keep this
    # library's exception classes and messages exactly. This reference
    # processor remains the byte gate the engine's acceptance protocol
    # runs against (spec/canon/xml/exclusive_c14n_spec.rb).
    class ExclusiveC14n
      # Canonicalize a document (or an XPath-selected subset)
      # @param xml [String] XML document as string
      # @param with_comments [Boolean] Include comments in canonical form
      # @param inclusive_ns_prefixes [Array<String>] InclusiveNamespaces
      #        PrefixList tokens (`#default`, bare prefixes)
      # @param xpath [String, nil] subset selection (C14N node-set
      #        semantics); nil canonicalizes the whole document
      # @param native [Symbol, Boolean] engine selection: `:auto`
      #        (default), `true` or `false`
      # @return [String] Canonical form in UTF-8
      def self.canonicalize(xml, with_comments: false,
                            inclusive_ns_prefixes: [], xpath: nil,
                            native: :auto)
        Canon::Limits.check_xml_input!(xml, format: :xml)
        enabled = Canon::Native.enabled?(native)
        eligible = enabled && Canon::XmlBackend.moxml? && native_utf8?(xml) &&
          inclusive_ns_prefixes.is_a?(Array) &&
          (xpath.nil? || xpath.is_a?(String)) &&
          [true, false].include?(with_comments)
        ok, value = native_attempt(native, eligible) do
          Canon::Native.xml_excl_c14n(
            xml, with_comments: with_comments,
                 inclusive_ns_prefixes: inclusive_ns_prefixes,
                 xpath: xpath
          )
        end
        return value if ok

        # REC-xml-exc-c14n keeps all character-content whitespace (no
        # whitespace-only text trimming) and resolves DTD default
        # attributes, like libxml2's test harness.
        root_node = DataModel.from_xml(xml, preserve_whitespace: true,
                                            dtdattr: true)

        if xpath
          namespaces = wrapper_namespaces(xpath)
          idiom = c14n_selection_idiom(xpath)
          case idiom&.first
          when :ancestor_or_self
            matched = select_ancestor_or_self(root_node, idiom[1],
                                              idiom[2], namespaces)
            NodeSetMarker.mark(root_node, matched, keep_root: false)
          when :predicate
            refs = SubsetPredicate.select(root_node, idiom[1], namespaces)
            NodeSetMarker.mark_exact(root_node, refs.map(&:node))
          else
            matched = XPathEngine.evaluate(root_node, xpath)
            NodeSetMarker.mark(root_node, matched)
          end
        end

        processor = Processor.new(
          with_comments: with_comments,
          namespace_handler: ExclusiveNamespaceHandler.new(
            CharacterEncoder.new, inclusive_ns_prefixes
          ),
          inherit_xml_attributes: false,
          xml_base_fixup: false,
        )
        processor.process(root_node)
      end

      # Runs the native block when the engine option selects it. Returns
      # `[true, result]` on success; on a native failure returns
      # `[false, nil]` for `:auto` (the caller falls back to the
      # pure-Ruby lane for exact Ruby error semantics) and re-raises for
      # explicit `native: true`.
      def self.native_attempt(native, eligible)
        enabled = Canon::Native.enabled?(native)
        return [false, nil] unless eligible && enabled

        begin
          [true, yield]
        rescue StandardError
          raise if native == true

          [false, nil]
        end
      end
      private_class_method :native_attempt

      # True when +value+ is a String whose bytes are valid UTF-8 (the
      # native binding reads raw UTF-8 bytes; other encodings ride the
      # pure-Ruby lane's transcoding).
      def self.native_utf8?(value)
        return false unless value.is_a?(String)
        return value.valid_encoding? if value.encoding == Encoding::UTF_8

        value.dup.force_encoding(Encoding::UTF_8).valid_encoding?
      end
      private_class_method :native_utf8?

      # The C14N selection idiom the suite drives:
      #   (//. | //@* | //namespace::*)[predicate]
      #
      # Returns:
      #   [:ancestor_or_self, prefix, local] — the closed fast-path
      #     predicate `ancestor-or-self::pfx:name` (every node in the
      #     subtrees rooted at pfx:name);
      #   [:predicate, predicate_text] — any other predicate, evaluated
      #     per candidate node by SubsetPredicate;
      #   nil — not the idiom (the generic XPathEngine path).
      def self.c14n_selection_idiom(xpath)
        text = idiom_text(xpath)
        m = text.match(IDIOM_OPEN)
        return nil unless m

        close = m.end(0) - 1
        inside, after = bracket_contents(text, close)
        return nil if inside.nil? || !after.strip.empty?

        fast = inside.strip.match(FAST_PREDICATE)
        return [:predicate, inside.strip] unless fast

        if fast[2]
          [:ancestor_or_self, fast[1], fast[2]]
        else
          [:ancestor_or_self, nil, fast[1]]
        end
      end

      # The suite's .xpath files are XML documents wrapping the
      # expression (with prefix declarations and inline comments).
      # Extraction is index-based string surgery — the CodeQL
      # polynomial-redos query flags the gsub-chain form.
      def self.idiom_text(xpath)
        close_tag = xpath.rindex("</XPath>")
        text = close_tag ? xpath[0...close_tag] : xpath.dup
        # drop the XML declaration and the <XPath> open tag when the
        # expression arrives wrapped (the suite's .xpath files): each
        # tag ends at its first '>'
        if (decl = text.index("<?"))
          gt = text.index("?>", decl)
          text = text[(gt + 2)..] if gt
        end
        if (xopen = text.index("<XPath"))
          gt = text.index(">", xopen)
          text = text[(gt + 1)..] if gt
        end
        # strip <!-- --> comments by index (no regex backtracking)
        loop do
          open_c = text.index("<!--")
          break unless open_c

          close_c = text.index("-->", open_c + 4)
          text = close_c ? text[0...open_c] + text[(close_c + 3)..] : text[0...open_c]
        end
        text.squeeze(" ")
      end

      # The '(' ... ')' union of the idiom, then its '[' predicate
      # bracket. Returns [inside, after] where inside is the bracket
      # content and after is the text past the closing ']', or
      # [nil, ""] when the bracket never closes. Quotes and nested
      # brackets/parentheses are honored (index-based, no regex).
      def self.bracket_contents(text, open_pos)
        depth = 1
        i = open_pos + 1
        quote = nil
        while i < text.length
          ch = text[i]
          if quote
            quote = nil if ch == quote
          elsif QUOTE_CHARS.include?(ch)
            quote = ch
          elsif ch == "["
            depth += 1
          elsif ch == "]"
            depth -= 1
            return [text[(open_pos + 1)...i], text[(i + 1)..].to_s] if depth.zero?
          end
          i += 1
        end
        [nil, ""]
      end

      # The namespace declarations carried by the suite's <XPath>
      # wrapper element — the XPath expression's static namespace
      # context (XPath 1.0 §2.3: prefix resolution in a node test uses
      # the expression's declarations, not the source document's).
      def self.wrapper_namespaces(xpath)
        map = {}
        open = xpath.index("<XPath")
        return map unless open

        gt = xpath.index(">", open)
        return map unless gt

        tag = xpath[open..gt]
        tag.scan(/xmlns:([A-Za-z_][\w.-]*)\s*=\s*"([^"]*)"/) { |p, u| map[p] = u }
        tag.scan(/xmlns:([A-Za-z_][\w.-]*)\s*=\s*'([^']*)'/) { |p, u| map[p] = u }
        map
      end

      QUOTE_CHARS = ['"', "'"].freeze
      IDIOM_OPEN = /\A\s*\(\/\/\.\s*\|\s*\/\/@\*\s*\|\s*\/\/namespace::\*\)\s*\[/
      FAST_PREDICATE = /\Aancestor-or-self::([A-Za-z_][\w.-]*)(?::([\w.-]+))?\z/

      # The subtree roots whose ancestor-or-self chain touches
      # prefix:name (resolved through the expression's namespace
      # bindings, falling back to a document scan), with deeper
      # matches subsumed by their topmost ancestor.
      def self.select_ancestor_or_self(root_node, prefix, local_name,
                                       namespaces = {})
        target_uri = prefix ? (namespaces[prefix] || scan_prefix_uri(root_node, prefix)) : nil

        tops = []
        collect = lambda do |el|
          hit =
            if prefix
              !target_uri.nil? && el.namespace_uri == target_uri &&
                el.name == local_name
            else
              (el.namespace_uri.nil? || el.namespace_uri.empty?) &&
                el.name == local_name
            end
          if hit
            tops << el
          else
            el.children.each { |c| collect.call(c) if c.node_type == :element }
          end
        end
        root_node.children.each { |c| collect.call(c) if c.node_type == :element }
        tops
      end

      def self.scan_prefix_uri(root_node, prefix)
        stack = root_node.children.select { |c| c.node_type == :element }
        until stack.empty?
          el = stack.pop
          el.namespace_nodes.each do |ns|
            return ns.uri if ns.prefix == prefix
          end
          el.children.each { |c| stack << c if c.node_type == :element }
        end
        nil
      end
    end
  end
end
