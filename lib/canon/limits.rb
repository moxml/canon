# frozen_string_literal: true

module Canon
  # Parse-hardening hazard limits (moxml/canon#449).
  #
  # One home for every resource limit Canon applies to untrusted input:
  # bytes, document nesting depth, tree node count (including YAML alias
  # expansion) and XML entity expansion. Limit breaches raise
  # {Canon::SizeLimitExceededError} with a deterministic `limit_type`:
  #
  # * `:file_size` — input bytes exceed `max_file_size`.
  # * `:node_count` — parsed tree/value nodes exceed `max_node_count`
  #   (for YAML, every alias-expanded occurrence counts).
  # * `:document_depth` — element/container nesting exceeds `max_depth`
  #   (clamped by the engine's own parser cap where one is lower).
  # * `:entity_expansion` — XML internal-entity expansion exceeds the
  #   expanded-byte budget.
  #
  # Configuration lives on the existing per-format `DiffConfig`
  # (`max_file_size`, `max_node_count`, `max_depth`), so every knob is
  # readable from `CANON_<KEY>` / `CANON_<FORMAT>_DIFF_<KEY>`
  # environment variables and programmatic setters. A value of zero or
  # less disables the corresponding Canon-side check; the engines' own
  # parser caps are never disabled (XML 256, JSON 999, YAML 1000).
  #
  # Performance note: every check has an allocation-free fast path.
  # Deep-content checks (nesting, entity expansion, alias expansion)
  # only run when cheap C-level prefilters say the input can possibly
  # breach a limit.
  module Limits
    # Default maximum document nesting depth (containers/elements; the
    # root element/container is depth 1).
    MAX_DEPTH = 1000

    # Effective per-engine depth caps. The XML DOM/SAX engines refuse
    # documents nested deeper than 256 (libxml2 XML_MAX_DEPTH without
    # XML_PARSE_HUGE); the JSON engine refuses a value enclosed by 1000
    # containers (so 999 levels are accepted); the YAML engines refuse
    # nesting at 1001 levels.
    XML_ENGINE_DEPTH = 256
    JSON_ENGINE_DEPTH = 999
    YAML_ENGINE_DEPTH = 1000

    # A document's expanded XML entity content may not exceed this
    # multiple of its raw byte size (the billion-laughs defense; the
    # absolute expanded-byte budget is the format's `max_file_size`).
    MAX_ENTITY_AMPLIFICATION = 10

    # Byte sets used by the markup/JSON scanners.
    QUOTE_BYTES = [34, 39].freeze
    SPACE_BYTES = [32, 9, 10, 13].freeze
    JSON_OPEN_BYTES = [91, 123].freeze
    JSON_CLOSE_BYTES = [93, 125].freeze
    HTML_TAG_NAME_END_BYTES = [32, 9, 10, 13, 47, 62, 60].freeze

    # HTML void elements: never push nesting depth.
    VOID_ELEMENTS = %w[
      area base basefont bgsound br col embed frame hr img input keygen
      link meta param source track wbr
    ].freeze

    # HTML raw-text elements: content is not markup; skip to the matching
    # close tag. `plaintext` has no close tag (skips to EOF).
    RAW_TEXT_ELEMENTS = %w[
      script style textarea title xmp iframe noembed noframes plaintext
    ].freeze

    # HTML elements whose end tag may be omitted by the HTML parser
    # (`<p>a<p>b`, `<li>`, table cells). Their source nesting is not
    # tree nesting, so they do not increment the depth counter.
    OPTIONAL_END_ELEMENTS = %w[
      p li dt dd option optgroup tr td th thead tbody tfoot caption
      colgroup rt rp
    ].freeze

    class << self
      # --- Configuration-backed limits -----------------------------------

      # Configured maximum input bytes for +format+, or nil when the
      # format is not config-backed.
      def max_file_size(format)
        cfg = format_config(format)
        cfg&.diff&.max_file_size
      end

      # Configured maximum tree node count for +format+.
      def max_node_count(format)
        cfg = format_config(format)
        cfg&.diff&.max_node_count
      end

      # Configured maximum nesting depth for +format+.
      def max_depth(format)
        cfg = format_config(format)
        cfg&.diff&.max_depth
      end

      # Configured depth limit, or nil when disabled (zero or negative).
      def configured_depth_limit(format)
        limit = max_depth(format)
        limit&.positive? ? limit : nil
      end

      # Effective XML depth limit: the configured limit clamped to the
      # XML engine's own cap.
      def effective_xml_depth_limit(format = :xml)
        limit = max_depth(format)
        limit&.positive? ? [limit, XML_ENGINE_DEPTH].min : nil
      end

      # Effective JSON depth limit (yeptris refuses a value enclosed by
      # 1000 containers, so 999 levels are accepted).
      def effective_json_depth_limit(format = :json)
        limit = max_depth(format)
        limit&.positive? ? [limit, JSON_ENGINE_DEPTH].min : nil
      end

      # Effective YAML depth limit (both engines refuse nesting at 1001).
      def effective_yaml_depth_limit(format = :yaml)
        limit = max_depth(format)
        limit&.positive? ? [limit, YAML_ENGINE_DEPTH].min : nil
      end

      # --- Generic checks ------------------------------------------------

      # Raise when a String input exceeds the format's byte limit.
      def check_file_size!(content, format)
        return content unless content.is_a?(String)

        limit = max_file_size(format)
        return content unless limit&.positive?

        size = content.bytesize
        return content if size <= limit

        raise Canon::SizeLimitExceededError.new(:file_size, size, limit)
      end

      # --- XML -----------------------------------------------------------

      # Full XML input guard: bytes, entity expansion, and (when the
      # configured depth limit is stricter than the engine cap) nesting
      # depth. Allocation-free on the common path.
      def check_xml_input!(xml, format: :xml)
        return xml unless xml.is_a?(String)

        check_file_size!(xml, format)
        check_xml_entity_expansion!(xml, format: format)
        configured = max_depth(format)
        if configured&.positive? &&
            configured < XML_ENGINE_DEPTH
          check_xml_depth!(xml, format, configured)
        end
        xml
      end

      # Source nesting depth guard with an explicit limit.
      def check_xml_depth!(xml, format = :xml, limit = nil)
        return xml unless xml.is_a?(String)

        limit ||= effective_xml_depth_limit(format)
        return xml unless limit&.positive?
        return xml if lt_count(xml) <= limit

        depth = xml_markup_depth(xml, limit)
        return xml if depth <= limit

        raise Canon::SizeLimitExceededError.new(:document_depth, depth, limit)
      end

      # Called on the engine-parse failure path only: a failure caused by
      # excessive nesting is reported as a limit breach instead of a
      # generic parse error (or a silent empty recovery). Returns nil for
      # shallow/malformed input so existing parse-error handling stands.
      def check_xml_depth_on_failure!(xml, format: :xml)
        return nil unless xml.is_a?(String)

        limit = effective_xml_depth_limit(format)
        return nil unless limit
        return nil if lt_count(xml) <= limit

        depth = xml_markup_depth(xml, limit)
        return nil if depth <= limit

        raise Canon::SizeLimitExceededError.new(:document_depth, depth, limit)
      end

      # Translate a libxml2-style "Excessive depth in document: N" engine
      # error into a limit breach. Returns nil for any other error.
      def raise_for_xml_engine_error!(error, format = :xml)
        message = error.message.to_s
        return nil unless message.include?("Excessive depth in document")

        actual = message[/Excessive depth in document:\s*(\d+)/, 1]
        limit = effective_xml_depth_limit(format) || XML_ENGINE_DEPTH
        raise Canon::SizeLimitExceededError.new(
          :document_depth, actual&.to_i, limit
        )
      end

      # Translate an engine entity-amplification failure into the
      # deterministic entity-expansion limit error.
      def raise_for_xml_entity_error!(error, _format = :xml)
        message = error.message.to_s
        return nil unless message.include?("amplification")

        raise Canon::SizeLimitExceededError.new(:entity_expansion, nil, nil)
      end

      # Max element nesting depth of an XML string, stopping as soon as
      # the depth passes +stop_after+. Comments, CDATA sections,
      # processing instructions and declarations (including a DOCTYPE
      # internal subset) are skipped; `<` inside attribute values is
      # handled by the quote-aware tag scan.
      def xml_markup_depth(xml, stop_after = nil)
        s = markup_bytes(xml)
        len = s.bytesize
        pos = 0
        depth = 0
        max = 0
        while (lt = s.index("<", pos))
          nb = s.getbyte(lt + 1)
          if nb == 47 # '/'
            depth -= 1 if depth.positive?
            gt = s.index(">", lt + 2)
            pos = gt ? gt + 1 : len
          elsif nb == 33 # '!'
            if s.byteslice(lt, 4) == "<!--"
              e = s.index("-->", lt + 4)
              pos = e ? e + 3 : len
            elsif s.byteslice(lt, 9) == "<![CDATA["
              e = s.index("]]>", lt + 9)
              pos = e ? e + 3 : len
            else
              pos = xml_declaration_end(s, lt + 2, len)
            end
          elsif nb == 63 # '?'
            e = s.index("?>", lt + 2)
            pos = e ? e + 2 : len
          elsif nb.nil?
            pos = len
          else
            p = lt + 1
            quote = 0
            while p < len
              c = s.getbyte(p)
              if quote != 0
                quote = 0 if c == quote
              elsif QUOTE_BYTES.include?(c)
                quote = c
              elsif c == 62 # '>'
                break
              end
              p += 1
            end
            unless s.getbyte(p - 1) == 47 # self-closing '/>'
              depth += 1
              if depth > max
                max = depth
                return max if stop_after && max > stop_after
              end
            end
            pos = p + 1
          end
        end
        max
      end

      # XML entity expansion guard. Only runs when the document declares
      # an internal entity (`<!ENTITY`): a document without internal
      # entity declarations cannot amplify. Expansion sizes are computed
      # with memoization and clamped to the budget, so a billion-laughs
      # declaration is rejected in time linear in the DTD size.
      def check_xml_entity_expansion!(xml, format: :xml)
        return xml unless xml.is_a?(String)

        view = entity_scan_view(xml)
        return xml unless view

        subset, dtd_start, dtd_end = xml_internal_subset(view)
        return xml unless subset

        entities = parse_xml_entities(subset)
        return xml if entities.empty?

        base = view.bytesize
        absolute = max_file_size(format)
        amp_limit = base * MAX_ENTITY_AMPLIFICATION
        limit = if absolute&.positive?
                  [absolute, amp_limit].min
                else
                  amp_limit
                end
        cap = limit + 1

        sizes = {}
        expanded = base
        rest = view.byteslice(0, dtd_start) + view.byteslice(dtd_end..)
        rest.scan(/&([^\s&;%<]+);/) do |(name)|
          key = [false, name]
          next unless entities.key?(key)

          size = entity_expansion_size(key, entities, sizes, cap, [])
          if size == :cycle
            expanded = cap
            break
          end
          next if size.nil?

          ref_len = name.bytesize + 2
          expanded += size - ref_len if size > ref_len
          break if expanded >= cap
        end

        if expanded < cap
          subset.scan(/%([^\s&;%<]+);/) do |(name)|
            key = [true, name]
            next unless entities.key?(key)

            size = entity_expansion_size(key, entities, sizes, cap, [])
            if size == :cycle
              expanded = cap
              break
            end
            next if size.nil?

            ref_len = name.bytesize + 2
            expanded += size - ref_len if size > ref_len
            break if expanded >= cap
          end
        end

        return xml if expanded <= limit

        raise Canon::SizeLimitExceededError.new(:entity_expansion, expanded,
                                                limit)
      end

      # --- HTML ----------------------------------------------------------

      # HTML input guard: bytes, entity expansion (XHTML) and source
      # nesting depth. The depth scanner treats HTML void elements,
      # raw-text elements and optional-end elements correctly so it does
      # not reject legitimate flat markup.
      def check_html_input!(html, format: :html)
        return html unless html.is_a?(String)

        check_file_size!(html, format)
        check_xml_entity_expansion!(html, format: format)
        limit = configured_depth_limit(format)
        return html unless limit
        return html if lt_count(html) <= limit

        depth = html_markup_depth(html, limit)
        return html if depth <= limit

        raise Canon::SizeLimitExceededError.new(:document_depth, depth, limit)
      end

      # Max HTML source nesting depth of elements that must be closed
      # explicitly (void elements, raw-text content and optional-end
      # elements do not inflate the depth). Stops at +stop_after + 1+.
      def html_markup_depth(html, stop_after = nil)
        s = markup_bytes(html)
        len = s.bytesize
        low = s.downcase
        pos = 0
        depth = 0
        max = 0
        names = []
        counted = []
        while (lt = s.index("<", pos))
          nb = s.getbyte(lt + 1)
          if nb == 47 # '/'
            pos = html_close_tag(s, lt, names, counted) do |popped|
              depth -= popped
            end
            next
          elsif nb == 33 # '!'
            if s.byteslice(lt, 4) == "<!--"
              e = s.index("-->", lt + 4)
              pos = e ? e + 3 : len
            elsif s.byteslice(lt, 9) == "<![CDATA["
              e = s.index("]]>", lt + 9)
              pos = e ? e + 3 : len
            else
              pos = xml_declaration_end(s, lt + 2, len)
            end
            next
          elsif nb == 63 # '?'
            e = s.index("?>", lt + 2)
            pos = e ? e + 2 : len
            next
          elsif nb.nil?
            break
          end

          first = nb
          unless html_name_start?(first)
            pos = lt + 1
            next
          end
          name_start = lt + 1
          p = name_start
          p += 1 while p < len &&
              !html_tag_name_end?(s.getbyte(p))
          name = s.byteslice(name_start, p - name_start).downcase
          gt = html_tag_end(s, p, len)
          self_closing = html_self_closing?(s, lt, gt)
          pos = gt + 1

          if void_or_self_closing?(name, self_closing)
            next
          end

          if OPTIONAL_END_ELEMENTS.include?(name)
            names << name
            counted << false
            next
          end

          depth += 1
          if depth > max
            max = depth
            return max if stop_after && max > stop_after
          end
          names << name
          counted << true

          next unless RAW_TEXT_ELEMENTS.include?(name)

          if name == "plaintext"
            pos = len
          else
            close = low.index("</#{name}", pos)
            if close
              gt2 = s.index(">", close + 2 + name.bytesize)
              pos = gt2 ? gt2 + 1 : len
            else
              pos = len
            end
            names.pop
            counted.pop
            depth -= 1
          end
        end
        max
      end

      # --- JSON ----------------------------------------------------------

      # JSON input guard: bytes and nesting depth. The depth scan runs
      # only when the bracket count proves depth can exceed the limit.
      def check_json_input!(json, format: :json)
        return json unless json.is_a?(String)

        check_file_size!(json, format)
        limit = effective_json_depth_limit(format)
        return json unless limit
        return json if bracket_count(json) <= limit

        depth = json_nesting_depth(json, limit)
        return json if depth <= limit

        raise Canon::SizeLimitExceededError.new(:document_depth, depth, limit)
      end

      # Max container nesting depth of a JSON text, stopping as soon as
      # the depth passes +stop_after+. Brackets inside string literals
      # are ignored (escape-aware).
      def json_nesting_depth(json, stop_after = nil)
        s = markup_bytes(json)
        len = s.bytesize
        depth = 0
        in_string = false
        escaped = false
        i = 0
        while i < len
          c = s.getbyte(i)
          if in_string
            if escaped
              escaped = false
            elsif c == 92 # '\'
              escaped = true
            elsif c == 34 # '"'
              in_string = false
            end
          elsif c == 34
            in_string = true
          elsif JSON_OPEN_BYTES.include?(c) # '[' or '{'
            depth += 1
            return depth if stop_after && depth > stop_after
          elsif JSON_CLOSE_BYTES.include?(c) # ']' or '}'
            depth -= 1 if depth.positive?
          end
          i += 1
        end
        depth
      end

      # --- YAML ----------------------------------------------------------

      # Translate a YAML parser's nesting-depth failure into a limit
      # breach. A parser that raises SystemStackError, a moxml format
      # error carrying `reason: :depth_limit`, or a syntax error with
      # the "nesting depth exceeds the limit" message is a depth
      # breach.
      def raise_for_yaml_depth_error!(error, format: :yaml)
        message = error.message.to_s
        return nil unless error.is_a?(SystemStackError) ||
          message.include?("nesting depth exceeds") ||
          (defined?(Moxml::FormatParseError) &&
            error.is_a?(Moxml::FormatParseError) &&
            error.reason == :depth_limit)

        limit = effective_yaml_depth_limit(format)
        return nil unless limit

        raise Canon::SizeLimitExceededError.new(:document_depth, nil, limit)
      end

      # Post-load YAML guard: alias expansion node budget and configured
      # depth limit. Only walks when the source can carry aliases (`*`)
      # or the configured depth limit is stricter than the engine cap;
      # a plain document pays a single C-level substring scan.
      def check_yaml_loaded!(source, value, format: :yaml)
        aliased = source.is_a?(String) && safe_include?(source, "*")
        configured = max_depth(format)
        depth_walk = configured&.positive? &&
          configured < YAML_ENGINE_DEPTH
        return value unless aliased || depth_walk

        limit = max_node_count(format)
        depth_limit = configured_depth_limit(format)
        walk_value!(value, format, limit, depth_limit, [0], 0)
        value
      end

      # --- Parsed value / tree walks ------------------------------------

      # Enforce the node-count and depth limits over a parsed JSON/YAML
      # value. Alias-shared YAML structures are counted per occurrence
      # (the expanded count), and the walk stops at the first breach.
      def check_value_node_count!(value, format)
        limit = max_node_count(format)
        depth_limit = configured_depth_limit(format)
        return value unless limit&.positive? ||
          depth_limit&.positive?

        walk_value!(value, format, limit, depth_limit, [0], 0)
        value
      end

      # Enforce the node-count and depth limits over a Canon XML/HTML
      # node tree.
      def check_tree_node_count!(node, format)
        limit = max_node_count(format)
        depth_limit = configured_depth_limit(format)
        return node unless limit&.positive? ||
          depth_limit&.positive?

        start_depth = node.is_a?(Canon::Xml::Nodes::RootNode) ? 0 : 1
        walk_tree!(node, limit, depth_limit, [0], start_depth)
        node
      end

      # Enforce the node-count limit over an engine document tree
      # (Moxml document or raw Nokogiri document). Nesting depth is
      # enforced from the source scan, not from the engine tree, because
      # HTML engine parses synthesize wrapper elements around fragments.
      def check_moxml_tree!(doc, format)
        limit = max_node_count(format)
        return doc unless limit&.positive?

        root = if doc.is_a?(Moxml::Document)
                 doc.root
               elsif defined?(Nokogiri) &&
                   doc.is_a?(Nokogiri::XML::Document)
                 doc.root
               else
                 doc
               end
        return doc if root.nil?

        walk_engine_tree!(root, limit, [0], 1)
        doc
      end

      private

      # encoding-safe substring probe (UTF-16 input raises on a
      # mismatched-encoding needle in String#include?)
      def safe_include?(text, needle)
        text.include?(needle)
      rescue Encoding::CompatibilityError, ArgumentError
        scan_text(text).include?(needle)
      end

      def lt_count(text)
        text.count("<")
      rescue Encoding::CompatibilityError, ArgumentError
        scan_text(text).count("<")
      end

      def bracket_count(text)
        text.count("[{")
      rescue Encoding::CompatibilityError, ArgumentError
        scan_text(text).count("[{")
      end

      # Decoded view for scanners that index characters: valid
      # ASCII-compatible input is used as-is; invalid bytes fall back to
      # a binary view and a non-ASCII-compatible encoding (UTF-16/32) is
      # transcoded once on the slow path.
      def scan_text(text)
        if text.encoding.ascii_compatible?
          return text.valid_encoding? ? text : text.b
        end

        text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      rescue EncodingError
        text.b
      end

      # Binary byte view for the byte-indexed scanners.
      def markup_bytes(text)
        text = scan_text(text)
        text.b
      end

      # Returns nil when no internal entity declaration is present;
      # otherwise the (decoded) view to scan.
      def entity_scan_view(xml)
        if xml.encoding.ascii_compatible?
          return nil unless safe_include?(xml, "<!ENTITY")

          xml
        else
          view = scan_text(xml)
          return nil unless view.include?("<!ENTITY")

          view
        end
      rescue EncodingError, ArgumentError
        nil
      end

      def format_config(format)
        config = Canon::Config.instance
        case format
        when :xml then config.xml
        when :html, :html4, :html5 then config.html
        when :json then config.json
        when :yaml then config.yaml
        end
      end

      def walk_value!(value, format, limit, depth_limit, count, depth)
        if value.is_a?(Hash) || value.is_a?(Array)
          depth += 1
          if depth_limit&.positive? && depth > depth_limit
            raise Canon::SizeLimitExceededError.new(:document_depth, depth,
                                                    depth_limit)
          end
        end
        count[0] += 1
        if limit&.positive? && count[0] > limit
          raise Canon::SizeLimitExceededError.new(:node_count, count[0], limit)
        end

        case value
        when Hash
          value.each_value do |item|
            walk_value!(item, format, limit, depth_limit, count, depth)
          end
        when Array
          value.each do |item|
            walk_value!(item, format, limit, depth_limit, count, depth)
          end
        end
      end

      def walk_tree!(node, limit, depth_limit, count, depth)
        return unless node.is_a?(Canon::Xml::Node)

        count[0] += 1
        if limit&.positive? && count[0] > limit
          raise Canon::SizeLimitExceededError.new(:node_count, count[0], limit)
        end
        if depth_limit&.positive? && depth > depth_limit
          raise Canon::SizeLimitExceededError.new(:document_depth, depth,
                                                  depth_limit)
        end

        node.children.each do |child|
          walk_tree!(child, limit, depth_limit, count, depth + 1)
        end
      end

      def walk_engine_tree!(node, limit, count, depth)
        count[0] += 1
        if count[0] > limit
          raise Canon::SizeLimitExceededError.new(:node_count, count[0], limit)
        end

        if node.is_a?(Moxml::Node)
          node.children.each do |child|
            walk_engine_tree!(child, limit, count, depth + 1)
          end
        elsif defined?(Nokogiri) && node.is_a?(Nokogiri::XML::Node)
          node.children.each do |child|
            walk_engine_tree!(child, limit, count, depth + 1)
          end
        end
      end

      # --- XML scanner helpers -------------------------------------------

      # Position after the '>' closing a declaration starting at +pos+
      # (quote- and internal-subset-bracket-aware).
      def xml_declaration_end(bytes, pos, len)
        quote = 0
        bracket = 0
        while pos < len
          b = bytes.getbyte(pos)
          if quote != 0
            quote = 0 if b == quote
          elsif QUOTE_BYTES.include?(b)
            quote = b
          elsif b == 91 # '['
            bracket += 1
          elsif b == 93 # ']'
            bracket -= 1 if bracket.positive?
          elsif b == 62 && !bracket.positive? # '>'
            return pos + 1
          end
          pos += 1
        end
        len
      end

      # Returns [subset_string, doctype_start, subset_end_plus_one] or
      # nil when the document has no DOCTYPE internal subset.
      def xml_internal_subset(xml)
        s = xml.b
        len = s.bytesize
        start = s.index("<!DOCTYPE")
        return nil unless start

        pos = start + 9
        quote = 0
        subset_start = nil
        while pos < len
          b = s.getbyte(pos)
          if quote != 0
            quote = 0 if b == quote
          elsif QUOTE_BYTES.include?(b)
            quote = b
          elsif b == 91 # '['
            subset_start = pos + 1
            break
          elsif b == 62 # '>'
            return nil
          end
          pos += 1
        end
        return nil unless subset_start

        pos = subset_start
        quote = 0
        while pos < len
          b = s.getbyte(pos)
          if quote != 0
            quote = 0 if b == quote
          elsif QUOTE_BYTES.include?(b)
            quote = b
          elsif b == 33 && s.byteslice(pos, 4) == "<!--"
            e = s.index("-->", pos + 4)
            pos = e ? e + 3 : len
            next
          elsif b == 60 && s.getbyte(pos + 1) == 63 # '<?'
            e = s.index("?>", pos + 2)
            pos = e ? e + 2 : len
            next
          elsif b == 93 # ']'
            return [s.byteslice(subset_start, pos - subset_start),
                    start, pos + 1]
          end
          pos += 1
        end
        nil
      end

      # Parse `<!ENTITY [%] name "value">` declarations from an internal
      # DTD subset. External declarations (SYSTEM/PUBLIC) map to nil (no
      # internal expansion).
      def parse_xml_entities(subset)
        clean = strip_xml_comments(subset)
        s = clean.b
        len = s.bytesize
        entities = {}
        pos = 0
        while (idx = s.index("<!ENTITY", pos))
          p = idx + 8
          p += 1 while p < len && xml_space?(s.getbyte(p))
          param = false
          if s.getbyte(p) == 37 # '%'
            param = true
            p += 1
            p += 1 while p < len && xml_space?(s.getbyte(p))
          end
          name_start = p
          p += 1 while p < len && !xml_space?(s.getbyte(p)) &&
              s.getbyte(p) != 62 && s.getbyte(p) != 34 && s.getbyte(p) != 39
          name = s.byteslice(name_start, p - name_start)
          p += 1 while p < len && xml_space?(s.getbyte(p))
          c = s.getbyte(p)
          if QUOTE_BYTES.include?(c)
            quote = c
            p += 1
            val_start = p
            p += 1 while p < len && s.getbyte(p) != quote
            value = s.byteslice(val_start, p - val_start)
            entities[[param, name]] = value unless name.empty?
            p += 1 if p < len
          else
            entities[[param, name]] = nil unless name.empty?
          end
          pos = declaration_gt(s, p, len)
        end
        entities
      end

      def strip_xml_comments(subset)
        s = subset.b
        out = +""
        pos = 0
        while (idx = s.index("<!--", pos))
          out << s.byteslice(pos, idx - pos)
          e = s.index("-->", idx + 4)
          pos = e ? e + 3 : s.bytesize
        end
        out << s.byteslice(pos, s.bytesize - pos)
        out
      end

      def declaration_gt(bytes, pos, len)
        quote = 0
        while pos < len
          b = bytes.getbyte(pos)
          if quote != 0
            quote = 0 if b == quote
          elsif QUOTE_BYTES.include?(b)
            quote = b
          elsif b == 62
            return pos + 1
          end
          pos += 1
        end
        len
      end

      # Expanded size (bytes) of an entity replacement text, memoized and
      # clamped at +cap+. Returns :cycle on a recursive definition.
      def entity_expansion_size(key, entities, sizes, cap, stack)
        return sizes[key] if sizes.key?(key)
        return :cycle if stack.include?(key)

        value = entities[key]
        return nil if value.nil?

        stack.push(key)
        total = value.bytesize
        value.scan(/([&%])([^\s&;%<]+);/) do |sigil, name|
          ref_key = [sigil == "%", name]
          next unless entities.key?(ref_key)

          size = entity_expansion_size(ref_key, entities, sizes, cap, stack)
          if size == :cycle
            stack.pop
            return :cycle
          end
          next if size.nil?

          ref_len = name.bytesize + 2
          total += size - ref_len if size > ref_len
          break if total >= cap
        end
        stack.pop
        sizes[key] = [total, cap].min
      end

      def xml_space?(byte)
        [32, 9, 10, 13].include?(byte)
      end

      # --- HTML scanner helpers ------------------------------------------

      def html_tag_name_end?(byte)
        [32, 9, 10, 13, 47, 62, 60].include?(byte)
      end

      def html_name_start?(byte)
        byte.between?(65, 90) || byte.between?(97, 122)
      end

      # Position of the '>' ending an HTML tag starting at +pos+.
      def html_tag_end(bytes, pos, len)
        quote = 0
        while pos < len
          c = bytes.getbyte(pos)
          if quote != 0
            quote = 0 if c == quote
          elsif QUOTE_BYTES.include?(c)
            quote = c
          elsif c == 62
            return pos
          end
          pos += 1
        end
        len - 1
      end

      def html_self_closing?(bytes, start_idx, end_idx)
        p = end_idx - 1
        p -= 1 while p > start_idx && SPACE_BYTES.include?(bytes.getbyte(p))
        bytes.getbyte(p) == 47
      end

      def void_or_self_closing?(name, self_closing)
        return true if self_closing

        VOID_ELEMENTS.include?(name)
      end

      # Pop the open-element stack through the matching close tag at +lt+;
      # yields the number of counted (depth-incrementing) elements
      # removed. Returns the position after the close tag.
      def html_close_tag(bytes, start_idx, names, counted)
        len = bytes.bytesize
        p = start_idx + 2
        p += 1 while p < len && !html_tag_name_end?(bytes.getbyte(p))
        name = bytes.byteslice(start_idx + 2, p - start_idx - 2).downcase
        gt = bytes.index(">", p)
        pos = gt ? gt + 1 : len

        idx = names.rindex(name)
        if idx
          popped = 0
          while names.size > idx
            names.pop
            popped += 1 if counted.pop
          end
          yield(popped) if popped.positive?
        end
        pos
      end
    end
  end
end
