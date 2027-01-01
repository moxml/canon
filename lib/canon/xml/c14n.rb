# frozen_string_literal: true

module Canon
  module Xml
    # XML Canonicalization 1.1 implementation
    # Per W3C Recommendation: https://www.w3.org/TR/xml-c14n11/
    class C14n
      # Canonicalize an XML document
      # @param xml [String] XML document as string
      # @param with_comments [Boolean] Include comments in canonical form
      # @return [String] Canonical form in UTF-8
      def self.canonicalize(xml, with_comments: false)
        Canon::Limits.check_xml_input!(xml, format: :xml)
        if (native = native_canonicalize(xml, with_comments))
          return native
        end

        # Build XPath data model
        root_node = c14n_data_model(xml)

        # Process to canonical form
        processor = Processor.new(with_comments: with_comments)
        processor.process(root_node)
      end

      # Canonical XML requires entity references expanded to their
      # replacement text (REC-xml-c14n11 §2.3). moxml's DOM adapters
      # preserve non-standard entity references instead — the leptris
      # adapter rewrites them to in-band `\uFFFC<key>name;` markers
      # before parsing (Moxml::Entity), and its `:keep` mode leaves
      # EntityReference nodes — so the record stream and wrapper walk
      # see marker text or an unexpanded reference, not the text. The
      # SAX builder is the canon-owned parse that sees the engine's
      # expanded character data (the same parse the streaming digest
      # lane rides): route documents carrying non-standard entity
      # references through it. Documents without them keep the DOM
      # path.
      def self.c14n_data_model(xml)
        normalized = DataModel.normalize_encoding(xml)
        # Keep every text node through the parse and drop the ignorable
        # blank runs in one tree pass (WhitespacePolicy.prune_ignorable_blanks):
        # the per-element classification the native lane's `noblanks: true`
        # parse applies (libxml2 areBlanks / libleptris DROP_WS_TEXT — a
        # blank run survives after text, as an element's only content, or
        # under an inherited xml:space="preserve").
        model = if entity_references?(normalized)
                  SaxBuilder.parse(normalized, preserve_whitespace: true)
                else
                  DataModel.from_xml(normalized, preserve_whitespace: true)
                end
        WhitespacePolicy.prune_ignorable_blanks(model)
        model
      end

      # True when the document carries a non-standard named entity
      # reference (`&name;`, other than the five XML predefined
      # entities) somewhere — the condition under which moxml's
      # marker pipeline rewrites the source. Moxml's own predicate is
      # the single source of truth so the routing matches the
      # preprocessing exactly; numeric character references and the
      # predefined entities never trigger it.
      def self.entity_references?(xml)
        return false unless xml.is_a?(String)
        return false unless xml.valid_encoding?

        Moxml::Entity.nonstandard_entity?(xml)
      rescue EncodingError
        false
      end

      # leptris' C-side C14N 1.1 — 23x faster than the Ruby processor
      # through canon's own API (1MB document) and the DEFAULT lane
      # since libleptris 1.9.178 (gem 1.9.178.0): the leptris#1117
      # families are closed by the native parse-policy knob
      # (`noblanks: true` — same compact bytes as the Ruby lane's
      # parse) and by the canonicalizer itself (whitespace-only PI
      # data dropped, document-level "\n" separators inserted). The
      # one residual byte difference vs the Ruby lane is intentional
      # and a correctness improvement: document-level PIs now
      # serialize in document order (REC-xml-c14n 2.1) instead of
      # the Ruby lane's non-conformant root-first reorder. Relative
      # namespace URIs raise exactly as the Ruby lane does.
      # Comments mode keeps the Ruby path regardless (the native
      # seam exposes no with-comments form). CANON_C14N_BACKEND=ruby
      # forces the stdlib lane.
      def self.native_canonicalize(xml, with_comments)
        return nil if with_comments
        return nil if ENV["CANON_C14N_BACKEND"].to_s.casecmp("ruby").zero?
        return nil unless Canon::XmlBackend.moxml? &&
          Canon::XmlParsing.moxml_adapter_name == :leptris
        return nil unless native_c14n_available?

        # Entity-bearing documents route to the Ruby processor: the
        # native lane parses through moxml, whose entity-marker
        # preprocessing leaves `\uFFFC<key>name;` markers in the
        # native tree that the C canonicalizer serializes
        # (canon#428). The Ruby lane's SAX-builder parse sees the
        # engine's expanded character data — the same parse the
        # streaming digest lane rides — so the lanes agree.
        return nil if entity_references?(xml)

        validate_relative_namespaces!(xml)

        # Fast parse for the common well-formed case: the strict moxml
        # option takes the engine's validating parse path (several times
        # the parse cost on small documents), while this native lane
        # never needs the strict tree — malformed input belongs to the
        # Ruby processor (the conformance reference) anyway. A recover
        # parse is inspected for recorded errors/diagnostics (or a
        # missing root) and handed to the Ruby lane when anything was
        # repaired; clean documents keep the identical native tree.
        doc = Canon::XmlParsing.moxml_context.parse(xml,
                                                    readonly: true,
                                                    noblanks: true,
                                                    strict: false)
        begin
          if doc.root.nil? || doc.parse_errors.any? ||
              doc.parse_diagnostics.any?
            return nil
          end

          doc.native.c14n(::Leptris::XML::FFI::C14N_1_1, nil,
                          mode: ::Leptris::XML::FFI::C14N_MODE_CANONICAL)
        ensure
          doc.free
        end
      rescue StandardError => e
        # A Ractor error is a defect in canon's own state handling, not a
        # property of the document: swallowing it here silently switched a
        # worker onto the Ruby processor while the main Ractor kept the
        # native lane, so one document produced different canonical bytes
        # and digests per Ractor (canon#364). Let it surface.
        raise if defined?(::Ractor) && e.is_a?(::Ractor::Error)

        # Malformed inputs are the Ruby path's domain (recovery parse
        # + parse_errors surfacing), not the native lane's.
        nil
      end

      # Canon::Error parity with the Ruby lane, whose parse rejects
      # relative namespace URIs. A declaration-shaped scan; a
      # relative-URI-shaped string inside CDATA is the only false
      # positive this can produce.
      RELATIVE_NS_DECL = /xmlns(?::[\w.-]+)?="([^"]*)"/
      URI_SCHEME = %r{\A[a-zA-Z][a-zA-Z0-9+.-]*:}

      def self.validate_relative_namespaces!(xml)
        return unless xml.is_a?(String)

        xml.scan(RELATIVE_NS_DECL) do |(uri)|
          next if uri.nil? || uri.empty?

          unless uri.match?(URI_SCHEME)
            raise Canon::Error, "Relative namespace URI not allowed: #{uri}"
          end
        end
      end

      NATIVE_PROBE_KEY = :c14n_native_available
      private_constant :NATIVE_PROBE_KEY

      # Probed once per Ractor: the main Ractor keeps the answer in the
      # module ivar, a worker in its own bag.
      def self.native_c14n_available?
        return @native_c14n_available unless @native_c14n_available.nil?

        available = defined?(::Leptris::XML::FFI::C14N_1_1) &&
          ::Leptris::XML::FFI.constants.include?(:C14N_MODE_CANONICAL)
        return Canon::RactorSupport.local[NATIVE_PROBE_KEY] ||= available unless Canon::RactorSupport.main_ractor?

        @native_c14n_available = available
      end

      # Reset the current Ractor's probe; used by tests.
      def self.reset_native_probe!
        return Canon::RactorSupport.local.delete(NATIVE_PROBE_KEY) unless Canon::RactorSupport.main_ractor?

        @native_c14n_available = nil
      end

      # Canonicalize a document subset selected by XPath expression.
      #
      # Implements W3C C14N 1.1 subset canonicalization:
      # 1. Evaluates XPath against the document tree
      # 2. Marks matched nodes as the node-set
      # 3. Renders canonical form for only the selected nodes,
      #    with namespace and attribute inheritance from excluded ancestors
      #
      # @param xml [String] XML document as string
      # @param xpath [String] XPath expression for subset selection
      # @param with_comments [Boolean] Include comments in canonical form
      # @param native [Symbol, Boolean] engine selection: `:auto`
      #   (default: canon-rs `xml_c14n_subset` when the magnus extension
      #   is loaded), `true` (native required) or `false` (pure Ruby)
      # @return [String] Canonical form in UTF-8
      def self.canonicalize_subset(xml, xpath, with_comments: false,
                                   native: :auto)
        Canon::Limits.check_xml_input!(xml, format: :xml)
        enabled = Canon::Native.enabled?(native)
        eligible = enabled && Canon::XmlBackend.moxml? && native_utf8?(xml) &&
          xpath.is_a?(String) && [true, false].include?(with_comments)
        ok, value = native_attempt(native, eligible) do
          Canon::Native.xml_c14n_subset(xml, xpath,
                                        with_comments: with_comments)
        end
        return value if ok

        root_node = c14n_data_model(xml)

        # Evaluate XPath and mark the node-set (the C14N marking law:
        # matched nodes and their descendants; the root always rides)
        matched = XPathEngine.evaluate(root_node, xpath)
        NodeSetMarker.mark(root_node, matched)

        # Process to canonical form
        processor = Processor.new(with_comments: with_comments)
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
    end
  end
end
