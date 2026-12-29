# frozen_string_literal: true

require "canon"

module CanonFuzz
  # Seeded, structure-aware corpus generator for the canon-level
  # differential fuzz harness (moxml/canon#435).
  #
  # Each case is a pure function of (seed, index): the edge-shape family
  # is chosen by index modulo the family list (so a bounded run still
  # covers every family), and every value and equivalent-by-construction
  # variant comes from a seeded RNG. A failure's seed + index therefore
  # reproduces the exact input offline.
  module Generator
    XML_FAMILIES = %i[
      plain cdata cdata_whitespace_only pi comment namespace ns_undeclare
      dtd_entity empty_elements attr_whitespace_charrefs crlf non_ascii
      mixed_content whitespace_only_text
    ].freeze

    JSON_FAMILIES = %i[
      plain duplicate_keys number_extremes number_overflow unicode escapes
      empty_containers nested_containers deep_nesting
    ].freeze

    YAML_FAMILIES = %i[
      plain anchor merge_key merge_list comment flow crlf unicode bool_like
      empty_containers multiline_strings
    ].freeze

    HTML_FAMILIES = %i[
      plain doctype void_elements comment entities unicode attributes whitespace
    ].freeze

    UNICODE_VALUES = [
      "héllo 日本語 ✓", "текст", "emoji 🎉", "عربي", "naïve café"
    ].freeze
    ANCHOR_FEATURES = %i[anchor merge_key merge_list].freeze

    XML_WORDS = %w[text hello world alpha beta value item node entry].freeze
    XML_NAMES = %w[a b c d item node entry sec p data].freeze
    XML_ATTR_NAMES = %w[a b c d id class data-x data-y kind sort].freeze
    XML_TEXT_SPECIALS = [
      "a &amp; b", "&lt;tag&gt;", "quote &quot;x&quot;", "&#65;&#x42;"
    ].freeze
    XML_ATTR_SPECIALS = [
      "&lt;&amp;&gt;&quot;&apos;", "&#65;&#x42;", "&#x1F600;"
    ].freeze
    XML_ATTR_CHARREF_WHITESPACE = [
      "x&#10;y", "x&#9;y", "x&#13;y", "&#32;x&#32;"
    ].freeze
    XML_ATTR_LITERAL_WHITESPACE = [
      "  spaced  ", "  lead and trail  ", "a\tb", "line1\nline2"
    ].freeze
    XML_WHITESPACE_ONLY = ["   ", "\n  ", "\t ", "  \n"].freeze
    XML_CDATA_CONTENT = [
      "<x> & \"q\" ", "raw <tag> &amp; literal", "a < b && c > d"
    ].freeze
    XML_PI_TARGETS = %w[pi target stylesheet].freeze
    XML_PI_DATA = %w[data a\ b target-instruction].freeze
    XML_PI_DATA_IRREGULAR = [
      "  spaced   data  ", " leading", "trailing ", "a  b"
    ].freeze
    XML_COMMENTS = ["note", "fuzz comment", "a comment", "x"].freeze

    JSON_EXTREME_LITERALS = [
      "123456789012345678901234567890",
      "-0.0",
      "1e308",
      "1e300",
      "9007199254740993",
      "1.7976931348623157e308",
      "5e-324",
      "0.1",
      "-123456789012345678901234567890",
    ].freeze
    # The ledgered tiny-fraction family (digest_stream_parity_spec.rb,
    # y_number_double_close_to_zero.json — leptris/yeptris#1962).
    JSON_TINY_FRACTION =
      "-0.0000000000000000000000000000000000000000000000000000000000000" \
      "00000000000000000000001"
    JSON_STRINGS = [
      "alpha", "hello world", "with \"quote\" and \\ backslash",
      "line\nbreak\ttab", "control \x01\x1F del\x7F", "", "a/b"
    ].freeze
    JSON_UNICODE = [
      "héllo 日本語 ✓", "текст", "emoji 🎉", "عربي"
    ].freeze
    JSON_KEYS = %w[key alpha beta gamma item value name].freeze

    YAML_KEYS = %w[key alpha beta gamma item value node].freeze
    YAML_STRINGS = [
      "alpha", "hello world", "has \"quote\" and \\ backslash",
      "  spaced  ", "", "a: b", "true", "123"
    ].freeze
    YAML_UNICODE = [
      "héllo 日本語 ✓", "текст", "emoji 🎉", "عربي"
    ].freeze
    YAML_MULTILINE = [
      "line one\nline two", "folded\n text\n", "a\nb\nc\n"
    ].freeze
    YAML_BOOL_LIKE = %w[yes no on off true false null ~].freeze
    YAML_SCALARS = [1, -7, 42, 3.5, -0.25, true, false, nil].freeze

    HTML_WORDS = %w[hello world alpha beta paragraph item text].freeze
    HTML_TAGS = %w[p div span b em].freeze
    HTML_VOID_TAGS = %w[br img hr].freeze
    HTML_COMMENTS = ["comment", "fuzz note", "x"].freeze
    HTML_ENTITIES = [
      "Hello &amp; world", "a &lt; b &gt; c", "&quot;quoted&quot;",
      "&nbsp;spaced&nbsp;", "&#xA9; 2026"
    ].freeze

    XmlElement = Struct.new(:name, :attrs, :children, :self_closing,
                            keyword_init: true)
    XmlText = Struct.new(:raw, keyword_init: true)
    XmlCdata = Struct.new(:content, keyword_init: true)
    XmlComment = Struct.new(:content, keyword_init: true)
    XmlPi = Struct.new(:target, :data, keyword_init: true)
    XmlDocument = Struct.new(:declaration, :prolog, :root, :epilog, :doctype,
                             keyword_init: true)

    JsonObject = Struct.new(:pairs, keyword_init: true)
    JsonNumber = Struct.new(:literal, keyword_init: true)

    YamlAnchored = Struct.new(:value, :anchor, keyword_init: true)
    YamlAlias = Struct.new(:anchor, keyword_init: true)
    YamlFlow = Struct.new(:value, keyword_init: true)
    YamlMergeKey = Struct.new(:value, keyword_init: true)
    YamlPlain = Struct.new(:text, keyword_init: true)

    HtmlElement = Struct.new(:name, :attrs, :children, :void,
                             keyword_init: true)
    HtmlText = Struct.new(:raw, keyword_init: true)
    HtmlComment = Struct.new(:content, keyword_init: true)
    HtmlDocument = Struct.new(:doctype, :root, keyword_init: true)

    module_function

    def mix(seed, index, salt)
      (seed * 1_000_003) + (index * 97) + salt
    end

    def pick(array, rng)
      array[rng.rand(array.length)]
    end

    def xml_escape_text(value)
      value.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
    end

    def xml_escape_attr(value)
      xml_escape_text(value).gsub('"', "&quot;")
    end

    def json_escape(value)
      out = +""
      value.each_char do |char|
        code = char.ord
        out << case char
               when '"' then "\\\""
               when "\\" then "\\\\"
               when "\b" then "\\b"
               when "\f" then "\\f"
               when "\n" then "\\n"
               when "\r" then "\\r"
               when "\t" then "\\t"
               else
                 code < 0x20 ? format("\\u%04x", code) : char
               end
      end
      out
    end

    def quote_json_string(value)
      %("#{json_escape(value)}")
    end

    # YAML double-quoted scalar: the JSON escapes plus raw UTF-8.
    def quote_yaml_string(value)
      %("#{json_escape(value)}")
    end

    # -- cases --

    def xml_case(seed, index)
      builder = XmlBuilder.new(seed, index)
      doc = builder.build
      base = render_xml(doc)
      features = builder.features.uniq
      {
        id: "xml/#{seed}/#{index}",
        format: :xml,
        seed: seed,
        index: index,
        input: base,
        features: features,
        pairs: xml_pairs(seed, index, doc, base),
      }
    end

    def json_case(seed, index)
      builder = JsonBuilder.new(seed, index)
      root = builder.build
      base = render_json(root)
      features = builder.features.uniq
      expected_rejected = features.include?(:duplicate_keys) ||
        features.include?(:number_overflow)
      {
        id: "json/#{seed}/#{index}",
        format: :json,
        seed: seed,
        index: index,
        input: base,
        features: features,
        expected_rejected: expected_rejected,
        pairs: if expected_rejected
                 []
               else
                 json_pairs(seed, index, root, base,
                            features)
               end,
      }
    end

    def yaml_case(seed, index)
      builder = YamlBuilder.new(seed, index)
      root = builder.build
      features = builder.features.uniq
      render_seed = mix(seed, index, 330)
      base = render_yaml(root, features: features,
                               rng: Random.new(render_seed))
      {
        id: "yaml/#{seed}/#{index}",
        format: :yaml,
        seed: seed,
        index: index,
        input: base,
        features: features,
        pairs: yaml_pairs(seed, index, root, base, features, render_seed),
      }
    end

    def html_case(seed, index)
      builder = HtmlBuilder.new(seed, index)
      doc = builder.build
      base = render_html(doc)
      features = builder.features.uniq
      {
        id: "html/#{seed}/#{index}",
        format: :html,
        seed: seed,
        index: index,
        input: base,
        features: features,
        pairs: html_pairs(base),
      }
    end

    # -- XML --

    def xml_pairs(seed, index, doc, base)
      pairs = []
      rng = Random.new(mix(seed, index, 501))
      shuffled = render_xml(doc, attr_rng: rng, shuffle_attrs: true)
      if shuffled != base
        pairs << {
          kind: :attribute_order, left: base, right: shuffled,
          options: { format: :xml }, expected: true
        }
      end
      formatted = attempt { Canon.format_xml(base) }
      if formatted[0] == :ok && formatted[1] != base
        pairs << {
          kind: :whitespace, left: base, right: formatted[1],
          options: { format: :xml, profile: :rendered }, expected: true
        }
      end
      changed = inject_root_child(base)
      if changed != base
        pairs << {
          kind: :changed, left: base, right: changed,
          options: { format: :xml }, expected: false
        }
      end
      pairs
    end

    def inject_root_child(base)
      marker = "</root>"
      position = base.rindex(marker)
      return base if position.nil?

      "#{base[0...position]}<fuzzadded/>#{base[position..]}"
    end

    def render_xml(doc, attr_rng: nil, shuffle_attrs: false)
      out = +""
      out << doc.declaration.to_s
      doc.prolog.each { |node| out << render_xml_node(node) }
      out << doc.doctype.to_s
      out << render_xml_node(doc.root, attr_rng: attr_rng,
                                       shuffle_attrs: shuffle_attrs)
      doc.epilog.each { |node| out << render_xml_node(node) }
      out
    end

    def render_xml_node(node, attr_rng: nil, shuffle_attrs: false)
      case node
      when XmlElement
        render_xml_element(node, attr_rng, shuffle_attrs)
      when XmlText then node.raw
      when XmlCdata then "<![CDATA[#{node.content}]]>"
      when XmlComment then "<!--#{node.content}-->"
      when XmlPi
        node.data.empty? ? "<?#{node.target}?>" : "<?#{node.target} #{node.data}?>"
      else
        raise ArgumentError, "unknown XML node #{node.class}"
      end
    end

    def render_xml_element(node, attr_rng, shuffle_attrs)
      attrs = node.attrs
      if shuffle_attrs && attrs.length > 1
        shuffled = attrs.shuffle(random: attr_rng)
        shuffled = attrs.rotate(1) if shuffled == attrs
        attrs = shuffled
      end
      attr_text = attrs.map do |name, value|
        %( #{name}="#{value}")
      end.join
      if node.children.empty?
        node.self_closing ? "<#{node.name}#{attr_text}/>" : "<#{node.name}#{attr_text}></#{node.name}>"
      else
        inner = node.children.map do |child|
          render_xml_node(child, attr_rng: attr_rng,
                                 shuffle_attrs: shuffle_attrs)
        end.join
        "<#{node.name}#{attr_text}>#{inner}</#{node.name}>"
      end
    end

    class XmlBuilder
      attr_reader :features

      def initialize(seed, index)
        @rng = Random.new(Generator.mix(seed, index, 101))
        families = Generator::XML_FAMILIES
        @primary = families[index % families.length]
        secondary = families[@rng.rand(families.length)]
        @wanted = [@primary]
        @wanted << secondary if @rng.rand < 0.45 && secondary != @primary
        @features = []
        @doctype = nil
        @entity_name = "ent"
        @root_ns = []
        @scope = {}
        @undeclared = false
        @redeclared = false
        @attr_special_added = false
      end

      def build
        setup_entities if wanted?(:dtd_entity)
        setup_namespaces if wanted?(:namespace) || wanted?(:ns_undeclare)
        declaration = build_declaration
        root = build_element("root", 0, @scope, root: true)
        doc = Generator::XmlDocument.new(
          declaration: declaration, prolog: [], root: root, epilog: [],
          doctype: @doctype
        )
        apply_features(doc)
        ensure_root_shape(doc)
        mark(:plain) if @primary == :plain
        doc
      end

      private

      def wanted?(feature)
        @wanted.include?(feature)
      end

      def mark(*symbols)
        symbols.each { |symbol| @features << symbol unless @features.include?(symbol) }
      end

      def pick(array)
        array[@rng.rand(array.length)]
      end

      def setup_entities
        @doctype = %(<!DOCTYPE root [<!ENTITY #{@entity_name} "entity text">]>)
        mark(:dtd_entity)
      end

      def setup_namespaces
        @root_ns = []
        @scope = {}
        if wanted?(:ns_undeclare)
          @root_ns << ["xmlns", "urn:fuzz:default"]
          @scope[""] = "urn:fuzz:default"
          @root_ns << ["xmlns:p", "urn:fuzz:p"]
          @scope["p"] = "urn:fuzz:p"
        else
          style = @rng.rand(3)
          if style != 0
            @root_ns << ["xmlns", "urn:fuzz:default"]
            @scope[""] = "urn:fuzz:default"
          end
          if style != 1
            count = 1 + @rng.rand(2)
            %w[p q].first(count).each do |prefix|
              @root_ns << ["xmlns:#{prefix}", "urn:fuzz:#{prefix}"]
              @scope[prefix] = "urn:fuzz:#{prefix}"
            end
          end
        end
        mark(:namespace)
      end

      def build_declaration
        case @rng.rand(3)
        when 0 then nil
        when 1 then %(<?xml version="1.0"?>)
        else %(<?xml version="1.0" encoding="UTF-8"?>)
        end
      end

      def build_element(name, depth, scope, root: false)
        attrs = root ? @root_ns.map(&:dup) : []
        child_scope = scope.dup
        apply_nested_namespaces(attrs, child_scope, depth)
        used_names = attrs.map(&:first)
        if root
          if wanted?(:attr_whitespace_charrefs) && !@attr_special_added
            name = unique_special_name(used_names)
            used_names << name
            attrs << [name, special_attr_value]
          end
          @rng.rand(0..2).times do
            attrs << next_attr(used_names, scope)
          end
          while attrs.length < 2
            attrs << next_attr(used_names, scope)
          end
        else
          @rng.rand(0..3).times do
            attrs << next_attr(used_names, scope)
          end
        end
        element_name = root ? "root" : build_child_name(scope)
        children = build_children(depth, child_scope)
        self_closing = children.empty? ? @rng.rand < 0.5 : false
        Generator::XmlElement.new(
          name: element_name, attrs: attrs, children: children,
          self_closing: self_closing
        )
      end

      def apply_nested_namespaces(attrs, scope, depth)
        return if depth.zero?

        if wanted?(:ns_undeclare) && !@undeclared &&
            !scope[""].to_s.empty? && @rng.rand < 0.5
          attrs << ["xmlns", ""]
          scope[""] = ""
          @undeclared = true
          mark(:ns_undeclare, :namespace)
        elsif wanted?(:namespace) && !@redeclared && @rng.rand < 0.25
          new_uri = "urn:fuzz:alt#{@rng.rand(1..3)}"
          if scope[""] != new_uri
            attrs << ["xmlns", new_uri]
            scope[""] = new_uri
            @redeclared = true
            mark(:namespace)
          end
        end
      end

      def build_child_name(scope)
        local = pick(Generator::XML_NAMES)
        prefixes = scope.keys.reject(&:empty?)
        if !prefixes.empty? && (wanted?(:namespace) || @rng.rand < 0.15)
          "#{pick(prefixes)}:#{local}"
        else
          local
        end
      end

      def next_attr(used_names, scope)
        loop do
          local = pick(Generator::XML_ATTR_NAMES)
          prefixes = scope.keys.reject(&:empty?)
          name =
            if !prefixes.empty? && @rng.rand < 0.15
              "#{pick(prefixes)}:#{local}"
            else
              local
            end
          next if used_names.include?(name)

          used_names << name
          return [name, attr_value]
        end
      end

      def special_attr_value
        @attr_special_added = true
        mark(:attr_whitespace_charrefs)
        case @rng.rand(5)
        when 0, 1
          value = pick(Generator::XML_ATTR_CHARREF_WHITESPACE)
          mark(:attribute_charref_whitespace, :attr_charrefs,
               :attr_whitespace)
          value
        when 2, 3
          mark(:attr_whitespace)
          pick(Generator::XML_ATTR_LITERAL_WHITESPACE)
        else
          mark(:attr_charrefs)
          pick(Generator::XML_ATTR_SPECIALS)
        end
      end

      def unique_special_name(used_names)
        loop do
          name = "special#{@rng.rand(1000)}"
          return name unless used_names.include?(name)
        end
      end

      def attr_value
        roll = @rng.rand(100)
        if roll < 8
          mark(:attr_whitespace, :attr_charrefs)
          value = pick(Generator::XML_ATTR_CHARREF_WHITESPACE)
          if value.match?(/&#(?:10|9|13);/)
            mark(:attribute_charref_whitespace)
          end

          value
        elsif roll < 16
          mark(:attr_whitespace)
          pick(Generator::XML_ATTR_LITERAL_WHITESPACE)
        elsif roll < 24
          mark(:attr_charrefs)
          pick(Generator::XML_ATTR_SPECIALS)
        elsif roll < 30 && @doctype
          mark(:entity_reference)
          "pre &#{@entity_name}; post"
        elsif roll < 40
          mark(:non_ascii)
          Generator.xml_escape_attr(pick(Generator::UNICODE_VALUES))
        elsif roll < 44
          ""
        else
          Generator.xml_escape_attr("v#{@rng.rand(1000)}")
        end
      end

      def build_children(depth, scope)
        return [] if depth >= 3

        children = []
        count = @rng.rand(0..3)
        count = 1 if depth.zero? && wanted?(:ns_undeclare)
        count.times do
          children << build_element(build_child_name(scope), depth + 1, scope)
        end
        children << text_node if children.empty? || @rng.rand(100) < 30
        children
      end

      def text_node
        roll = @rng.rand(100)
        if roll < 8
          mark(:non_ascii)
          Generator::XmlText.new(
            raw: Generator.xml_escape_text(pick(Generator::UNICODE_VALUES)),
          )
        elsif roll < 16
          Generator::XmlText.new(raw: pick(Generator::XML_TEXT_SPECIALS))
        elsif roll < 22 && @doctype
          mark(:entity_reference)
          Generator::XmlText.new(raw: "before &#{@entity_name}; after")
        else
          Generator::XmlText.new(
            raw: Generator.xml_escape_text(pick(Generator::XML_WORDS)),
          )
        end
      end

      def apply_features(doc)
        root = doc.root
        elements = all_elements(root)
        apply_cdata(elements) if wanted?(:cdata)
        apply_cdata_whitespace(elements) if wanted?(:cdata_whitespace_only)
        apply_pi(doc, elements) if wanted?(:pi)
        apply_comment(doc, elements) if wanted?(:comment)
        apply_entity_reference(elements) if wanted?(:dtd_entity)
        apply_empty_elements(root) if wanted?(:empty_elements)
        apply_attr_special(root) if wanted?(:attr_whitespace_charrefs)
        apply_crlf(elements) if wanted?(:crlf)
        apply_non_ascii(elements) if wanted?(:non_ascii)
        apply_mixed_content(doc, elements) if wanted?(:mixed_content)
        apply_whitespace_only_text(root) if wanted?(:whitespace_only_text)
        apply_ns_undeclare(root, elements) if wanted?(:ns_undeclare)
        mark(:plain) if @primary == :plain
      end

      def all_elements(node, out = [])
        return out unless node.is_a?(Generator::XmlElement)

        out << node
        node.children.each { |child| all_elements(child, out) }
        out
      end

      def apply_cdata(elements)
        target = pick(elements)
        mark(:adjacent_cdata) if cdata_child?(target)
        content =
          if @rng.rand(100) < 30
            Generator.xml_escape_text(pick(Generator::UNICODE_VALUES))
          else
            pick(Generator::XML_CDATA_CONTENT)
          end
        target.children << Generator::XmlCdata.new(content: content)
        mark(:cdata)
      end

      def apply_cdata_whitespace(elements)
        target = pick(elements)
        mark(:adjacent_cdata) if cdata_child?(target)
        target.children << Generator::XmlCdata.new(
          content: pick(Generator::XML_WHITESPACE_ONLY),
        )
        mark(:cdata, :cdata_whitespace_only)
      end

      def cdata_child?(element)
        element.children.any?(Generator::XmlCdata)
      end

      def apply_pi(doc, elements)
        node = pi_node
        doc.prolog << node
        if @rng.rand(100) < 40
          pick(elements).children << pi_node
        end
        mark(:pi)
      end

      def pi_node
        target = pick(Generator::XML_PI_TARGETS)
        if @rng.rand(100) < 30
          mark(:pi_whitespace)
          Generator::XmlPi.new(
            target: target, data: pick(Generator::XML_PI_DATA_IRREGULAR),
          )
        else
          Generator::XmlPi.new(
            target: target, data: pick(Generator::XML_PI_DATA),
          )
        end
      end

      def apply_comment(doc, elements)
        doc.prolog << Generator::XmlComment.new(
          content: pick(Generator::XML_COMMENTS),
        )
        pick(elements).children << Generator::XmlComment.new(
          content: pick(Generator::XML_COMMENTS),
        )
        mark(:comment)
      end

      def apply_entity_reference(elements)
        target = pick(elements)
        target.children << Generator::XmlText.new(
          raw: "before &#{@entity_name}; after",
        )
        mark(:entity_reference)
      end

      def apply_empty_elements(root)
        root.children << Generator::XmlElement.new(
          name: "empty_self", attrs: [], children: [], self_closing: true,
        )
        root.children << Generator::XmlElement.new(
          name: "empty_explicit", attrs: [], children: [],
          self_closing: false
        )
        mark(:empty_elements)
      end

      def apply_attr_special(root)
        return if @attr_special_added

        used = root.attrs.map(&:first)
        loop do
          name = "special_#{@rng.rand(1000)}"
          next if used.include?(name)

          root.attrs << [name, special_attr_value]
          break
        end
      end

      def apply_crlf(elements)
        target = pick(elements)
        raw = "line1\r\nline2&#13;line3\nline4"
        target.children << Generator::XmlText.new(raw: raw)
        mark(:crlf, :cr_text_ref)
      end

      def apply_non_ascii(elements)
        target = pick(elements)
        target.children << Generator::XmlText.new(
          raw: Generator.xml_escape_text(pick(Generator::UNICODE_VALUES)),
        )
        mark(:non_ascii)
      end

      def apply_mixed_content(doc, elements)
        target =
          elements.find do |element|
            element.children.any?(Generator::XmlElement)
          end || doc.root
        unless target.children.any?(Generator::XmlElement)
          target.children << Generator::XmlElement.new(
            name: "mixed", attrs: [], children: [], self_closing: true,
          )
        end
        mixed = [Generator::XmlText.new(
          raw: Generator.xml_escape_text("mixed start"),
        )]
        target.children.each_with_index do |child, position|
          mixed << child
          if child.is_a?(Generator::XmlElement)
            mixed << Generator::XmlText.new(
              raw: Generator.xml_escape_text("between #{position}"),
            )
          end
        end
        mixed << Generator::XmlText.new(
          raw: Generator.xml_escape_text("mixed end"),
        )
        target.children = mixed
        mark(:mixed_content)
      end

      def apply_whitespace_only_text(root)
        leaf = Generator::XmlElement.new(
          name: "ws_only", attrs: [],
          children: [Generator::XmlText.new(
            raw: pick(Generator::XML_WHITESPACE_ONLY),
          )],
          self_closing: false
        )
        root.children << leaf
        mark(:whitespace_only_text)
      end

      def apply_ns_undeclare(root, elements)
        return if @undeclared

        target = elements[1..]&.first
        unless target
          target = Generator::XmlElement.new(
            name: "undeclared", attrs: [], children: [],
            self_closing: false
          )
          root.children << target
        end
        unless target.attrs.any? { |name, _| name == "xmlns" }
          target.attrs << ["xmlns", ""]
        end
        @undeclared = true
        mark(:ns_undeclare, :namespace)
      end

      def ensure_root_shape(doc)
        root = doc.root
        root.self_closing = false
        if root.children.empty?
          root.children << Generator::XmlText.new(raw: "root text")
        end
      end
    end

    # -- JSON --

    def json_pairs(seed, index, root, base, _features)
      pairs = []
      rng = Random.new(mix(seed, index, 521))
      shuffled = deep_shuffle_json(root, rng)
      right = render_json(shuffled, indent: 2)
      if right == base
        formatted = attempt { Canon.format_json(base) }
        if formatted[0] == :ok && formatted[1] != base
          pairs << {
            kind: :canonical_format, left: base, right: formatted[1],
            options: { format: :json }, expected: true
          }
        end
      else
        pairs << {
          kind: :key_order, left: base, right: right,
          options: { format: :json }, expected: true
        }
      end
      changed = JsonObject.new(
        pairs: root.pairs + [["fuzz_changed", "changed"]],
      )
      changed_text = render_json(changed)
      if changed_text != base
        pairs << {
          kind: :changed, left: base, right: changed_text,
          options: { format: :json }, expected: false
        }
      end
      pairs
    end

    def deep_shuffle_json(node, rng)
      case node
      when JsonObject
        pairs = node.pairs.shuffle(random: rng).map do |key, value|
          [key, deep_shuffle_json(value, rng)]
        end
        JsonObject.new(pairs: pairs)
      when Array
        node.map { |value| deep_shuffle_json(value, rng) }
      else
        node
      end
    end

    def render_json(value, indent: nil, level: 0)
      case value
      when JsonObject
        render_json_object(value, indent, level)
      when Array
        render_json_array(value, indent, level)
      when String then quote_json_string(value)
      when JsonNumber then value.literal
      when true then "true"
      when false then "false"
      when nil then "null"
      else
        raise ArgumentError, "unknown JSON value #{value.class}"
      end
    end

    def render_json_object(node, indent, level)
      return "{}" if node.pairs.empty?

      if indent
        inner = node.pairs.map do |key, value|
          "#{'  ' * (level + 1)}#{quote_json_string(key)}: " \
            "#{render_json(value, indent: indent, level: level + 1)}"
        end.join(",\n")
        "{\n#{inner}\n#{'  ' * level}}"
      else
        inner = node.pairs.map do |key, value|
          "#{quote_json_string(key)}: #{render_json(value)}"
        end.join(",")
        "{#{inner}}"
      end
    end

    def render_json_array(node, indent, level)
      return "[]" if node.empty?

      if indent
        inner = node.map do |value|
          "#{'  ' * (level + 1)}#{render_json(value, indent: indent, level: level + 1)}"
        end.join(",\n")
        "[\n#{inner}\n#{'  ' * level}]"
      else
        "[#{node.map { |value| render_json(value) }.join(',')}]"
      end
    end

    class JsonBuilder
      attr_reader :features

      def initialize(seed, index)
        @rng = Random.new(Generator.mix(seed, index, 201))
        families = Generator::JSON_FAMILIES
        @primary = families[index % families.length]
        secondary = families[@rng.rand(families.length)]
        @wanted = [@primary]
        @wanted << secondary if @rng.rand < 0.45 && secondary != @primary
        @features = []
        @key_counter = 0
        @number_counter = 0
      end

      def build
        root = Generator::JsonObject.new(pairs: [])
        base_count = 2 + @rng.rand(2)
        base_count.times do
          root.pairs << [next_key("key"), json_value(1)]
        end
        apply_features(root)
        mark(:plain) if @primary == :plain
        root
      end

      private

      def wanted?(feature)
        @wanted.include?(feature)
      end

      def mark(*symbols)
        symbols.each { |symbol| @features << symbol unless @features.include?(symbol) }
      end

      def pick(array)
        array[@rng.rand(array.length)]
      end

      def next_key(prefix)
        @key_counter += 1
        "#{prefix}#{@key_counter}"
      end

      def apply_features(root)
        if wanted?(:duplicate_keys)
          key = "duplicate"
          root.pairs << [key, Generator::JsonNumber.new(literal: "1")]
          root.pairs << [key, "two"]
          mark(:duplicate_keys)
        end
        apply_number_extremes(root) if wanted?(:number_extremes)
        apply_number_overflow(root) if wanted?(:number_overflow)
        apply_unicode(root) if wanted?(:unicode)
        apply_escapes(root) if wanted?(:escapes)
        apply_empty_containers(root) if wanted?(:empty_containers)
        apply_nested(root) if wanted?(:nested_containers) ||
          wanted?(:deep_nesting)
        mark(:plain) if @primary == :plain
      end

      def apply_number_extremes(root)
        mark(:number_extremes)
        literals = Generator::JSON_EXTREME_LITERALS.shuffle(random: @rng).first(2)
        literals.each do |literal|
          root.pairs << [next_key("extreme"),
                         Generator::JsonNumber.new(literal: literal)]
        end
        if @rng.rand(100) < 50
          root.pairs << [
            next_key("tiny"),
            Generator::JsonNumber.new(literal: Generator::JSON_TINY_FRACTION),
          ]
          mark(:tiny_fraction)
        end
      end

      def apply_number_overflow(root)
        mark(:number_overflow)
        literal = @rng.rand(2).zero? ? "1e999" : "-1e999"
        root.pairs << [next_key("overflow"),
                       Generator::JsonNumber.new(literal: literal)]
      end

      def apply_unicode(root)
        mark(:unicode)
        root.pairs << ["unicode_#{next_key('u')}",
                       pick(Generator::JSON_UNICODE)]
        root.pairs << ["clé_#{@rng.rand(100)}", pick(Generator::JSON_UNICODE)]
      end

      def apply_escapes(root)
        mark(:escapes)
        root.pairs << [next_key("escaped"),
                       "line\nbreak\t\"quoted\"\\back\x01"]
      end

      def apply_empty_containers(root)
        mark(:empty_containers)
        root.pairs << [next_key("empty_obj"), Generator::JsonObject.new(pairs: [])]
        root.pairs << [next_key("empty_arr"), []]
      end

      def apply_nested(root)
        if wanted?(:deep_nesting)
          mark(:nested_containers, :deep_nesting)
          deep = Generator::JsonNumber.new(literal: "7")
          4.times do |level|
            deep =
              if level.even?
                Generator::JsonObject.new(pairs: [["n#{level}", deep]])
              else
                [deep]
              end
          end
          root.pairs << [next_key("deep"), deep]
        else
          mark(:nested_containers)
          root.pairs << [
            next_key("nested"),
            Generator::JsonObject.new(
              pairs: [["arr", [Generator::JsonNumber.new(literal: "1"),
                               Generator::JsonObject.new(
                                 pairs: [["x", "y"]],
                               )]]],
            ),
          ]
        end
      end

      def json_value(depth)
        if depth >= 4
          return json_scalar
        end

        roll = @rng.rand(100)
        if roll < 22
          Generator::JsonObject.new(
            pairs: Array.new(1 + @rng.rand(3)) do
              [next_key(pick(Generator::JSON_KEYS)), json_value(depth + 1)]
            end,
          )
        elsif roll < 44
          Array.new(@rng.rand(0..3)) { json_value(depth + 1) }
        else
          json_scalar
        end
      end

      def json_scalar
        roll = @rng.rand(100)
        if roll < 42
          json_string
        elsif roll < 78
          json_number
        else
          [true, false, nil][@rng.rand(3)]
        end
      end

      def json_string
        roll = @rng.rand(100)
        if roll < 12 && wanted?(:unicode)
          mark(:unicode)
          pick(Generator::JSON_UNICODE)
        elsif roll < 24 && wanted?(:escapes)
          mark(:escapes)
          "line\nbreak\t\"quoted\"\\back\x01"
        elsif roll < 32
          pick(Generator::JSON_UNICODE)
        else
          pick(Generator::JSON_STRINGS)
        end
      end

      def json_number
        @number_counter += 1
        roll = @rng.rand(100)
        if roll < 10 && wanted?(:number_extremes)
          literal = pick(Generator::JSON_EXTREME_LITERALS)
          mark(:number_extremes)
          Generator::JsonNumber.new(literal: literal)
        elsif roll < 55
          Generator::JsonNumber.new(literal: @rng.rand(-1000..1000).to_s)
        elsif roll < 90
          value = (@rng.rand * 1000).round(6)
          mark(:decimal_float) if value != value.to_i
          Generator::JsonNumber.new(literal: value.to_s)
        else
          Generator::JsonNumber.new(literal: "#{@rng.rand(1..9)}e#{@rng.rand(-5..5)}")
        end
      end
    end

    # -- YAML --

    def render_yaml(root, features:, rng:)
      YamlRenderer.new(features: features, rng: rng).render(root)
    end

    def yaml_pairs(seed, index, root, base, features, render_seed)
      pairs = []
      if anchor_document?(features)
        formatted = attempt { Canon.format_yaml(base) }
        if formatted[0] == :ok && formatted[1] != base
          pairs << {
            kind: :canonical_format, left: base, right: formatted[1],
            options: { format: :yaml }, expected: true
          }
        end
      else
        rng = Random.new(mix(seed, index, 531))
        shuffled = deep_shuffle_yaml(root, rng)
        right = render_yaml(shuffled, features: features,
                                      rng: Random.new(render_seed))
        if right == base
          right = render_yaml(rotate_root_pairs(root), features: features,
                                                       rng: Random.new(render_seed))
        end
        if right != base
          pairs << {
            kind: :key_order, left: base, right: right,
            options: { format: :yaml }, expected: true
          }
        end
      end
      changed = root.dup
      changed["fuzz_changed"] = "changed"
      changed_text = render_yaml(changed, features: features,
                                          rng: Random.new(render_seed))
      if changed_text != base
        pairs << {
          kind: :changed, left: base, right: changed_text,
          options: { format: :yaml }, expected: false
        }
      end
      pairs
    end

    def anchor_document?(features)
      features.any? do |feature|
        ANCHOR_FEATURES.include?(feature)
      end
    end

    def deep_shuffle_yaml(node, rng)
      case node
      when Hash
        pairs = node.to_a.shuffle(random: rng)
        pairs = pairs.rotate(1) if pairs.length > 1 && pairs == node.to_a
        result = {}
        pairs.each do |key, value|
          result[key] = if key.is_a?(Generator::YamlMergeKey)
                          value
                        else
                          deep_shuffle_yaml(value, rng)
                        end
        end
        result
      when Array
        node.map { |value| deep_shuffle_yaml(value, rng) }
      when Generator::YamlFlow
        Generator::YamlFlow.new(
          value: deep_shuffle_yaml(node.value, rng),
        )
      else
        node
      end
    end

    def rotate_root_pairs(root)
      result = {}
      root.to_a.rotate(1).each { |key, value| result[key] = value }
      result
    end

    class YamlRenderer
      def initialize(features:, rng:)
        @features = features
        @rng = rng
        @lines = []
        @comment_counter = 0
      end

      def render(root)
        @lines << "---"
        emit_block(root, 0)
        text = "#{@lines.join("\n")}\n"
        if @features.include?(:crlf)
          text = text.gsub("\n", "\r\n")
        end
        text
      end

      private

      def emit_block(node, level)
        case node
        when Hash then emit_mapping(node, level)
        when Array then emit_sequence(node, level)
        else
          @lines << "#{'  ' * level}#{inline(node)}"
        end
      end

      def emit_mapping(node, level)
        node.each_pair do |key, value|
          if key.is_a?(Generator::YamlMergeKey)
            @lines << "#{'  ' * level}<<: #{flow_render(key.value)}"
            next
          end
          comment(level) if comment_here?
          emit_mapping_pair(key, value, level)
        end
      end

      def emit_mapping_pair(key, value, level)
        prefix = "#{'  ' * level}#{Generator.quote_yaml_string(key)}:"
        if value.is_a?(Generator::YamlAnchored)
          underlying = value.value
          if container_block?(underlying)
            @lines << "#{prefix} &#{value.anchor}"
            emit_block(underlying, level + 1)
          else
            @lines << "#{prefix} &#{value.anchor} #{inline(underlying)}"
          end
        elsif container_block?(value)
          @lines << prefix
          emit_block(value, level + 1)
        else
          @lines << "#{prefix} #{inline(value)}"
        end
      end

      def emit_sequence(node, level)
        node.each do |item|
          indent = "  " * level
          comment(level) if comment_here?
          if item.is_a?(Generator::YamlAnchored) &&
              container_block?(item.value)
            @lines << "#{indent}- &#{item.anchor}"
            emit_block(item.value, level + 1)
          elsif container_block?(item)
            @lines << "#{indent}-"
            emit_block(item, level + 1)
          else
            @lines << "#{indent}- #{inline(item)}"
          end
        end
      end

      def container_block?(value)
        return false if value.is_a?(Generator::YamlFlow)

        if value.is_a?(Hash)
          !value.empty?
        elsif value.is_a?(Array)
          !value.empty?
        else
          false
        end
      end

      def comment(level)
        @comment_counter += 1
        @lines << "#{'  ' * level}# fuzz comment #{@comment_counter}"
      end

      def comment_here?
        @features.include?(:comment) && @rng.rand(100) < 35
      end

      def inline(value)
        case value
        when String then Generator.quote_yaml_string(value)
        when Integer, Float then value.to_s
        when true then "true"
        when false then "false"
        when nil then "null"
        when Generator::YamlPlain then value.text
        when Generator::YamlAlias then "*#{value.anchor}"
        when Generator::YamlFlow then flow_render(value.value)
        when Generator::YamlAnchored
          "&#{value.anchor} #{inline(value.value)}"
        when Generator::YamlMergeKey
          "<<"
        when Hash, Array then flow_render(value)
        else
          raise ArgumentError, "unknown YAML value #{value.class}"
        end
      end

      def flow_render(value)
        case value
        when Generator::YamlAlias then "*#{value.anchor}"
        when Generator::YamlAnchored
          "&#{value.anchor} #{flow_render(value.value)}"
        when Generator::YamlFlow then flow_render(value.value)
        when Generator::YamlPlain then value.text
        when Hash
          pairs = value.map do |key, entry|
            if key.is_a?(Generator::YamlMergeKey)
              "<<: #{flow_render(key.value)}"
            else
              "#{Generator.quote_yaml_string(key)}: #{flow_render(entry)}"
            end
          end
          "{#{pairs.join(', ')}}"
        when Array
          "[#{value.map { |item| flow_render(item) }.join(', ')}]"
        else
          inline(value)
        end
      end
    end

    class YamlBuilder
      attr_reader :features

      def initialize(seed, index)
        @rng = Random.new(Generator.mix(seed, index, 301))
        families = Generator::YAML_FAMILIES
        @primary = families[index % families.length]
        secondary = families[@rng.rand(families.length)]
        @wanted = [@primary]
        @wanted << secondary if @rng.rand < 0.45 && secondary != @primary
        @features = []
        @key_counter = 0
        @anchor_counter = 0
      end

      def build
        root = build_root
        apply_features(root)
        mark(:plain) if @primary == :plain
        root
      end

      private

      def wanted?(feature)
        @wanted.include?(feature)
      end

      def mark(*symbols)
        symbols.each { |symbol| @features << symbol unless @features.include?(symbol) }
      end

      def pick(array)
        array[@rng.rand(array.length)]
      end

      def next_key(prefix = "k")
        @key_counter += 1
        "#{prefix}#{@key_counter}"
      end

      def build_root
        if wanted?(:merge_list)
          build_merge_list
        elsif wanted?(:merge_key)
          build_merge_key
        elsif wanted?(:anchor)
          build_anchor
        else
          plain_root
        end
      end

      def plain_root
        root = {}
        (2 + @rng.rand(3)).times do
          root[next_key("key")] = yaml_value(1)
        end
        root
      end

      def build_anchor
        mark(:anchor)
        anchor = "a#{@anchor_counter}"
        @anchor_counter += 1
        root = {}
        root[next_key("anchor_def")] =
          Generator::YamlAnchored.new(value: small_mapping, anchor: anchor)
        root[next_key("alias_ref")] = Generator::YamlAlias.new(anchor: anchor)
        root[next_key("tail")] = yaml_value(1)
        root
      end

      def build_merge_key
        mark(:merge_key, :anchor)
        anchor = "m#{@anchor_counter}"
        @anchor_counter += 1
        root = {}
        root[next_key("base")] =
          Generator::YamlAnchored.new(value: small_mapping, anchor: anchor)
        merged = {}
        merged[Generator::YamlMergeKey.new(
          value: Generator::YamlAlias.new(anchor: anchor),
        )] = nil
        merged[next_key("override")] = yaml_value(1)
        root[next_key("merged")] = merged
        root[next_key("tail")] = yaml_value(1)
        root
      end

      def build_merge_list
        mark(:merge_list, :merge_key, :anchor)
        anchor_a = "la#{@anchor_counter}"
        @anchor_counter += 1
        anchor_b = "lb#{@anchor_counter}"
        @anchor_counter += 1
        root = {}
        root[next_key("first")] =
          Generator::YamlAnchored.new(value: small_mapping,
                                      anchor: anchor_a)
        root[next_key("second")] =
          Generator::YamlAnchored.new(value: small_mapping,
                                      anchor: anchor_b)
        merged = {}
        merged[Generator::YamlMergeKey.new(
          value: [
            Generator::YamlAlias.new(anchor: anchor_a),
            Generator::YamlAlias.new(anchor: anchor_b),
          ],
        )] = nil
        merged[next_key("override")] = yaml_value(1)
        root[next_key("merged")] = merged
        root
      end

      def small_mapping
        mapping = {}
        (1 + @rng.rand(2)).times do
          mapping[next_key("sub")] = yaml_scalar
        end
        mapping
      end

      def apply_features(root)
        mark(:comment) if wanted?(:comment)
        mark(:crlf) if wanted?(:crlf)
        apply_flow(root) if wanted?(:flow)
        apply_unicode(root) if wanted?(:unicode)
        apply_bool_like(root) if wanted?(:bool_like)
        apply_empty_containers(root) if wanted?(:empty_containers)
        apply_multiline(root) if wanted?(:multiline_strings)
      end

      def apply_flow(root)
        mark(:flow)
        key, value = root.find { |_, entry| container?(entry) }
        if key
          root[key] = Generator::YamlFlow.new(value: wrap_flowable(value))
        else
          root[next_key("flow")] = Generator::YamlFlow.new(
            value: { "a" => [1, 2], "b" => "x" },
          )
        end
      end

      def wrap_flowable(value)
        case value
        when Generator::YamlAnchored
          Generator::YamlAnchored.new(value: wrap_flowable(value.value),
                                      anchor: value.anchor)
        when Generator::YamlAlias then value
        else value
        end
      end

      def container?(value)
        return false if value.is_a?(Generator::YamlAnchored)

        value.is_a?(Hash) || value.is_a?(Array)
      end

      def apply_unicode(root)
        mark(:unicode)
        root["clé_#{@rng.rand(100)}"] = pick(Generator::YAML_UNICODE)
        root[next_key("unicode")] = pick(Generator::YAML_UNICODE)
      end

      def apply_bool_like(root)
        mark(:bool_like)
        Generator::YAML_BOOL_LIKE.each_with_index do |word, position|
          root[next_key("flag#{position}_")] = Generator::YamlPlain.new(text: word)
        end
      end

      def apply_empty_containers(root)
        mark(:empty_containers)
        root[next_key("empty_hash")] = {}
        root[next_key("empty_array")] = []
      end

      def apply_multiline(root)
        mark(:multiline_strings)
        root[next_key("multiline")] = pick(Generator::YAML_MULTILINE)
      end

      def yaml_value(depth)
        if depth >= 4
          return yaml_scalar
        end

        roll = @rng.rand(100)
        if roll < 25
          nested = {}
          (1 + @rng.rand(3)).times do
            nested[next_key("k")] = yaml_value(depth + 1)
          end
          nested
        elsif roll < 50
          Array.new(@rng.rand(0..3)) { yaml_value(depth + 1) }
        else
          yaml_scalar
        end
      end

      def yaml_scalar
        roll = @rng.rand(100)
        if roll < 45
          yaml_string
        elsif roll < 90
          Generator::YAML_SCALARS[@rng.rand(Generator::YAML_SCALARS.length)]
        else
          yaml_string
        end
      end

      def yaml_string
        roll = @rng.rand(100)
        if roll < 20 && wanted?(:unicode)
          mark(:unicode)
          pick(Generator::YAML_UNICODE)
        elsif roll < 35 && wanted?(:multiline_strings)
          mark(:multiline_strings)
          pick(Generator::YAML_MULTILINE)
        elsif roll < 55
          pick(Generator::YAML_STRINGS)
        elsif roll < 70
          pick(Generator::YAML_UNICODE)
        else
          pick(Generator::YAML_STRINGS)
        end
      end
    end

    # -- HTML --

    def html_pairs(base)
      pairs = []
      formatted = attempt { Canon.format_html(base) }
      if formatted[0] == :ok && formatted[1] != base
        pairs << {
          kind: :canonical_format, left: base, right: formatted[1],
          options: { format: :html }, expected: true
        }
      end
      marker = "</body>"
      position = base.rindex(marker)
      if position
        changed = "#{base[0...position]}<div>fuzzchanged</div>#{base[position..]}"
        pairs << {
          kind: :changed, left: base, right: changed,
          options: { format: :html }, expected: false
        }
      end
      pairs
    end

    def render_html(doc)
      out = +""
      out << doc.doctype.to_s
      out << render_html_node(doc.root)
      out
    end

    def render_html_node(node)
      case node
      when HtmlElement
        attrs = node.attrs.map do |name, value|
          %( #{name}="#{value}")
        end.join
        if node.void
          "<#{node.name}#{attrs}>"
        else
          inner = node.children.map { |child| render_html_node(child) }.join
          "<#{node.name}#{attrs}>#{inner}</#{node.name}>"
        end
      when HtmlText then node.raw
      when HtmlComment then "<!--#{node.content}-->"
      else
        raise ArgumentError, "unknown HTML node #{node.class}"
      end
    end

    class HtmlBuilder
      attr_reader :features

      def initialize(seed, index)
        @rng = Random.new(Generator.mix(seed, index, 401))
        families = Generator::HTML_FAMILIES
        @primary = families[index % families.length]
        secondary = families[@rng.rand(families.length)]
        @wanted = [@primary]
        @wanted << secondary if @rng.rand < 0.45 && secondary != @primary
        @features = []
      end

      def build
        head_children = [
          Generator::HtmlElement.new(
            name: "title", attrs: [],
            children: [Generator::HtmlText.new(
              raw: Generator.xml_escape_text(pick(Generator::HTML_WORDS)),
            )],
            void: false
          ),
        ]
        body_children = build_body_children
        apply_features(head_children, body_children)
        root = Generator::HtmlElement.new(
          name: "html", attrs: [],
          children: [
            Generator::HtmlElement.new(
              name: "head", attrs: [], children: head_children, void: false,
            ),
            Generator::HtmlElement.new(
              name: "body", attrs: [], children: body_children, void: false,
            ),
          ],
          void: false
        )
        doctype = wanted?(:doctype) ? "<!DOCTYPE html>" : nil
        mark(:doctype) if wanted?(:doctype)
        mark(:plain) if @primary == :plain
        Generator::HtmlDocument.new(doctype: doctype, root: root)
      end

      private

      def wanted?(feature)
        @wanted.include?(feature)
      end

      def mark(*symbols)
        symbols.each { |symbol| @features << symbol unless @features.include?(symbol) }
      end

      def pick(array)
        array[@rng.rand(array.length)]
      end

      def build_body_children
        Array.new(1 + @rng.rand(3)) do
          build_element(pick(Generator::HTML_TAGS), 1)
        end
      end

      def build_element(name, depth)
        attrs = []
        if (wanted?(:attributes) || @rng.rand(100) < 25) && @rng.rand(100) < 80
          attrs << ["id", "id#{@rng.rand(100)}"]
          attrs << ["class", pick(%w[alpha beta gamma])]
        end
        children = []
        children << html_text_node if depth < 2 || @rng.rand(100) < 50
        if depth < 1 && @rng.rand(100) < 60
          child_name = pick(Generator::HTML_TAGS)
          children << build_element(child_name, depth + 1)
        end
        Generator::HtmlElement.new(
          name: name, attrs: attrs, children: children, void: false,
        )
      end

      def html_text_node
        roll = @rng.rand(100)
        if roll < 10 && wanted?(:unicode)
          mark(:unicode)
          Generator::HtmlText.new(
            raw: Generator.xml_escape_text(pick(Generator::UNICODE_VALUES)),
          )
        elsif roll < 22 && wanted?(:entities)
          mark(:entities)
          Generator::HtmlText.new(raw: pick(Generator::HTML_ENTITIES))
        elsif roll < 30
          Generator::HtmlText.new(
            raw: Generator.xml_escape_text(pick(Generator::UNICODE_VALUES)),
          )
        else
          Generator::HtmlText.new(
            raw: Generator.xml_escape_text(pick(Generator::HTML_WORDS)),
          )
        end
      end

      def apply_features(head_children, body_children)
        apply_doctype_feature
        apply_void_elements(body_children) if wanted?(:void_elements)
        apply_comments(head_children, body_children) if wanted?(:comment)
        apply_entities(body_children) if wanted?(:entities)
        apply_unicode(body_children) if wanted?(:unicode)
        apply_attributes(body_children) if wanted?(:attributes)
        apply_whitespace(body_children) if wanted?(:whitespace)
      end

      def apply_doctype_feature
        mark(:doctype) if wanted?(:doctype)
      end

      def apply_void_elements(body_children)
        mark(:void_elements)
        body_children << Generator::HtmlElement.new(
          name: "br", attrs: [], children: [], void: true,
        )
        body_children << Generator::HtmlElement.new(
          name: "img", attrs: [["src", "x.png"]], children: [], void: true,
        )
        body_children << Generator::HtmlElement.new(
          name: "hr", attrs: [], children: [], void: true,
        )
      end

      def apply_comments(head_children, body_children)
        mark(:comment, :head_comment)
        head_children << Generator::HtmlComment.new(
          content: pick(Generator::HTML_COMMENTS),
        )
        body_children << Generator::HtmlComment.new(
          content: pick(Generator::HTML_COMMENTS),
        )
      end

      def apply_entities(body_children)
        mark(:entities)
        body_children << Generator::HtmlElement.new(
          name: "p", attrs: [],
          children: [Generator::HtmlText.new(
            raw: pick(Generator::HTML_ENTITIES),
          )],
          void: false
        )
      end

      def apply_unicode(body_children)
        mark(:unicode)
        body_children << Generator::HtmlElement.new(
          name: "p", attrs: [],
          children: [Generator::HtmlText.new(
            raw: Generator.xml_escape_text(pick(Generator::UNICODE_VALUES)),
          )],
          void: false
        )
      end

      def apply_attributes(body_children)
        mark(:attributes)
        body_children << Generator::HtmlElement.new(
          name: "div",
          attrs: [
            ["id", "fuzz#{@rng.rand(1000)}"],
            ["class", "alpha beta"],
            ["data-x", "1"],
          ],
          children: [Generator::HtmlText.new(raw: "attributed")],
          void: false,
        )
      end

      # Only block-boundary whitespace is layout whitespace for the
      # default HTML profile; whitespace between two inline siblings
      # is significant (#112/#137) and is not an equivalent-by-
      # construction pair (moxml/canon#435).
      def apply_whitespace(body_children)
        mark(:whitespace)
        spaced = []
        inserted = false
        body_children.each_with_index do |child, position|
          spaced << child
          following = body_children[position + 1]
          next unless following && block_whitespace?(child) &&
            block_whitespace?(following)

          spaced << Generator::HtmlText.new(raw: "\n  ")
          inserted = true
        end
        unless inserted
          spaced << Generator::HtmlElement.new(
            name: "p", attrs: [],
            children: [Generator::HtmlText.new(raw: "spaced")],
            void: false
          )
          spaced << Generator::HtmlText.new(raw: "\n  ")
          spaced << Generator::HtmlElement.new(
            name: "div", attrs: [],
            children: [Generator::HtmlText.new(raw: "spaced")],
            void: false
          )
        end
        body_children.replace(spaced)
      end

      def block_whitespace?(child)
        child.is_a?(Generator::HtmlElement) &&
          %w[p div ul li hr].include?(child.name)
      end
    end

    # Attempts a property operation, returning [:ok, value] or [:err, error].
    def attempt
      [:ok, yield]
    rescue StandardError => e
      [:err, e]
    end
  end
end
