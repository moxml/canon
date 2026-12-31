# frozen_string_literal: true

module Canon
  module Merge
    # XML and HTML structural three-way merge (moxml/canon#478,
    # moxml/canon-rs#41).
    #
    # The XML/HTML lane mirrors the JSON/YAML merge semantics on the
    # element tree instead of the data tree:
    #
    # * *Inputs* are normalized through the format's canonical form
    #   first — C14N 1.1 with comments for XML, the HTML canonical form
    #   for HTML — so formatting, attribute order, CDATA vs text and
    #   entity-spelling differences vanish before the merge. Equality
    #   compares expanded names (`{namespace-uri}local`), so namespace
    #   prefix spelling never conflicts either.
    # * *Attributes* merge as a map keyed by expanded name: identical
    #   edits apply once, one-sided additions/deletions/changes apply,
    #   both sides adding the same attribute differently is a
    #   `:add_add` conflict, one side modifying while the other deletes
    #   is a `:modify_delete` conflict, and differing changes are a
    #   `:value` conflict.
    # * *Element children* align by identity attribute — `xml:id` for
    #   XML, `id` for HTML, or a caller-supplied attribute
    #   (`identity_attribute:`) — and fall back to canonical-subtree
    #   equality plus positional alignment for unkeyed nodes (including
    #   text, comments and processing instructions). Each side's edits
    #   are expressed as hunks over the base children; non-overlapping
    #   hunks compose, overlapping hunks with identical results merge
    #   once, an overlapping keyed region resolves element by element
    #   (producing `:add_add` / `:modify_delete` conflicts for elements
    #   added or deleted on one side), an equal-length overlap recurses
    #   positionally, and any other overlap is a `:sequence_overlap`
    #   conflict at the parent's selector with the conflicting
    #   base/ours/theirs slices.
    # * *Elements, text, comments, processing instructions* merge by
    #   canonical equality: equal edits are taken once, a one-sided edit
    #   wins, and pairwise-different edits recurse (elements with the
    #   same expanded name) or report a `:value` conflict.
    #
    # == Conflict paths
    #
    # Conflict paths use the RFC 5261 selector shape of
    # {Canon::Patch::Xml}, rooted at the document:
    #
    # * an element step is its qualified name (`doc`, `a:item`), with a
    #   one-based predicate among same-expanded-name siblings when there
    #   is more than one (`doc/item[2]`);
    # * an attribute step is `@qname` (`doc/item[2]/@status`,
    #   `doc/@xml:id`); a namespaced attribute added by both sides with
    #   different prefixes uses `@{uri}local`;
    # * text, comment and processing-instruction steps are `text()[n]`,
    #   `comment()[n]` and `processing-instruction('target')[n]` (the
    #   predicate is omitted for a PI when it is the only sibling of its
    #   target);
    # * an element inserted by both sides (an `add_add` conflict)
    #   carries an explicit positional predicate counted in the base
    #   parent (`doc/item[3]`), and a document-level conflict path is
    #   empty.
    #
    # Conflict values are Strings: the attribute value, the text or
    # comment content, or the serialized node (for elements and
    # processing instructions). A sequence-region conflict carries
    # Arrays of those values.
    #
    # == Output
    #
    # The merged document is rendered in the format's canonical form:
    # C14N 1.1 *with comments* for XML (comments and processing
    # instructions survive the merge), and the HTML canonical form for
    # HTML (`:html` keeps the XHTML lane when the inputs are XHTML).
    # Conflict detection is symmetric: swapping `ours` and `theirs`
    # yields the same conflict paths, reasons and values (swapped), and
    # a clean merge is commutative.
    module Markup
      XML_NAMESPACE_URI = "http://www.w3.org/XML/1998/namespace"

      HTML_VOID_ELEMENTS = %w[
        area base br col embed hr img input link meta param source track wbr
      ].freeze

      HTML_RAW_TEXT_ELEMENTS = %w[
        script style xmp iframe noembed noframes plaintext
      ].freeze

      HTML_RCDATA_ELEMENTS = %w[textarea title].freeze

      HTML_BLOCK_ELEMENTS = Canon::Formatters::HtmlFormatterBase::BLOCK_ELEMENTS
      HTML_WHITESPACE_SENSITIVE_ELEMENTS =
        Canon::Formatters::HtmlFormatterBase::WHITESPACE_SENSITIVE_ELEMENTS

      # An attribute: expanded name parts plus the lexical spelling.
      Attr = Struct.new(:ns, :local, :prefix, :value) do
        def qname
          prefix && !prefix.empty? ? "#{prefix}:#{local}" : local
        end
      end

      # A tree node of the normalized input.
      Node = Struct.new(:kind, :name, :ns, :prefix, :declarations, :attrs,
                        :text, :children) do
        def qname
          prefix && !prefix.empty? ? "#{prefix}:#{name}" : name
        end
      end

      Doc = Struct.new(:children)

      Context = Struct.new(:lane, :format, :identity)

      # Expanded-name identity target (`ns` nil means the no-namespace
      # attribute).
      ExpandedIdentity = Struct.new(:ns, :local)

      # Lexical qualified-name identity target for a caller-supplied
      # prefix that cannot be resolved before parsing.
      QualifiedIdentity = Struct.new(:prefix, :local)

      # Resolved keyed-element component under merge.
      KeyedInputs = Struct.new(
        :base_slice, :ours_result, :theirs_result,
        :base_keys, :ours_keys, :theirs_keys,
        :base_positions, :ours_entries, :theirs_entries,
        :span_start, :base_siblings, :parent_path
      )

      module_function

      # Structurally merge three XML or HTML documents.
      #
      # @param base [String] the common ancestor document
      # @param ours [String] our document
      # @param theirs [String] their document
      # @param format [Symbol] :xml, :html, :html4 or :html5
      # @param identity_attribute [String, nil] element identity
      #   attribute: nil selects the format default (`xml:id` for XML,
      #   `id` for HTML), `""` disables identity alignment, a bare name
      #   matches the no-namespace attribute, `prefix:local` a
      #   qualified attribute (`xml:local` resolves the `xml` prefix)
      #   and `{uri}local` matches the expanded name
      # @return [Hash] `{ merged:, conflicts:, clean: }`
      def merge(base, ours, theirs, format, identity_attribute: nil)
        base_doc = parse_input(base, format)
        ours_doc = parse_input(ours, format)
        theirs_doc = parse_input(theirs, format)
        lane = output_lane(format, base, ours, theirs)
        ctx = Context.new(lane, format,
                          identity_target(identity_attribute, format))
        conflicts = []
        children = merge_children(base_doc.children, ours_doc.children,
                                  theirs_doc.children, "", ctx, conflicts)
        conflicts = Canon::Merge.sort_conflicts(conflicts)
        {
          merged: render_document(Doc.new(children), ctx),
          conflicts: conflicts,
          clean: conflicts.empty?,
        }
      end

      # -- lanes -------------------------------------------------------------

      def output_lane(format, base, ours, theirs)
        return :xml if format == :xml
        return :html5 unless format == :html

        [base, ours, theirs].any? { |input| xhtml_input?(input) } ? :xhtml : :html5
      end

      # Ruby `Canon::Formatters::HtmlFormatter.xhtml?`: XHTML input is
      # treated as XML (XML parse + XML-shaped serialization).
      def xhtml_input?(input)
        return true if input.include?("XHTML") ||
          input.include?('xmlns="http://www.w3.org/1999/xhtml"')

        input.match?(/xmlns:\w+/)
      end

      # -- parsing -----------------------------------------------------------

      def parse_input(input, format)
        unless input.is_a?(String)
          raise Canon::Error,
                "XML/HTML merge inputs must be Strings (format: #{format})"
        end

        case format
        when :xml then parse_xml_input(input)
        when :html, :html4, :html5 then parse_html_input(input, format)
        else raise Canon::Error, "Unsupported merge format: #{format}"
        end
      end

      def parse_xml_input(input)
        strict_xml_document(input)
        canonical = Canon::Xml::C14n.canonicalize(input, with_comments: true)
        from_moxml_document(strict_xml_document(canonical))
      end

      def strict_xml_document(xml)
        Canon::XmlParsing.moxml_context.parse(xml, noblanks: true)
      rescue Moxml::ParseError => e
        raise Canon::Error, "XML parse error: #{e.message}"
      end

      def parse_html_input(input, format)
        canonical = Canon.format(input, format)
        if format == :html && xhtml_input?(input)
          return from_moxml_document(strict_xml_document(canonical))
        end

        tree = from_moxml_document(html_document(canonical))
        prune_html_formatting_whitespace(tree)
        tree
      rescue Moxml::ParseError => e
        raise Canon::Error, "HTML parse error: #{e.message}"
      end

      def html_document(canonical)
        Canon::Html::DataModel.engine_html_parse(canonical)
      end

      def from_moxml_document(doc)
        children = []
        Canon::XmlParsing.children(doc).each do |child|
          next if textish_moxml?(child)

          node = from_moxml_node(child)
          push_child(children, node) if node
        end
        Doc.new(children)
      end

      def from_moxml_node(node)
        if Canon::XmlParsing.element?(node)
          from_moxml_element(node)
        elsif textish_moxml?(node)
          Node.new(:text, "", nil, nil, [], [], text_of(node), [])
        elsif Canon::XmlParsing.comment?(node)
          Node.new(:comment, "", nil, nil, [], [], text_of(node), [])
        elsif Canon::XmlParsing.processing_instruction?(node)
          Node.new(:pi,
                   Canon::XmlParsing.processing_instruction_target(node),
                   nil, nil, [], [],
                   Canon::XmlParsing.processing_instruction_data(node), [])
        elsif node.is_a?(Moxml::Doctype)
          Node.new(:doctype, doctype_name(node), nil, nil, [], [],
                   node.text.to_s, [])
        end
      end

      def textish_moxml?(node)
        Canon::XmlParsing.text_node?(node) || Canon::XmlParsing.cdata?(node)
      end

      def text_of(node)
        Canon::XmlParsing.text_content(node)
      end

      def doctype_name(node)
        name = node.name.to_s
        name.empty? ? "html" : name
      end

      def from_moxml_element(element)
        declarations = Canon::XmlParsing.namespace_definitions(element).map do |decl|
          [normalize_name(decl.prefix), decl.href.to_s]
        end
        attrs = Canon::XmlParsing.attributes(element).map do |attr|
          moxml_attribute(attr)
        end
        children = []
        Canon::XmlParsing.children(element).each do |child|
          next if child.is_a?(Moxml::Doctype)

          node = from_moxml_node(child)
          push_child(children, node) if node
        end
        Node.new(:element, element.name.to_s,
                 normalize_name(element.namespace_uri),
                 normalize_name(element.namespace_prefix),
                 declarations, attrs, "", children)
      end

      def moxml_attribute(attr)
        namespace = attr.namespace
        prefix = normalize_name(namespace&.prefix)
        ns = normalize_name(namespace&.href)
        ns = XML_NAMESPACE_URI if ns.nil? && prefix == "xml"
        Attr.new(ns, attr.name.to_s, prefix, attr.value.to_s)
      end

      def normalize_name(value)
        text = value.to_s
        text.empty? ? nil : text
      end

      # Appends a child, coalescing adjacent text nodes (the XPath data
      # model has one text node per run).
      def push_child(children, node)
        if node.kind == :text && children.last&.kind == :text
          children.last.text = children.last.text + node.text
          return
        end

        children << node
      end

      # Drops the block-spacing whitespace text nodes the HTML canonical
      # formatter inserts between adjacent block elements. The final
      # canonical render re-inserts them, so the merged tree is free of
      # formatting noise while every semantically visible space (inline
      # runs, whitespace-sensitive elements) is kept.
      def prune_html_formatting_whitespace(doc)
        prune_html_children(doc.children, false)
      end

      def prune_html_children(children, inside_sensitive)
        return if inside_sensitive || children.empty?

        keep = html_whitespace_keep_mask(children)
        kept = children.each_with_index.filter_map do |node, index|
          next nil unless keep[index]

          if node.kind == :element
            prune_html_children(node.children,
                                html_whitespace_sensitive?(node.name))
          end
          node
        end
        children.replace(kept)
      end

      def html_whitespace_keep_mask(children)
        Array.new(children.length) do |index|
          node = children[index]
          next true unless node.kind == :text &&
            node.text.match?(Canon::Xml::WhitespacePolicy::STRIP_ONLY)

          previous = children[0...index].reverse.find do |sibling|
            sibling.kind == :element
          end
          following = children[(index + 1)..].find do |sibling|
            sibling.kind == :element
          end
          !(previous && html_block?(previous.name) &&
            following && html_block?(following.name))
        end
      end

      def html_block?(name)
        HTML_BLOCK_ELEMENTS.any? { |candidate| candidate.casecmp?(name) }
      end

      def html_whitespace_sensitive?(name)
        HTML_WHITESPACE_SENSITIVE_ELEMENTS.any? do |candidate|
          candidate.casecmp?(name)
        end
      end

      # -- canonical equality ------------------------------------------------

      def push_field(out, value)
        out << value.bytesize.to_s << ":" << value << ","
      end

      def expanded_name(namespace, local)
        namespace && !namespace.empty? ? "{#{namespace}}#{local}" : local
      end

      def canonical_key(node)
        out = +""
        canonical_key_into(node, out)
        out
      end

      def canonical_key_into(node, out)
        case node.kind
        when :element then element_canonical_key_into(node, out)
        when :text
          out << "T"
          push_field(out, node.text)
        when :comment
          out << "C"
          push_field(out, node.text)
        when :pi
          out << "P"
          push_field(out, node.name)
          push_field(out, node.text)
        when :doctype
          out << "D"
          push_field(out, node.name)
          push_field(out, node.text)
        end
      end

      def element_canonical_key_into(node, out)
        out << "E"
        push_field(out, node.ns || "")
        push_field(out, node.name)
        out << "["
        node.attrs.sort_by { |attr| [attr.ns || "", attr.local] }.each do |attr|
          push_field(out, attr.ns || "")
          push_field(out, attr.local)
          push_field(out, attr.value)
        end
        out << "]("
        node.children.each { |child| canonical_key_into(child, out) }
        out << ")"
      end

      def canonical_eq?(left, right)
        canonical_key(left) == canonical_key(right)
      end

      def lists_equal(left, right)
        left.length == right.length &&
          left.each_with_index.all? do |node, index|
            canonical_eq?(node, right[index])
          end
      end

      def same_expanded_element?(left, right)
        left.kind == :element && right.kind == :element &&
          left.name == right.name && left.ns == right.ns
      end

      # Deterministic, side-symmetric choice between canonically equal
      # nodes: the lexicographically smaller serialized spelling.
      def choose_node(left, right, ctx)
        serialize_node(left, ctx) <= serialize_node(right, ctx) ? left : right
      end

      def choose_list(left, right, ctx)
        left_key = left.map { |node| serialize_node(node, ctx) }
        right_key = right.map { |node| serialize_node(node, ctx) }
        (left_key <=> right_key) <= 0 ? left : right
      end

      # -- identity attributes -----------------------------------------------

      def identity_target(name, format)
        resolved = if name.nil?
                     default_identity_attribute(format)
                   else
                     name.to_s
                   end
        return nil if resolved.nil? || resolved.empty?

        parse_identity_target(resolved)
      end

      def default_identity_attribute(format)
        case format
        when :xml then "xml:id"
        when :html, :html4, :html5 then "id"
        end
      end

      def parse_identity_target(name)
        expanded = parse_clark_identity(name)
        return expanded if expanded

        if name.include?(":")
          prefix, local = name.split(":", 2)
          return ExpandedIdentity.new(XML_NAMESPACE_URI, local) if prefix == "xml"

          return QualifiedIdentity.new(prefix, local)
        end
        ExpandedIdentity.new(nil, name)
      end

      def parse_clark_identity(name)
        return nil unless name.start_with?("{")

        close = name.index("}")
        return nil unless close

        uri = name[1...close]
        local = name[(close + 1)..]
        ExpandedIdentity.new(uri.empty? ? nil : uri, local)
      end

      def identity_value(node, target)
        return nil unless node.kind == :element

        attr = node.attrs.find { |candidate| identity_match?(candidate, target) }
        attr&.value
      end

      def identity_match?(attr, target)
        case target
        when ExpandedIdentity
          attr.local == target.local && attr.ns == target.ns
        when QualifiedIdentity
          attr.local == target.local && attr.prefix == target.prefix
        end
      end

      # The identity key of an element: expanded element name plus the
      # configured identity attribute's value.
      def node_identity_key(node, target)
        value = identity_value(node, target)
        return nil if value.nil?

        key = +"I"
        push_field(key, node.ns || "")
        push_field(key, node.name)
        push_field(key, value)
        key
      end

      # The LCS alignment key: the identity key for elements carrying the
      # configured identity attribute, the canonical subtree key otherwise.
      def alignment_key(node, ctx)
        if ctx.identity
          key = node_identity_key(node, ctx.identity)
          return key if key
        end
        key = +"K"
        push_field(key, canonical_key(node))
        key
      end

      # -- conflict paths ----------------------------------------------------

      def join_path(parent, step)
        parent.empty? ? step : "#{parent}/#{step}"
      end

      # The selector step of `siblings[index]` in the base tree, mirroring
      # the RFC 5261 selector grammar of {Canon::Patch::Xml}.
      def base_child_step(siblings, index)
        node = siblings[index]
        case node.kind
        when :element then element_child_step(siblings, index, node)
        when :text then text_step(siblings, index)
        when :comment then comment_child_step(siblings, index)
        when :pi then pi_child_step(siblings, index, node)
        when :doctype then "doctype()"
        end
      end

      def element_child_step(siblings, index, node)
        positions = siblings.each_index.select do |position|
          same_expanded_element?(siblings[position], node)
        end
        name = node.qname
        return name unless positions.length > 1

        ordinal = positions.index(index).to_i + 1
        "#{name}[#{ordinal}]"
      end

      def text_step(siblings, index)
        positions = siblings.each_index.select do |position|
          siblings[position].kind == :text
        end
        "text()[#{positions.index(index).to_i + 1}]"
      end

      def comment_child_step(siblings, index)
        positions = siblings.each_index.select do |position|
          siblings[position].kind == :comment
        end
        "comment()[#{positions.index(index).to_i + 1}]"
      end

      def pi_child_step(siblings, index, node)
        positions = siblings.each_index.select do |position|
          sibling = siblings[position]
          sibling.kind == :pi && sibling.name == node.name
        end
        base = "processing-instruction('#{node.name}')"
        return base unless positions.length > 1

        ordinal = positions.index(index).to_i + 1
        "#{base}[#{ordinal}]"
      end

      def child_path(parent, siblings, index)
        join_path(parent, base_child_step(siblings, index))
      end

      # The selector step of an element inserted at `gap_index` in the
      # base sibling list (a symmetric name from the two sides and an
      # explicit positional predicate counted in the base parent).
      def inserted_element_step(siblings, gap_index, ours, theirs)
        name = if ours.qname == theirs.qname
                 ours.qname
               elsif ours.ns && ours.ns == theirs.ns
                 expanded_name(ours.ns, ours.name)
               else
                 ours.qname
               end
        count = siblings[0, [gap_index, siblings.length].min].count do |sibling|
          same_expanded_element?(sibling, ours)
        end
        "#{name}[#{count + 1}]"
      end

      def inserted_element_path(parent, siblings, gap_index, ours, theirs)
        join_path(parent,
                  inserted_element_step(siblings, gap_index, ours, theirs))
      end

      def attr_step_name(base_attr, ours_attr, theirs_attr)
        return base_attr.qname if base_attr
        return ours_attr.qname if ours_attr && theirs_attr.nil?
        return theirs_attr.qname if ours_attr.nil? && theirs_attr
        return "" unless ours_attr && theirs_attr

        return ours_attr.qname if ours_attr.qname == theirs_attr.qname

        if ours_attr.ns && !ours_attr.ns.empty?
          "{#{ours_attr.ns}}#{ours_attr.local}"
        else
          ours_attr.local
        end
      end

      # -- conflict construction ---------------------------------------------

      def push_conflict(path, base_value, ours_value, theirs_value, reason,
                        conflicts)
        conflicts << {
          path: path,
          base: base_value,
          ours: ours_value,
          theirs: theirs_value,
          reason: reason,
        }
      end

      def node_value(node, ctx)
        case node.kind
        when :text, :comment then node.text
        else serialize_node(node, ctx)
        end
      end

      def list_value(nodes, ctx)
        nodes.map { |node| node_value(node, ctx) }
      end

      # -- child-sequence merge ----------------------------------------------

      def merge_children(base, ours, theirs, parent_path, ctx, conflicts)
        return choose_list(ours, theirs, ctx) if lists_equal(ours, theirs)
        return theirs if lists_equal(ours, base)
        return ours if lists_equal(theirs, base)

        ours_hunks = side_hunks(base, ours, ctx)
        theirs_hunks = side_hunks(base, theirs, ctx)
        return base if ours_hunks.empty? && theirs_hunks.empty?

        paired, union_find = pair_child_hunks(ours_hunks, theirs_hunks)
        plan = []
        ours_hunks.each_with_index { |hunk, index| plan << hunk if paired[index] }
        group_child_hunks(ours_hunks, theirs_hunks, paired, union_find)
          .each do |group|
            plan.concat(resolve_child_group(group, base, parent_path, ctx,
                                            conflicts))
          end
        assemble_child_plan(plan, base)
      end

      def hunks_equal?(left, right)
        return false unless left.start == right.start && left.stop == right.stop

        lists_equal(left.items, right.items)
      end

      def pair_child_hunks(ours_hunks, theirs_hunks)
        ours_count = ours_hunks.length
        total = ours_count + theirs_hunks.length
        union_find = UnionFind.new(total)
        paired = Array.new(total, false)
        ours_hunks.each_with_index do |ours_hunk, ours_index|
          theirs_hunks.each_with_index do |theirs_hunk, theirs_index|
            if hunks_equal?(ours_hunk, theirs_hunk)
              paired[ours_index] = true
              paired[ours_count + theirs_index] = true
              break
            end
            next unless Canon::Merge.hunks_overlap?(ours_hunk, theirs_hunk)

            union_find.union(ours_index, ours_count + theirs_index)
          end
        end
        [paired, union_find]
      end

      def group_child_hunks(ours_hunks, theirs_hunks, paired, union_find)
        ours_count = ours_hunks.length
        groups = {}
        (ours_count + theirs_hunks.length).times do |index|
          next if paired[index]

          group = (groups[union_find.find(index)] ||= ComponentGroup.new([], []))
          if index < ours_count
            group.ours << ours_hunks[index]
          else
            group.theirs << theirs_hunks[index - ours_count]
          end
        end
        groups.values.sort_by { |group| Canon::Merge.group_span(group) }
      end

      def resolve_child_group(group, base, parent_path, ctx, conflicts)
        return group.theirs if group.ours.empty?
        return group.ours if group.theirs.empty?

        span_start, span_stop = Canon::Merge.group_span(group)
        base_slice = base[span_start...span_stop]
        ours_result = Canon::Merge.splice_component(base, span_start, span_stop,
                                                    group.ours)
        theirs_result = Canon::Merge.splice_component(base, span_start,
                                                      span_stop,
                                                      group.theirs)
        if lists_equal(ours_result, theirs_result)
          return [Hunk.new(span_start, span_stop,
                           choose_list(ours_result, theirs_result, ctx))]
        end
        keyed = resolve_keyed_component(base_slice, ours_result, theirs_result,
                                        span_start, base, parent_path, ctx,
                                        conflicts)
        return [Hunk.new(span_start, span_stop, keyed)] if keyed

        resolve_positional_group(base_slice, ours_result, theirs_result,
                                 span_start, span_stop, base, parent_path, ctx,
                                 conflicts)
      end

      def resolve_positional_group(base_slice, ours_result, theirs_result,
                                   span_start, span_stop, base, parent_path,
                                   ctx, conflicts)
        if positional_overlap?(base_slice, ours_result, theirs_result)
          items = positional_merge_items(base_slice, ours_result, theirs_result,
                                         span_start, base, parent_path, ctx,
                                         conflicts)
          return [Hunk.new(span_start, span_stop, items)]
        end

        push_conflict(parent_path,
                      list_value(base_slice, ctx),
                      list_value(ours_result, ctx),
                      list_value(theirs_result, ctx),
                      :sequence_overlap, conflicts)
        [Hunk.new(span_start, span_stop, ours_result)]
      end

      def positional_overlap?(base_slice, ours_result, theirs_result)
        !base_slice.empty? &&
          ours_result.length == base_slice.length &&
          theirs_result.length == base_slice.length
      end

      def positional_merge_items(base_slice, ours_result, theirs_result,
                                 span_start, base, parent_path, ctx, conflicts)
        base_slice.each_with_index.map do |base_node, index|
          path = child_path(parent_path, base, span_start + index)
          merge_node(base_node, ours_result[index], theirs_result[index],
                     path, ctx, conflicts)
        end
      end

      def assemble_child_plan(plan, base)
        output = []
        cursor = 0
        sorted_child_plan(plan).each do |hunk|
          output.concat(base[cursor...hunk.start])
          output.concat(hunk.items)
          cursor = hunk.stop
        end
        output.concat(base[cursor..] || [])
      end

      def sorted_child_plan(plan)
        plan.each_with_index.sort_by do |hunk, index|
          [hunk.start, hunk.stop, index]
        end.map(&:first)
      end

      # Expresses `side` against `base` as disjoint hunks in base order.
      def side_hunks(base, side, ctx)
        return [] if lists_equal(base, side)
        return [Hunk.new(0, 0, side.dup)] if base.empty?
        return [Hunk.new(0, base.length, [])] if side.empty?

        if base.length * side.length >
            Canon::Merge::ARRAY_MERGE_CELL_BUDGET
          return [Hunk.new(0, base.length, side.dup)]
        end

        pairs = alignment_pairs(base, side, ctx)
        moved = moved_identity_pairs(base, side, pairs, ctx)
        return gap_hunks(base, side, pairs) if moved.empty?

        moved_region_hunks(base, side, pairs, moved)
      end

      def alignment_pairs(base, side, ctx)
        base_keys = base.map { |node| alignment_key(node, ctx) }
        side_keys = side.map { |node| alignment_key(node, ctx) }
        Canon::Merge.lcs_pairs(base_keys, side_keys)
      end

      # The plain hunk construction over matched pairs: an unmatched gap
      # is a replacement/insertion/deletion hunk, and a pair whose
      # content changed (matched by identity key) is a one-element
      # replacement hunk.
      def gap_hunks(base, side, pairs)
        hunks = []
        next_base = 0
        next_side = 0
        pairs.each do |base_index, side_index|
          if next_base < base_index || next_side < side_index
            hunks << Hunk.new(next_base, base_index,
                              side[next_side...side_index])
          end
          unless canonical_eq?(base[base_index], side[side_index])
            hunks << Hunk.new(base_index, base_index + 1, [side[side_index]])
          end
          next_base = base_index + 1
          next_side = side_index + 1
        end
        if next_base < base.length || next_side < side.length
          hunks << Hunk.new(next_base, base.length, side[next_side..] || [])
        end
        hunks
      end

      # Unmatched base/side elements sharing an identity key (unique on
      # both sides, and not already matched by the LCS pairs) are moved
      # elements.
      def moved_identity_pairs(base, side, pairs, ctx)
        identity = ctx.identity
        return [] unless identity

        matched_base = Array.new(base.length, false)
        matched_side = Array.new(side.length, false)
        pairs.each do |base_index, side_index|
          next unless base_index < matched_base.length &&
            side_index < matched_side.length

          matched_base[base_index] = true
          matched_side[side_index] = true
        end
        base_by_key = unmatched_identity_indices(base, matched_base, identity)
        side_by_key = unmatched_identity_indices(side, matched_side, identity)
        moved = []
        base_by_key.each do |key, base_indices|
          next unless base_indices.length == 1

          side_indices = side_by_key[key]
          next unless side_indices && side_indices.length == 1

          moved << [base_indices[0], side_indices[0]]
        end
        moved.sort
      end

      def unmatched_identity_indices(nodes, matched, identity)
        indices = Hash.new { |hash, key| hash[key] = [] }
        nodes.each_with_index do |node, index|
          next if matched[index]

          key = node_identity_key(node, identity)
          indices[key] << index if key
        end
        indices
      end

      # A keyed element that exists in both base and side but fell
      # outside the LCS pairs was moved. Express the reordered region as
      # one replacement hunk, expanded until every LCS anchor is wholly
      # inside or wholly outside and no anchor is crossed by a move.
      def moved_region_hunks(base, side, pairs, moved)
        base_min, base_max, side_min, side_max = move_region(moved, pairs)
        hunks = []
        prefix_pairs = pairs.select { |bi, si| bi < base_min && si < side_min }
        hunks.concat(gap_hunks(base[0...base_min], side[0...side_min],
                               prefix_pairs))
        hunks << Hunk.new(base_min, base_max + 1, side[side_min..side_max])
        base_offset = base_max + 1
        side_offset = side_max + 1
        suffix_pairs = pairs.select do |bi, si|
          bi > base_max && si > side_max
        end.map { |bi, si| [bi - base_offset, si - side_offset] }
        gap_hunks(base[base_offset..] || [], side[side_offset..] || [],
                  suffix_pairs).each do |hunk|
          hunks << Hunk.new(hunk.start + base_offset,
                            hunk.stop + base_offset, hunk.items)
        end
        hunks
      end

      def move_region(moved, pairs)
        base_min, base_max = moved_bounds(moved, 0)
        side_min, side_max = moved_bounds(moved, 1)
        loop do
          changed = false
          pairs.each do |base_index, side_index|
            next unless anchor_affected?(moved, base_index, side_index,
                                         base_min, base_max,
                                         side_min, side_max)

            next_min_max = [
              [base_min, base_index].min, [base_max, base_index].max,
              [side_min, side_index].min, [side_max, side_index].max
            ]
            next if next_min_max == [base_min, base_max, side_min, side_max]

            base_min, base_max, side_min, side_max = next_min_max
            changed = true
          end
          break unless changed
        end
        [base_min, base_max, side_min, side_max]
      end

      def moved_bounds(moved, slot)
        values = moved.map { |pair| pair[slot] }
        values.empty? ? [0, 0] : values.minmax
      end

      def anchor_affected?(moved, base_index, side_index,
                           base_min, base_max, side_min, side_max)
        base_in = base_index.between?(base_min, base_max)
        side_in = side_index.between?(side_min, side_max)
        crossed = moved.any? do |moved_base, moved_side|
          (base_index > moved_base && side_index < moved_side) ||
            (base_index < moved_base && side_index > moved_side)
        end
        base_in != side_in || crossed
      end

      # -- keyed components --------------------------------------------------

      def resolve_keyed_component(base_slice, ours_result, theirs_result,
                                  span_start, base_siblings, parent_path, ctx,
                                  conflicts)
        inputs = build_keyed_inputs(base_slice, ours_result, theirs_result,
                                    span_start, base_siblings, parent_path, ctx)
        return nil unless inputs

        outputs = keyed_outputs(inputs, ctx, conflicts)
        order = keyed_order(inputs, outputs, ctx, conflicts)
        insertions = keyed_insertions(inputs, ctx, conflicts)
        assemble_keyed_component(order, outputs, inputs, insertions)
      end

      def build_keyed_inputs(base_slice, ours_result, theirs_result, span_start,
                             base_siblings, parent_path, ctx)
        identity = ctx.identity
        return nil unless identity

        base_keys = identity_keys(base_slice, identity)
        ours_keys = identity_keys(ours_result, identity)
        theirs_keys = identity_keys(theirs_result, identity)
        return nil unless base_keys && ours_keys && theirs_keys
        return nil if duplicate_keys?(base_keys, ours_keys, theirs_keys)

        KeyedInputs.new(
          base_slice, ours_result, theirs_result,
          base_keys, ours_keys, theirs_keys,
          positions_map(base_keys),
          entries_map(ours_keys, ours_result),
          entries_map(theirs_keys, theirs_result),
          span_start, base_siblings, parent_path
        )
      end

      def identity_keys(nodes, identity)
        keys = nodes.map { |node| node_identity_key(node, identity) }
        keys.any?(&:nil?) ? nil : keys
      end

      def duplicate_keys?(*key_lists)
        key_lists.any? { |keys| keys.length != keys.uniq.length }
      end

      def positions_map(keys)
        positions = {}
        keys.each_with_index { |key, index| positions[key] = index }
        positions
      end

      def entries_map(keys, nodes)
        entries = {}
        keys.each_with_index { |key, index| entries[key] = nodes[index] }
        entries
      end

      def keyed_outputs(inputs, ctx, conflicts)
        outputs = Array.new(inputs.base_keys.length)
        inputs.base_keys.each_with_index do |base_key, base_index|
          path = child_path(inputs.parent_path, inputs.base_siblings,
                            inputs.span_start + base_index)
          outputs[base_index] = merge_keyed_element(
            inputs.base_slice[base_index],
            inputs.ours_entries[base_key],
            inputs.theirs_entries[base_key],
            path, ctx, conflicts
          )
        end
        outputs
      end

      # Returns the merged node, or nil when the element is deleted (an
      # ours deletion wins).
      def merge_keyed_element(base_node, ours_node, theirs_node, path, ctx,
                              conflicts)
        if ours_node && theirs_node
          return merge_node(base_node, ours_node, theirs_node, path, ctx,
                            conflicts)
        end

        if ours_node
          unless canonical_eq?(ours_node, base_node)
            push_conflict(path, node_value(base_node, ctx),
                          node_value(ours_node, ctx), nil, :modify_delete,
                          conflicts)
            return ours_node
          end
          return nil
        end
        if theirs_node && !canonical_eq?(theirs_node, base_node)
          push_conflict(path, node_value(base_node, ctx), nil,
                        node_value(theirs_node, ctx), :modify_delete, conflicts)
        end
        nil
      end

      def keyed_order(inputs, outputs, ctx, conflicts)
        order = keyed_order_choice(inputs, outputs, ctx, conflicts)
        inputs.base_keys.each_with_index do |base_key, base_index|
          order << base_key if outputs[base_index] && !order.include?(base_key)
        end
        order
      end

      def keyed_order_choice(inputs, outputs, ctx, conflicts)
        ours_sequence = inputs.ours_keys.select do |key|
          inputs.base_positions.key?(key)
        end
        theirs_sequence = inputs.theirs_keys.select do |key|
          inputs.base_positions.key?(key)
        end
        ours_reordered = ours_sequence !=
          base_order_restricted(inputs.base_keys, inputs.ours_keys)
        theirs_reordered = theirs_sequence !=
          base_order_restricted(inputs.base_keys, inputs.theirs_keys)
        if ours_reordered && !theirs_reordered
          ours_sequence
        elsif theirs_reordered && !ours_reordered
          theirs_sequence
        elsif ours_reordered && theirs_reordered
          keyed_reorder_conflict(inputs, ours_sequence, theirs_sequence, ctx,
                                 conflicts)
        else
          base_compact_order(inputs.base_keys, outputs)
        end
      end

      def keyed_reorder_conflict(inputs, ours_sequence, theirs_sequence, ctx,
                                 conflicts)
        return ours_sequence if ours_sequence == theirs_sequence

        push_conflict(inputs.parent_path,
                      list_value(inputs.base_slice, ctx),
                      list_value(inputs.ours_result, ctx),
                      list_value(inputs.theirs_result, ctx),
                      :sequence_overlap, conflicts)
        ours_sequence
      end

      def base_compact_order(base_keys, outputs)
        order = []
        base_keys.each_with_index { |key, index| order << key if outputs[index] }
        order
      end

      # Base order restricted to the keys present in `keys`.
      def base_order_restricted(base_keys, keys)
        base_keys.select { |key| keys.include?(key) }
      end

      def keyed_insertions(inputs, ctx, conflicts)
        ours_anchors = insertion_anchors(inputs.ours_keys,
                                         inputs.base_positions)
        theirs_anchors = insertion_anchors(inputs.theirs_keys,
                                           inputs.base_positions)
        insertions = {}
        insertion_key_list(inputs.ours_keys, inputs.theirs_keys,
                           inputs.base_positions).each do |key|
          insert_keyed_insertion(inputs, key, ours_anchors, theirs_anchors,
                                 ctx, conflicts, insertions)
        end
        insertions
      end

      def insertion_key_list(ours_keys, theirs_keys, base_positions)
        keys = []
        (ours_keys + theirs_keys).each do |key|
          next if base_positions.key?(key) || keys.include?(key)

          keys << key
        end
        keys.sort!
      end

      def insert_keyed_insertion(inputs, key, ours_anchors, theirs_anchors,
                                 ctx, conflicts, insertions)
        ours_node = inputs.ours_entries[key]
        theirs_node = inputs.theirs_entries[key]
        return unless ours_node || theirs_node

        ours_anchor = ours_anchors[key]
        theirs_anchor = theirs_anchors[key]
        anchor = choose_anchor(ours_node, theirs_node, ours_anchor,
                               theirs_anchor, inputs.base_positions)
        gap_index = insertion_gap_index(anchor, inputs)
        node = keyed_insertion_node(inputs, ours_node, theirs_node, gap_index,
                                    ctx, conflicts)
        (insertions[anchor] ||= []) << node
      end

      def choose_anchor(ours_node, theirs_node, ours_anchor, theirs_anchor,
                        base_positions)
        if ours_node && theirs_node
          if anchor_rank(ours_anchor, base_positions) <=
              anchor_rank(theirs_anchor, base_positions)
            ours_anchor
          else
            theirs_anchor
          end
        elsif ours_node
          ours_anchor
        else
          theirs_anchor
        end
      end

      def insertion_gap_index(anchor, inputs)
        return inputs.span_start if anchor.nil?

        index = inputs.base_positions[anchor]
        index ? inputs.span_start + index + 1 : inputs.span_start
      end

      def keyed_insertion_node(inputs, ours_node, theirs_node, gap_index, ctx,
                               conflicts)
        return ours_node if ours_node && theirs_node.nil?
        return theirs_node if ours_node.nil?
        return choose_node(ours_node, theirs_node, ctx) if
          canonical_eq?(ours_node, theirs_node)

        path = inserted_element_path(inputs.parent_path, inputs.base_siblings,
                                     gap_index, ours_node, theirs_node)
        push_conflict(path, nil, node_value(ours_node, ctx),
                      node_value(theirs_node, ctx), :add_add, conflicts)
        ours_node
      end

      # For each side result's identity-keyed insertion (a key not in
      # base), the preceding base-keyed element in that result, if any.
      def insertion_anchors(keys, base_positions)
        anchors = {}
        last_base = nil
        keys.each do |key|
          if base_positions.key?(key)
            last_base = key
          else
            anchors[key] = last_base
          end
        end
        anchors
      end

      def anchor_rank(anchor, base_positions)
        return 0 if anchor.nil?

        index = base_positions[anchor]
        index ? index + 1 : Float::INFINITY
      end

      def assemble_keyed_component(order, outputs, inputs, insertions)
        output = []
        output.concat(insertions.delete(nil) || [])
        order.each do |base_key|
          append_keyed_base(output, base_key, outputs, inputs.base_positions)
          items = insertions.delete(base_key)
          output.concat(items) if items
        end
        leftover_insertion_anchors(insertions).each do |anchor|
          output.concat(insertions[anchor])
        end
        output
      end

      def append_keyed_base(output, base_key, outputs, base_positions)
        base_index = base_positions[base_key]
        return unless base_index

        node = outputs[base_index]
        output << node if node
      end

      def leftover_insertion_anchors(insertions)
        insertions.keys.sort_by { |anchor| [anchor.nil? ? 0 : 1, anchor.to_s] }
      end

      # -- node merge --------------------------------------------------------

      def merge_node(base, ours, theirs, path, ctx, conflicts)
        return choose_node(ours, theirs, ctx) if canonical_eq?(ours, theirs)
        return theirs if canonical_eq?(ours, base)
        return ours if canonical_eq?(theirs, base)

        if same_expanded_element?(base, ours) &&
            same_expanded_element?(base, theirs)
          return merge_element(base, ours, theirs, path, ctx, conflicts)
        end

        push_conflict(path, node_value(base, ctx), node_value(ours, ctx),
                      node_value(theirs, ctx), :value, conflicts)
        ours
      end

      def merge_element(base, ours, theirs, path, ctx, conflicts)
        attrs = merge_attributes(base.attrs, ours.attrs, theirs.attrs, path,
                                 conflicts)
        children = merge_children(base.children, ours.children,
                                  theirs.children, path, ctx, conflicts)
        Node.new(:element, base.name, base.ns, base.prefix, base.declarations,
                 attrs, "", children)
      end

      # -- attributes --------------------------------------------------------

      def attr_order_key(attr)
        [attr.ns || "", attr.local]
      end

      def choose_attr(left, right)
        left_key = "#{left.qname}=#{left.value}"
        right_key = "#{right.qname}=#{right.value}"
        left_key <= right_key ? left : right
      end

      def choose_attr3(first, second, third)
        choose_attr(choose_attr(first, second), third)
      end

      def find_attr(attrs, namespace, local)
        attrs.find { |attr| attr.local == local && attr.ns == namespace }
      end

      def merge_attributes(base, ours, theirs, path, conflicts)
        merged = []
        attribute_keys(base, ours, theirs).each do |ns, local|
          base_attr = find_attr(base, ns, local)
          ours_attr = find_attr(ours, ns, local)
          theirs_attr = find_attr(theirs, ns, local)
          name = attr_step_name(base_attr, ours_attr, theirs_attr)
          result = merge_attribute(base_attr, ours_attr, theirs_attr,
                                   join_path(path, "@#{name}"), conflicts)
          merged << result if result
        end
        merged.sort_by { |attr| attr_order_key(attr) }
      end

      def attribute_keys(base, ours, theirs)
        keys = []
        [base, ours, theirs].each do |attrs|
          attrs.each do |attr|
            key = [attr.ns, attr.local]
            keys << key unless keys.include?(key)
          end
        end
        keys.sort_by { |ns, local| [ns || "", local] }
      end

      def merge_attribute(base_attr, ours_attr, theirs_attr, attr_path,
                          conflicts)
        if base_attr && ours_attr && theirs_attr
          merge_three_way_attribute(base_attr, ours_attr, theirs_attr,
                                    attr_path, conflicts)
        elsif base_attr && ours_attr
          merge_modified_deleted_attribute(base_attr, ours_attr, true,
                                           attr_path, conflicts)
        elsif base_attr && theirs_attr
          merge_modified_deleted_attribute(base_attr, theirs_attr, false,
                                           attr_path, conflicts)
        elsif base_attr
          nil
        elsif ours_attr && theirs_attr
          merge_added_attribute(ours_attr, theirs_attr, attr_path, conflicts)
        else
          ours_attr || theirs_attr
        end
      end

      def merge_three_way_attribute(base_attr, ours_attr, theirs_attr,
                                    attr_path, conflicts)
        if ours_attr.value == theirs_attr.value
          return choose_attr3(base_attr, ours_attr, theirs_attr) if
            base_attr.value == ours_attr.value

          return choose_attr(ours_attr, theirs_attr)
        end
        return theirs_attr if ours_attr.value == base_attr.value
        return ours_attr if theirs_attr.value == base_attr.value

        push_conflict(attr_path, base_attr.value, ours_attr.value,
                      theirs_attr.value, :value, conflicts)
        ours_attr
      end

      def merge_modified_deleted_attribute(base_attr, side_attr, ours_side,
                                           attr_path, conflicts)
        return nil if side_attr.value == base_attr.value

        if ours_side
          push_conflict(attr_path, base_attr.value, side_attr.value, nil,
                        :modify_delete, conflicts)
          side_attr
        else
          push_conflict(attr_path, base_attr.value, nil, side_attr.value,
                        :modify_delete, conflicts)
          nil
        end
      end

      def merge_added_attribute(ours_attr, theirs_attr, attr_path, conflicts)
        if ours_attr.value == theirs_attr.value
          return choose_attr(ours_attr, theirs_attr)
        end

        push_conflict(attr_path, nil, ours_attr.value, theirs_attr.value,
                      :add_add, conflicts)
        ours_attr
      end

      # -- serialization -----------------------------------------------------

      def serialize_node(node, ctx)
        out = +""
        case ctx.lane
        when :xml, :xhtml
          serialize_xml_node(node, [["xml", XML_NAMESPACE_URI]], out)
        else
          serialize_html_node(node, out)
        end
        out
      end

      def render_document(doc, ctx)
        out = serialize_document(doc, ctx)
        case ctx.lane
        when :xml
          Canon::Xml::C14n.canonicalize(out, with_comments: true)
        when :xhtml
          Canon.format_html(out)
        else
          Canon.format(out, ctx.format)
        end
      end

      def serialize_document(doc, ctx)
        out = +""
        if %i[xml xhtml].include?(ctx.lane)
          scope = [["xml", XML_NAMESPACE_URI]]
          doc.children.each { |child| serialize_xml_node(child, scope, out) }
        else
          doc.children.each { |child| serialize_html_node(child, out) }
        end
        out
      end

      # -- XML serializer ----------------------------------------------------

      def apply_declaration(scope, declarations, prefix, uri)
        key = prefix || ""
        entry = scope.find { |candidate, _| candidate == key }
        if entry
          entry[1] = uri
        else
          scope << [key, uri]
        end
        declared = declarations.find do |candidate, _|
          (candidate || "") == key
        end
        if declared
          declared[1] = uri
        else
          declarations << [prefix, uri]
        end
      end

      def scope_binding(scope, prefix)
        entry = scope.find { |candidate, _| candidate == prefix }
        entry ? entry[1] : nil
      end

      def fresh_prefix(scope, declarations)
        index = 0
        loop do
          candidate = "ns#{index}"
          taken = scope.any? { |prefix, _| prefix == candidate } ||
            declarations.any? { |prefix, _| prefix == candidate }
          return candidate unless taken

          index += 1
        end
      end

      def resolve_element_qname(scope, declarations, node, reserved)
        uri = node.ns
        uri = nil if uri && uri.empty?
        if uri.nil?
          return resolve_unqualified_element_qname(scope, declarations, node)
        end

        if uri == XML_NAMESPACE_URI
          reserved << ["xml", uri]
          return "xml:#{node.name}"
        end
        prefix = node.prefix
        prefix = nil if prefix && prefix.empty?
        if prefix
          return resolve_prefixed_element_qname(scope, declarations, node, uri,
                                                prefix, reserved)
        end

        if scope_binding(scope, "") != uri
          apply_declaration(scope, declarations, nil, uri)
        end
        node.name
      end

      def resolve_unqualified_element_qname(scope, declarations, node)
        binding = scope_binding(scope, "")
        if binding && !binding.empty?
          apply_declaration(scope, declarations, nil, "")
        end
        node.name
      end

      def resolve_prefixed_element_qname(scope, declarations, node, uri,
                                         prefix, reserved)
        if scope_binding(scope, prefix) != uri
          apply_declaration(scope, declarations, prefix, uri)
        end
        reserved << [prefix, uri]
        "#{prefix}:#{node.name}"
      end

      def resolve_attr_qname(scope, declarations, attr, reserved)
        uri = attr.ns
        uri = nil if uri && uri.empty?
        return attr.local unless uri
        return "xml:#{attr.local}" if uri == XML_NAMESPACE_URI

        prefix = attr.prefix
        prefix = nil if prefix && prefix.empty?
        chosen = if prefix
                   choose_attr_prefix(scope, declarations, prefix, uri,
                                      reserved)
                 else
                   declare_attr_prefix(scope, declarations, uri, reserved)
                 end
        reserved << [chosen, uri]
        "#{chosen}:#{attr.local}"
      end

      def choose_attr_prefix(scope, declarations, prefix, uri, reserved)
        bound = scope_binding(scope, prefix)
        conflicts_with_used = reserved.any? do |used_prefix, used_uri|
          used_prefix == prefix && used_uri != uri
        end
        return prefix if bound == uri

        unless conflicts_with_used
          apply_declaration(scope, declarations, prefix, uri)
          return prefix
        end

        declare_attr_prefix(scope, declarations, uri, reserved)
      end

      def declare_attr_prefix(scope, declarations, uri, reserved)
        usable = usable_in_scope(scope, reserved, uri)
        return usable if usable

        fresh = fresh_prefix(scope, declarations)
        apply_declaration(scope, declarations, fresh, uri)
        fresh
      end

      def usable_in_scope(scope, reserved, uri)
        entry = scope.find do |candidate, candidate_uri|
          !candidate.empty? && candidate != "xml" && candidate_uri == uri &&
            reserved.all? do |used_prefix, used_uri|
              used_prefix != candidate || used_uri == uri
            end
        end
        entry ? entry[0] : nil
      end

      XML_TEXT_ESCAPES = {
        "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\r" => "&#xD;"
      }.freeze
      XML_TEXT_PATTERN = /[&<>\r]/
      XML_ATTR_ESCAPES = {
        "&" => "&amp;", "<" => "&lt;", '"' => "&quot;",
        "\t" => "&#x9;", "\n" => "&#xA;", "\r" => "&#xD;"
      }.freeze
      XML_ATTR_PATTERN = /[&<"\t\n\r]/

      HTML_TEXT_ESCAPES = {
        "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\r" => "&#13;"
      }.freeze
      HTML_TEXT_PATTERN = /[&<>\r]/
      HTML_ATTR_ESCAPES = {
        "&" => "&amp;", '"' => "&quot;", "<" => "&lt;", "\r" => "&#13;"
      }.freeze
      HTML_ATTR_PATTERN = /[&"<\r]/
      HTML_RCDATA_ESCAPES = {
        "&" => "&amp;", "<" => "&lt;", "\r" => "&#13;"
      }.freeze
      HTML_RCDATA_PATTERN = /[&<\r]/

      def push_xml_text(text, out)
        out << text.gsub(XML_TEXT_PATTERN, XML_TEXT_ESCAPES)
      end

      def push_xml_attr_value(value, out)
        out << value.gsub(XML_ATTR_PATTERN, XML_ATTR_ESCAPES)
      end

      def serialize_xml_node(node, scope, out)
        case node.kind
        when :element then serialize_xml_element(node, scope, out)
        when :text then push_xml_text(node.text, out)
        when :comment then out << "<!--" << node.text << "-->"
        when :pi then serialize_xml_pi(node, out)
        when :doctype then out << "<!DOCTYPE " << node.name << ">"
        end
      end

      def serialize_xml_pi(node, out)
        out << "<?" << node.name
        out << " " << node.text unless node.text.empty?
        out << "?>"
      end

      def serialize_xml_element(node, parent_scope, out)
        scope = parent_scope.map(&:dup)
        declarations = []
        node.declarations.each do |prefix, uri|
          apply_declaration(scope, declarations, prefix, uri)
        end
        reserved = []
        qname = resolve_element_qname(scope, declarations, node, reserved)
        attributes = +""
        node.attrs.each do |attr|
          attr_qname = resolve_attr_qname(scope, declarations, attr, reserved)
          attributes << " " << attr_qname << '="'
          push_xml_attr_value(attr.value, attributes)
          attributes << '"'
        end
        out << "<" << qname
        declarations.each do |prefix, uri|
          out << (prefix ? " xmlns:" : " xmlns")
          out << prefix if prefix
          out << '="'
          push_xml_attr_value(uri, out)
          out << '"'
        end
        out << attributes << ">"
        node.children.each { |child| serialize_xml_node(child, scope, out) }
        out << "</" << qname << ">"
      end

      # -- HTML serializer ---------------------------------------------------

      def push_html_text(text, out)
        out << text.gsub(HTML_TEXT_PATTERN, HTML_TEXT_ESCAPES)
      end

      def push_html_attr_value(value, out)
        out << value.gsub(HTML_ATTR_PATTERN, HTML_ATTR_ESCAPES)
      end

      def push_html_rcdata(text, out)
        out << text.gsub(HTML_RCDATA_PATTERN, HTML_RCDATA_ESCAPES)
      end

      def serialize_html_node(node, out)
        case node.kind
        when :element then serialize_html_element(node, out)
        when :text then push_html_text(node.text, out)
        when :comment then out << "<!--" << node.text << "-->"
        when :pi then serialize_html_pi(node, out)
        when :doctype then out << "<!DOCTYPE " << node.name << ">"
        end
      end

      def serialize_html_pi(node, out)
        out << "<?" << node.name
        out << " " << node.text unless node.text.empty?
        out << ">"
      end

      def serialize_html_element(node, out)
        lower = node.name.downcase(:ascii)
        out << "<" << node.name
        node.attrs.each do |attr|
          out << " " << attr.qname << '="'
          push_html_attr_value(attr.value, out)
          out << '"'
        end
        out << ">"
        return if HTML_VOID_ELEMENTS.include?(lower)
        return serialize_html_raw_text_element(node, out) if
          HTML_RAW_TEXT_ELEMENTS.include?(lower)
        return serialize_html_rcdata_element(node, out) if
          HTML_RCDATA_ELEMENTS.include?(lower)

        node.children.each { |child| serialize_html_node(child, out) }
        out << "</" << node.name << ">"
      end

      def serialize_html_raw_text_element(node, out)
        node.children.each do |child|
          out << child.text if child.kind == :text
        end
        out << "</" << node.name << ">"
      end

      def serialize_html_rcdata_element(node, out)
        node.children.each do |child|
          if child.kind == :text
            push_html_rcdata(child.text, out)
          else
            serialize_html_node(child, out)
          end
        end
        out << "</" << node.name << ">"
      end
    end
  end
end
