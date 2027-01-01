# frozen_string_literal: true

module Canon
  module Schema
    # XML schema adapters producing the {Canon::Schema::IR} from XSD
    # 1.0/1.1, DTD and RELAX NG documents (moxml/canon#546).
    #
    # Validation is never implemented here: invalid-document detection
    # stays delegated to the engine validators
    # ({Canon::Validators::XsdValidator} and moxml). This adapter only
    # reads schema declarations into the shared IR so schema-aware
    # diff/merge/ compatibility can consume ordering, cardinality,
    # types, keys and namespaces.
    #
    # @example
    #   ir = Canon::Schema::XMLSchema.load_xsd(xsd_text)
    #   ir.root.properties["invoice"].metadata[:type] # => "InvoiceType"
    #   ir.definition("InvoiceType").content_model.ordered? # => true
    module XMLSchema
      XSD_NS = "http://www.w3.org/2001/XMLSchema"
      RELAXNG_NS = "http://relaxng.org/ns/structure/1.0"
      RELAXNG_COMPAT_NS = "http://relaxng.org/ns/compatibility/annotations/1.0"
      XML_NS = "http://www.w3.org/XML/1998/namespace"
      XSD_DATATYPES_NS = "http://www.w3.org/2001/XMLSchema-datatypes"
      XSI_NS = "http://www.w3.org/2001/XMLSchema-instance"

      DIALECTS = %i[xsd dtd relax_ng].freeze

      autoload :XSD, "canon/schema/xml/xsd"
      autoload :DTD, "canon/schema/xml/dtd"
      autoload :RelaxNG, "canon/schema/xml/relax_ng"
      autoload :Support, "canon/schema/xml/support"

      module_function

      # Loads an XML schema document into the Schema IR.
      #
      # @param source [String] schema text
      # @param dialect [Symbol, String, nil] :xsd, :dtd or :relax_ng;
      #   when nil the dialect is detected from the source
      # @return [Canon::Schema::IR]
      def load(source, dialect: nil)
        dialect = detect_dialect(source) if dialect.nil?
        key = normalize_dialect(dialect)
        case key
        when :xsd then XSD.load(source)
        when :dtd then DTD.load(source)
        when :relax_ng then RelaxNG.load(source)
        end
      end

      # Parses an XSD 1.0/1.1 document into the Schema IR.
      # @param source [String] XSD text
      # @return [Canon::Schema::IR]
      def load_xsd(source)
        XSD.load(source)
      end

      # Parses a DTD document (or internal DTD subset) into the Schema IR.
      # @param source [String] DTD text
      # @return [Canon::Schema::IR]
      def load_dtd(source)
        DTD.load(source)
      end

      # Parses a RELAX NG (XML syntax) schema into the Schema IR.
      # @param source [String] RELAX NG XML text
      # @return [Canon::Schema::IR]
      def load_relax_ng(source)
        RelaxNG.load(source)
      end

      def load_relaxng(source)
        load_relax_ng(source)
      end

      # Resolves a named schema reference or type declaration for the
      # XML dialects: the local definition when present, otherwise the
      # built-in XSD datatype descriptor (or nil).
      #
      # @param ir [Canon::Schema::IR]
      # @param name [String] local or prefixed QName
      # @return [Canon::Schema::Node, Canon::Schema::Datatype, nil]
      def resolve(schema_ir, reference)
        Support.resolve_reference(schema_ir, reference)
      end

      # @param source [String]
      # @return [Symbol]
      def detect_dialect(source)
        text = source.to_s.lstrip
        return :dtd if text.start_with?("<!")
        return :dtd if text.match?(/\A<!ELEMENT\b/)

        root_ns = peek_root_namespace(text)
        return :relax_ng if root_ns == RELAXNG_NS
        return :xsd if root_ns == XSD_NS

        if text.include?("relaxng") && text.include?(RELAXNG_NS)
          :relax_ng
        else
          :xsd
        end
      end

      # @param dialect [Symbol, String]
      # @return [Symbol]
      def normalize_dialect(dialect)
        key = dialect.to_s.downcase.tr("-", "_").to_sym
        key = :relax_ng if %i[relaxng rng].include?(key)
        key = :xsd if %i[schema xmlschema].include?(key)
        return key if DIALECTS.include?(key)

        raise InvalidSchemaError,
              "unsupported XML schema dialect: #{dialect.inspect} " \
              "(expected xsd, dtd or relax_ng)"
      end

      def peek_root_namespace(text)
        # Lightweight scan of the root element's xmlns declaration so
        # dialect detection does not need a full parse.
        match = text.match(/<([A-Za-z_][\w.-]*:)?([A-Za-z_][\w.-]*)([^>]*)>/m)
        return nil unless match

        attrs = match[3]
        prefix = match[1]&.delete_suffix(":")
        if prefix
          ns = attrs[/\bxmlns:#{Regexp.escape(prefix)}="([^"]+)"/, 1]
          return ns if ns
        end
        attrs[/\bxmlns="([^"]+)"/, 1]
      end
    end
  end
end
