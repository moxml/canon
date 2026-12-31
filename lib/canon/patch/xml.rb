# frozen_string_literal: true

module Canon
  module Patch
    # RFC 5261 XML Patch (moxml/canon#410).
    #
    # `generate` emits an XML diff document: a <diff> element whose
    # children are <add>, <replace> and <remove> operations. The `sel`
    # attribute of each operation is an XPath selector rooted at the
    # document root, built from child steps with positional predicates
    # (name[2]), attribute steps (@name), and the text(), comment() and
    # processing-instruction() node tests. Namespaced names in selectors
    # use prefixes declared on the <diff> element.
    #
    # `apply` parses a private copy of the target document and applies
    # the operations in document order on the mutable engine DOM (moxml
    # over leptris), returning the patched document in canon's canonical
    # XML form. The input string is never mutated.
    #
    # The round-trip guarantee: `apply(a, generate(a, b))` is canon-
    # equivalent to `b` for every well-formed pair, and
    # `generate(a, a)` is an empty <diff/>.
    #
    # Example:
    #   diff = Canon::Patch.generate('<doc><a>1</a></doc>', '<doc><a>2</a></doc>', format: :xml)
    #   # => "<diff>\n  <replace sel=\"doc/a/text()[1]\">2</replace>\n</diff>"
    #   Canon::Patch.apply('<doc><a>1</a></doc>', diff, format: :xml)
    #   # => "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<doc>\n  <a>2</a>\n</doc>"
    module Xml
      DIFF_NAME = "diff"
      OPERATIONS = %w[add replace remove].freeze
      XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"
      CHILD_KINDS = %i[element text cdata comment processing_instruction].freeze
      FRAGMENT_WRAPPER = "__canon_patch_fragment__"

      # The located target of a selector: the node plus its axis.
      Target = Struct.new(:kind, :node, :owner)

      # One parsed step of a selector.
      Step = Struct.new(:kind, :name, :position)

      # Generation state: the emitted operations in application order and
      # the namespace prefix bindings the selectors use (declared on the
      # <diff> element).
      class State
        attr_reader :doc, :ops, :prefixes

        def initialize(doc)
          @doc = doc
          @ops = []
          @prefixes = {}
          # Wrapper documents parsed for operation content stay reachable
          # while the nodes taken from them live in the working document
          # (moxml #355: absorbed pools are owned by the source).
          @retained = []
        end

        # The prefix bound to a namespace URI, declared on <diff>. An
        # existing document prefix is preferred; a fresh `nsN` prefix is
        # allocated when the preferred spelling is unusable or taken.
        def prefix_for(uri, preferred = nil)
          return @prefixes[uri] if @prefixes.key?(uri)
          return "xml" if uri == XML_NAMESPACE

          prefix = usable_prefix(preferred) || fresh_prefix
          @prefixes[uri] = prefix
        end

        # prefix => uri, the map the selector engine resolves prefixes by.
        def namespace_map
          @prefixes.each_with_object({}) { |(uri, prefix), map| map[prefix] = uri }
        end

        # Record an operation and apply it to the working document, so the
        # next operation's selector is computed against the state RFC 5261's
        # sequential application will see.
        def emit(spec)
          Canon::Patch::Xml.apply_spec(@doc, spec, namespace_map, @retained)
          @ops << spec
        end

        # Only the prefixes an operation's selector or type attribute
        # actually spells are declared; added content carries its own.
        def render
          selectors = @ops.map { |spec| "#{spec[:sel]} #{spec[:type]}" }.join(" ")
          declarations = @prefixes.select do |_uri, prefix|
            selectors.include?("#{prefix}:")
          end.map do |uri, prefix|
            %( xmlns:#{prefix}="#{Canon::Patch::Xml.escape_attribute(uri)}")
          end.join
          return "<#{DIFF_NAME}#{declarations}/>" if @ops.empty?

          body = @ops.map do |spec|
            "  #{Canon::Patch::Xml.render_op(spec)}"
          end.join("\n")
          "<#{DIFF_NAME}#{declarations}>\n#{body}\n</#{DIFF_NAME}>"
        end

        private

        def usable_prefix(preferred)
          return nil if preferred.nil? || preferred.empty?
          return nil if preferred == "xmlns"
          return nil if @prefixes.value?(preferred)

          preferred
        end

        def fresh_prefix
          index = @prefixes.length + 1
          loop do
            candidate = "ns#{index}"
            return candidate unless @prefixes.value?(candidate)

            index += 1
          end
        end
      end

      module_function

      # --- public API --------------------------------------------------------

      # Emit the RFC 5261 XML diff document taking `from` to `to`.
      #
      # @param from [String] the source XML document
      # @param to [String] the target XML document
      # @return [String] the <diff> document
      def generate(from, to)
        Canon::Limits.check_xml_input!(from, format: :xml)
        Canon::Limits.check_xml_input!(to, format: :xml)
        context = Canon::XmlParsing.moxml_context
        work = context.parse(from, noblanks: true)
        target = context.parse(to, noblanks: true)
        state = State.new(work)
        if same_name?(work.root, target.root)
          diff_element(work.root, target.root, state)
        else
          state.emit(op_spec("replace", element_selector(work.root, state),
                             content: serialize_node(target.root), raw: true))
        end
        state.render
      end

      # Apply an RFC 5261 XML diff document and return the canonical form
      # of the patched document.
      #
      # @param document [String] the document to patch
      # @param patch [String] the <diff> document
      # @return [String] the patched document in canon's canonical XML form
      def apply(document, patch)
        Canon::Limits.check_xml_input!(document, format: :xml)
        Canon::Limits.check_xml_input!(patch, format: :xml)
        context = Canon::XmlParsing.moxml_context
        doc = context.parse(document, noblanks: true)
        namespaces, specs = parse_patch(patch)
        retained = []
        specs.each { |spec| apply_spec(doc, spec, namespaces, retained) }
        Canon.format_xml(doc.to_xml)
      end

      # --- generation --------------------------------------------------------

      def diff_element(work, target, state)
        diff_attributes(work, target, state)
        diff_children(work, target, state)
      end

      def diff_attributes(work, target, state)
        work_entries = attribute_entries(work)
        target_entries = attribute_entries(target)
        work_by_key = work_entries.to_h { |entry| [entry[:key], entry] }
        target_by_key = target_entries.to_h { |entry| [entry[:key], entry] }
        selector = element_selector(work, state)

        work_entries.each do |entry|
          next if target_by_key.key?(entry[:key])

          name = attribute_selector_name(entry[:attr], state)
          state.emit(op_spec("remove", "#{selector}/@#{name}"))
        end

        target_entries.each do |entry|
          current = work_by_key[entry[:key]]
          name = attribute_selector_name(entry[:attr], state)
          if current.nil?
            state.emit(op_spec("add", selector, type: "@#{name}",
                                                content: entry[:value],
                                                text: entry[:value]))
          elsif current[:value] != entry[:value]
            state.emit(op_spec("replace", "#{selector}/@#{name}",
                               content: entry[:value], text: entry[:value]))
          end
        end
      end

      def attribute_entries(element)
        Canon::XmlParsing.attributes(element).map do |attr|
          { key: [attribute_namespace(attr), attr.name.to_s],
            attr: attr, value: attr.value.to_s }
        end
      end

      def content_children(element)
        Canon::XmlParsing.children(element).select do |child|
          CHILD_KINDS.include?(node_kind(child))
        end
      end

      # Walk the target children against the live work children. A
      # matching node advances; a work child whose exact form recurs
      # later in the target is surplus (removed); a target child whose
      # exact form recurs later in the work is new (inserted before the
      # current work child); otherwise the pair is recursed into
      # (same-name elements), replaced, or removed to make way.
      # The work child list is re-read every step: RFC 5261's text-node
      # merging may have detached a neighbour the loop still remembers.
      def diff_children(work, target, state)
        target_children = content_children(target)
        index = 0
        while index < target_children.length
          work_children = content_children(work)
          target_node = target_children[index]
          if index >= work_children.length
            add_node(state, work, target_node, nil)
            index += 1
            next
          end
          work_node = work_children[index]
          index = diff_child_step(work, work_children, target_children,
                                  index, work_node, target_node, state)
        end
        remove_surplus_children(work, target_children.length, state)
      end

      def diff_child_step(work, work_children, target_children, index,
                          work_node, target_node, state)
        if nodes_equal?(work_node, target_node)
          return index + 1
        end

        if signature_later?(work_children, index, target_node)
          state.emit(op_spec("remove", node_selector(work_node, state)))
          return index
        end

        if signature_later?(target_children, index, work_node)
          add_node(state, work, target_node, work_node)
          return index + 1
        end

        if node_kind(work_node) == :element &&
            node_kind(target_node) == :element &&
            same_name?(work_node, target_node)
          diff_element(work_node, target_node, state)
          return index + 1
        end

        if replaceable?(work_node, target_node)
          replace_node(state, work_node, target_node)
          return index + 1
        end

        state.emit(op_spec("remove", node_selector(work_node, state)))
        index
      end

      def signature_later?(nodes, index, probe)
        signature = probe.to_xml
        ((index + 1)...nodes.length).any? do |position|
          nodes[position].to_xml == signature
        end
      end

      def remove_surplus_children(work, keep_length, state)
        loop do
          children = content_children(work)
          break if children.length <= keep_length

          state.emit(op_spec("remove", node_selector(children.last, state)))
        end
      end

      def replaceable?(work_node, target_node)
        return true if node_kind(work_node) == :element &&
          node_kind(target_node) == :element
        return true if textish?(work_node) && textish?(target_node)
        return true if node_kind(target_node) == :comment &&
          node_kind(work_node) == :comment

        node_kind(work_node) == :processing_instruction &&
          node_kind(target_node) == :processing_instruction &&
          pi_target(work_node) == pi_target(target_node)
      end

      def replace_node(state, work_node, target_node)
        state.emit(op_spec("replace", node_selector(work_node, state),
                           content: serialize_node(target_node), raw: true))
      end

      def add_node(state, work_parent, target_node, anchor)
        content = serialize_node(target_node)
        if anchor
          state.emit(op_spec("add", node_selector(anchor, state),
                             pos: "before", content: content, raw: true))
        else
          state.emit(op_spec("add", element_selector(work_parent, state),
                             content: content, raw: true))
        end
      end

      def op_spec(name, sel, content: nil, text: nil, pos: nil, type: nil,
                  raw: false)
        { name: name, sel: sel, pos: pos, type: type,
          content: content.to_s, text: text, raw: raw }
      end

      # --- node equality -----------------------------------------------------

      def nodes_equal?(left, right)
        return true if left.equal?(right)
        return true if left.to_xml == right.to_xml
        return false unless node_kind(left) == node_kind(right)

        case node_kind(left)
        when :element then elements_equal?(left, right)
        when :text, :cdata, :comment
          Canon::XmlParsing.text_content(left) ==
            Canon::XmlParsing.text_content(right)
        when :processing_instruction
          pi_target(left) == pi_target(right) && pi_data(left) == pi_data(right)
        else false
        end
      end

      def elements_equal?(left, right)
        return false unless same_name?(left, right)
        return false unless attribute_maps(left) == attribute_maps(right)

        left_children = content_children(left)
        right_children = content_children(right)
        return false unless left_children.length == right_children.length

        left_children.zip(right_children).all? do |left_child, right_child|
          nodes_equal?(left_child, right_child)
        end
      end

      def attribute_maps(element)
        Canon::XmlParsing.attributes(element).to_h do |attr|
          [[attribute_namespace(attr), attr.name.to_s], attr.value.to_s]
        end
      end

      def same_name?(left, right)
        Canon::XmlParsing.name(left) == Canon::XmlParsing.name(right) &&
          namespace_of(left) == namespace_of(right)
      end

      def namespace_of(node)
        uri = Canon::XmlParsing.namespace_uri(node)
        uri.nil? || uri.empty? ? nil : uri
      end

      def node_kind(node)
        Canon::XmlParsing.node_type(node)
      end

      def textish?(node)
        kind = node_kind(node)
        %i[text cdata].include?(kind)
      end

      def pi_target(node)
        Canon::XmlParsing.processing_instruction_target(node)
      end

      def pi_data(node)
        Canon::XmlParsing.processing_instruction_data(node)
      end

      # --- selectors ---------------------------------------------------------

      def element_selector(node, state)
        steps = []
        current = node
        while current && node_kind(current) == :element
          steps.unshift(element_step(current, state))
          current = Canon::XmlParsing.parent(current)
        end
        steps.join("/")
      end

      def element_step(element, state)
        name = qualified_name(element, state)
        siblings = same_name_siblings(element)
        return name if siblings.length == 1

        position = siblings.index { |sibling| sibling.equal?(element) } + 1
        "#{name}[#{position}]"
      end

      def same_name_siblings(element)
        parent = Canon::XmlParsing.parent(element)
        return [element] unless parent && node_kind(parent) == :element

        Canon::XmlParsing.children(parent).select do |child|
          node_kind(child) == :element && same_name?(child, element)
        end
      end

      def qualified_name(element, state)
        uri = namespace_of(element)
        return Canon::XmlParsing.name(element) if uri.nil?

        prefix = state.prefix_for(uri, preferred_prefix(element))
        "#{prefix}:#{Canon::XmlParsing.name(element)}"
      end

      def preferred_prefix(element)
        element.namespace_prefix&.to_s
      end

      def attribute_selector_name(attr, state)
        uri = attribute_namespace(attr)
        return attr.name.to_s if uri.nil?

        namespace = attr.namespace
        preferred = namespace&.prefix&.to_s
        "#{state.prefix_for(uri, preferred)}:#{attr.name}"
      end

      def attribute_namespace(attr)
        namespace = attr.namespace
        return nil if namespace.nil?

        uri = namespace.href
        uri.nil? || uri.empty? ? nil : uri
      end

      def node_selector(node, state)
        case node_kind(node)
        when :element then element_selector(node, state)
        when :text, :cdata then text_selector(node, state)
        when :comment then comment_selector(node, state)
        when :processing_instruction then pi_selector(node, state)
        else
          raise PatchError.new("cannot build a selector for a " \
                               "#{node_kind(node)} node")
        end
      end

      def text_selector(node, state)
        parent = Canon::XmlParsing.parent(node)
        siblings = Canon::XmlParsing.children(parent).select do |child|
          textish?(child)
        end
        position = siblings.index { |sibling| sibling.equal?(node) } + 1
        "#{element_selector(parent, state)}/text()[#{position}]"
      end

      def comment_selector(node, state)
        parent = Canon::XmlParsing.parent(node)
        siblings = Canon::XmlParsing.children(parent).select do |child|
          node_kind(child) == :comment
        end
        position = siblings.index { |sibling| sibling.equal?(node) } + 1
        "#{element_selector(parent, state)}/comment()[#{position}]"
      end

      def pi_selector(node, state)
        parent = Canon::XmlParsing.parent(node)
        target = pi_target(node)
        siblings = Canon::XmlParsing.children(parent).select do |child|
          node_kind(child) == :processing_instruction && pi_target(child) == target
        end
        position = siblings.index { |sibling| sibling.equal?(node) } + 1
        predicate = siblings.length > 1 ? "[#{position}]" : ""
        "#{element_selector(parent, state)}/" \
          "processing-instruction('#{target}')#{predicate}"
      end

      # --- rendering ---------------------------------------------------------

      def render_op(spec)
        attributes = %(sel="#{escape_attribute(spec[:sel])}")
        attributes += %( pos="#{spec[:pos]}") if spec[:pos]
        attributes += %( type="#{escape_attribute(spec[:type])}") if spec[:type]
        content = render_content(spec)
        if content.empty?
          "<#{spec[:name]} #{attributes}/>"
        else
          "<#{spec[:name]} #{attributes}>#{content}</#{spec[:name]}>"
        end
      end

      def render_content(spec)
        return spec[:content] if spec[:raw]

        escape_text(spec[:content])
      end

      def escape_attribute(text)
        escape_text(text).gsub('"', "&quot;")
      end

      def escape_text(text)
        text.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
      end

      # --- node serialization ------------------------------------------------

      def serialize_node(node)
        xml = node.to_xml
        return xml unless node_kind(node) == :element

        inject_namespaces(node, xml)
      end

      # A target subtree is emitted as the patch content: any namespace
      # declaration it inherits from its ancestors in the target document
      # is declared on the fragment root so the content is self-contained.
      def inject_namespaces(element, xml)
        own = declared_namespaces(element)
        needed = in_scope_namespaces(element).reject do |prefix, _uri|
          own.key?(prefix)
        end
        return xml if needed.empty?

        declarations = needed.map do |prefix, uri|
          if prefix.nil?
            %( xmlns="#{escape_attribute(uri)}")
          else
            %( xmlns:#{prefix}="#{escape_attribute(uri)}")
          end
        end.join
        xml.sub(/\A<[^\s>\/]+/) { |tag| "#{tag}#{declarations}" }
      end

      def declared_namespaces(element)
        Canon::XmlParsing.namespace_definitions(element).to_h do |definition|
          [normalize_prefix(definition.prefix), definition.href]
        end
      end

      def in_scope_namespaces(element)
        namespaces = {}
        current = element
        while current && node_kind(current) == :element
          declared_namespaces(current).each do |prefix, uri|
            namespaces[prefix] ||= uri unless prefix == "xml"
          end
          current = Canon::XmlParsing.parent(current)
        end
        namespaces
      end

      def normalize_prefix(prefix)
        prefix.nil? || prefix.empty? ? nil : prefix.to_s
      end

      # --- patch parsing -----------------------------------------------------

      def parse_patch(patch)
        context = Canon::XmlParsing.moxml_context
        pdoc = context.parse(patch, noblanks: true)
        root = pdoc.root
        unless root && Canon::XmlParsing.name(root) == DIFF_NAME
          raise PatchError.new("the XML patch document must have a " \
                               "<#{DIFF_NAME}> root element")
        end
        namespaces = named_namespaces(root)
        specs = Canon::XmlParsing.children(root).select do |child|
          node_kind(child) == :element
        end.map { |operation| parse_operation(operation) }
        [namespaces, specs]
      end

      def named_namespaces(element)
        namespaces = Canon::XmlParsing.namespace_definitions(element)
          .each_with_object({}) do |definition, map|
            prefix = normalize_prefix(definition.prefix)
            next if prefix.nil?

            map[prefix] = definition.href
          end
        namespaces["xml"] = XML_NAMESPACE
        namespaces
      end

      def parse_operation(operation)
        name = Canon::XmlParsing.name(operation)
        unless OPERATIONS.include?(name)
          raise PatchError.new("unknown XML patch operation <#{name}>")
        end

        sel = Canon::XmlParsing.attribute_value(operation, "sel")
        if sel.nil?
          raise PatchError.new("the <#{name}> operation needs a sel attribute")
        end

        op_spec(name, sel,
                content: Canon::XmlParsing.children(operation).map(&:to_xml).join,
                text: Canon::XmlParsing.text_content(operation),
                pos: Canon::XmlParsing.attribute_value(operation, "pos"),
                type: Canon::XmlParsing.attribute_value(operation, "type"),
                raw: true)
      end

      # --- selector evaluation -----------------------------------------------

      def select_node(doc, sel, namespaces)
        tokens = sel.to_s.split("/")
        if tokens.empty? || tokens.any?(&:empty?)
          raise PatchError.new("invalid selector #{sel.inspect}")
        end

        current = nil
        tokens.each_with_index do |token, index|
          step = parse_step(token, sel)
          current = if index.zero?
                      select_root(doc, step, sel, namespaces)
                    else
                      walk_step(current, step, sel, namespaces)
                    end
        end
        current
      end

      def select_root(doc, step, sel, namespaces)
        unless step.kind == :element
          raise PatchError.new("selector #{sel.inspect} must start with an " \
                               "element step")
        end
        root = doc.root
        unless root && element_name_matches?(root, step.name, namespaces)
          raise PatchError.new("selector #{sel.inspect} does not match the " \
                               "document root")
        end
        Target.new(:element, root, nil)
      end

      def walk_step(current, step, sel, namespaces)
        case step.kind
        when :element
          element = current_element(current, sel)
          matches = Canon::XmlParsing.children(element).select do |child|
            node_kind(child) == :element &&
              element_name_matches?(child, step.name, namespaces)
          end
          Target.new(:element, pick(matches, step.position, sel), nil)
        when :text
          element = current_element(current, sel)
          matches = Canon::XmlParsing.children(element).select do |child|
            textish?(child)
          end
          Target.new(:text, pick(matches, step.position, sel), nil)
        when :comment
          element = current_element(current, sel)
          matches = Canon::XmlParsing.children(element).select do |child|
            node_kind(child) == :comment
          end
          Target.new(:comment, pick(matches, step.position, sel), nil)
        when :processing_instruction
          element = current_element(current, sel)
          matches = Canon::XmlParsing.children(element).select do |child|
            node_kind(child) == :processing_instruction &&
              pi_target(child) == step.name
          end
          Target.new(:processing_instruction,
                     pick(matches, step.position, sel), nil)
        when :attribute
          select_attribute(current, step, sel, namespaces)
        end
      end

      def select_attribute(current, step, sel, namespaces)
        element = current_element(current, sel)
        attr = Canon::XmlParsing.attributes(element).find do |candidate|
          attribute_name_matches?(candidate, step.name, namespaces)
        end
        if attr.nil?
          raise PatchError.new("selector #{sel.inspect} matched no attribute")
        end

        Target.new(:attribute, attr, element)
      end

      def current_element(current, sel)
        unless current && current.kind == :element
          raise PatchError.new("selector #{sel.inspect} cannot descend from a " \
                               "#{current&.kind} node")
        end

        current.node
      end

      def pick(matches, position, sel)
        if position
          chosen = matches[position - 1]
          if chosen.nil?
            raise PatchError.new("selector #{sel.inspect} found " \
                                 "#{matches.length} match(es), wanted " \
                                 "##{position}")
          end

          chosen
        elsif matches.length == 1
          matches.first
        elsif matches.empty?
          raise PatchError.new("selector #{sel.inspect} matched nothing")
        else
          raise PatchError.new("selector #{sel.inspect} is ambiguous " \
                               "(#{matches.length} matches)")
        end
      end

      def parse_step(token, sel)
        case token
        when /\Atext\(\)(?:\[(\d+)\])?\z/
          Step.new(:text, nil, $1&.to_i)
        when /\Acomment\(\)(?:\[(\d+)\])?\z/
          Step.new(:comment, nil, $1&.to_i)
        when /\Aprocessing-instruction\(\s*(?:'([^']*)'|"([^"]*)")\s*\)(?:\[(\d+)\])?\z/
          Step.new(:processing_instruction, $1 || $2, $3&.to_i)
        when /\A@(.+)\z/
          Step.new(:attribute, $1, nil)
        when /\A([^\[\]@()]+?)(?:\[(\d+)\])?\z/
          Step.new(:element, $1, $2&.to_i)
        else
          raise PatchError.new("invalid selector step #{token.inspect} in " \
                               "#{sel.inspect}")
        end
      end

      def element_name_matches?(node, name, namespaces)
        prefix, local = split_qname(name)
        Canon::XmlParsing.name(node) == local &&
          namespace_of(node) == expected_namespace(prefix, namespaces)
      end

      def attribute_name_matches?(attr, name, namespaces)
        prefix, local = split_qname(name)
        attr.name.to_s == local &&
          attribute_namespace(attr) == expected_namespace(prefix, namespaces)
      end

      def expected_namespace(prefix, namespaces)
        return nil if prefix.nil?

        resolve_prefix(prefix, namespaces)
      end

      def resolve_prefix(prefix, namespaces)
        return XML_NAMESPACE if prefix == "xml"

        uri = namespaces[prefix]
        if uri.nil?
          raise PatchError.new("undefined namespace prefix #{prefix.inspect}")
        end

        uri
      end

      def split_qname(name)
        prefix, separator, local = name.to_s.partition(":")
        separator.empty? ? [nil, prefix] : [prefix, local]
      end

      # --- application -------------------------------------------------------

      def apply_spec(doc, spec, namespaces, retained = [])
        case spec[:name]
        when "remove"
          remove_target(doc, spec[:sel], namespaces)
        when "add"
          if spec[:type]
            add_attribute(doc, spec, namespaces)
          else
            add_nodes(doc, spec, namespaces, retained)
          end
        when "replace"
          replace_target(doc, spec, namespaces, retained)
        else
          raise PatchError.new("unknown XML patch operation #{spec[:name].inspect}")
        end
      end

      def remove_target(doc, sel, namespaces)
        target = select_node(doc, sel, namespaces)
        if target.kind == :attribute
          return target.owner.remove_attribute(target.node.qualified_name)
        end

        reject_root!(target, sel)
        remove_node_with_text_merge(target.node)
      end

      # RFC 5261 section 4.5.6: removing a node whose immediate siblings
      # are text nodes combines their content.
      def remove_node_with_text_merge(node)
        previous = node.previous_sibling
        following = node.next_sibling
        node.remove
        return unless previous && following
        return unless textish?(previous) && textish?(following)

        previous.content = Canon::XmlParsing.text_content(previous) +
          Canon::XmlParsing.text_content(following)
        following.remove
      end

      def reject_root!(target, sel)
        return unless target.kind == :element

        parent = Canon::XmlParsing.parent(target.node)
        return unless node_kind(parent) == :document

        raise PatchError.new("cannot remove the document root at #{sel.inspect}")
      end

      def add_attribute(doc, spec, namespaces)
        target = select_node(doc, spec[:sel], namespaces)
        unless target.kind == :element
          raise PatchError.new("add with type must locate an element at " \
                               "#{spec[:sel].inspect}")
        end

        name = spec[:type].sub(/\A@/, "")
        set_attribute(target.node, name, spec[:text].to_s, namespaces)
      end

      def set_attribute(element, name, value, namespaces)
        prefix, local = split_qname(name)
        if prefix.nil?
          element[local] = value
          return
        end

        uri = resolve_prefix(prefix, namespaces)
        if uri == XML_NAMESPACE
          element["xml:#{local}"] = value
          return
        end

        scope_prefix = in_scope_prefix(element, uri)
        if scope_prefix
          element["#{scope_prefix}:#{local}"] = value
        else
          element.add_namespace_definition(prefix, uri)
          element["#{prefix}:#{local}"] = value
        end
      end

      def in_scope_prefix(element, uri)
        current = element
        while current && node_kind(current) == :element
          declared_namespaces(current).each do |prefix, declared_uri|
            next if prefix.nil?
            next unless declared_uri == uri

            return prefix
          end
          current = Canon::XmlParsing.parent(current)
        end
        nil
      end

      def add_nodes(doc, spec, namespaces, retained)
        target = select_node(doc, spec[:sel], namespaces)
        nodes = fragment_nodes(doc, spec[:content], retained)
        case spec[:pos]
        when "before", "after"
          reference = position_reference(target, spec[:sel])
          parent = Canon::XmlParsing.parent(reference)
          children = Canon::XmlParsing.children(parent).to_a
          index = children.index { |child| child.equal?(reference) }
          index += 1 if spec[:pos] == "after"
          insert_nodes(doc, parent, children, index, nodes)
        when "prepend"
          append_target_element!(target, spec[:sel])
          parent = target.node
          insert_nodes(doc, parent, Canon::XmlParsing.children(parent).to_a,
                       0, nodes)
        when nil
          append_target_element!(target, spec[:sel])
          parent = target.node
          children = Canon::XmlParsing.children(parent).to_a
          insert_nodes(doc, parent, children, children.length, nodes)
        else
          raise PatchError.new("unknown add position #{spec[:pos].inspect}")
        end
      end

      def position_reference(target, sel)
        if target.kind == :attribute
          raise PatchError.new("cannot position relative to an attribute at " \
                               "#{sel.inspect}")
        end

        target.node
      end

      def append_target_element!(target, sel)
        return if target.kind == :element

        raise PatchError.new("add must locate an element at #{sel.inspect}")
      end

      # Insert nodes before children[index] (or append when index is the
      # length). Node-level sibling insertion keeps the wrapper identity
      # of the untouched siblings — the selectors are computed from them.
      def insert_nodes(doc, parent, children, index, nodes)
        collapsed = coalesce_text_nodes(doc, nodes)
        merge_seam_text(collapsed, children[index - 1], :prepend) if index.positive?
        merge_seam_text(collapsed, children[index], :append) if index < children.length
        return if collapsed.empty?

        anchor = children[index]
        if anchor
          collapsed.each { |node| anchor.add_previous_sibling(node) }
        else
          collapsed.each { |node| parent.add_child(node) }
        end
      end

      # XPath text nodes cannot be adjacent: neighbouring text content is
      # combined, as RFC 5261 section 4.3.5 requires.
      def coalesce_text_nodes(doc, nodes)
        merged = []
        nodes.each do |node|
          if textish?(node) && merged.last && textish?(merged.last)
            merged[-1] = combined_text_node(doc, merged.last, node)
          else
            merged << node
          end
        end
        merged
      end

      def merge_seam_text(collapsed, neighbor, side)
        return unless neighbor && textish?(neighbor)

        if side == :append
          node = collapsed.last
          return unless node && textish?(node)

          neighbor.content = Canon::XmlParsing.text_content(node) +
            Canon::XmlParsing.text_content(neighbor)
          collapsed.pop
        else
          node = collapsed.first
          return unless node && textish?(node)

          neighbor.content = Canon::XmlParsing.text_content(neighbor) +
            Canon::XmlParsing.text_content(node)
          collapsed.shift
        end
      end

      def combined_text_node(doc, first, second)
        text = Canon::XmlParsing.text_content(first) +
          Canon::XmlParsing.text_content(second)
        if node_kind(first) == :cdata || node_kind(second) == :cdata
          doc.create_cdata(text)
        else
          doc.create_text(text)
        end
      end

      def replace_target(doc, spec, namespaces, retained)
        target = select_node(doc, spec[:sel], namespaces)
        if target.kind == :attribute
          target.node.value = spec[:text].to_s
          return
        end

        nodes = fragment_nodes(doc, spec[:content], retained)
        if %i[text cdata].include?(target.kind)
          replace_text_node(doc, target, nodes, spec[:sel])
        else
          replace_node_with(doc, target, nodes, spec[:sel])
        end
      end

      def replace_text_node(doc, target, nodes, sel)
        unless nodes.empty? || (nodes.length == 1 && textish?(nodes.first))
          raise PatchError.new("replace of a text node must carry text at " \
                               "#{sel.inspect}")
        end

        replace_node_with(doc, target, nodes, sel)
      end

      def replace_node_with(doc, target, nodes, sel)
        if nodes.length > 1
          raise PatchError.new("replace must carry a single node at " \
                               "#{sel.inspect}")
        end
        if nodes.length == 1 && !replacement_kind?(target, nodes.first)
          raise PatchError.new("replace node type mismatch at #{sel.inspect}")
        end

        old = target.node
        parent = Canon::XmlParsing.parent(old)
        if node_kind(parent) == :document
          nodes.first.remove if nodes.first.parent
          doc.root = nodes.first
        elsif nodes.empty?
          remove_node_with_text_merge(old)
        else
          old.add_next_sibling(nodes.first)
          old.remove
        end
      end

      def replacement_kind?(target, node)
        case target.kind
        when :text, :cdata then textish?(node)
        else node_kind(node) == target.kind
        end
      end

      # Operation content is parsed as the children of a wrapper element
      # in a document of the same context — the pattern moxml's own
      # children= and append_xml use: a fragment parse leaves comment,
      # processing-instruction and CDATA nodes bound to a synthetic
      # parent, where a sibling insertion is a silent no-op. The wrapper
      # document is retained for as long as its nodes live in the target
      # (moxml #355).
      def fragment_nodes(doc, content, retained)
        return [] if content.nil? || content.empty?

        wrapper = Canon::XmlParsing.moxml_context.parse(
          "<#{FRAGMENT_WRAPPER}>#{content}</#{FRAGMENT_WRAPPER}>",
        )
        retained << wrapper
        # Comment, processing-instruction and CDATA nodes from another
        # document cannot be inserted (the sibling insert is a silent
        # no-op): they are rebuilt as document-owned nodes.
        wrapper.root.children.map do |node|
          case node_kind(node)
          when :comment
            doc.create_comment(Canon::XmlParsing.text_content(node))
          when :processing_instruction
            doc.create_processing_instruction(pi_target(node), pi_data(node))
          when :cdata
            doc.create_cdata(Canon::XmlParsing.text_content(node))
          else
            node
          end
        end
      end
    end
  end
end
