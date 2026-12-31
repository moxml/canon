# frozen_string_literal: true

module Canon
  module Jsonld
    # IRI helpers for JSON-LD expansion: keyword classification, RFC 3986
    # reference resolution (Section 5.2, the basic algorithm JSON-LD
    # prescribes) and the RFC 3987 / Turtle well-formedness checks the
    # Deserialize JSON-LD to RDF algorithm applies before emitting quad
    # terms. Mirrors `canon_rs::jsonld::iri`.
    module Iri
      # The JSON-LD 1.1 keywords.
      KEYWORDS = [
        "@base", "@container", "@context", "@direction", "@graph", "@id",
        "@import", "@included", "@index", "@json", "@language", "@list",
        "@nest", "@none", "@prefix", "@propagate", "@protected", "@reverse",
        "@set", "@type", "@value", "@version", "@vocab"
      ].freeze

      # Dot segments removed by RFC 3986 Section 5.2.4.
      DOT_SEGMENTS = [".", ".."].freeze

      # Bytes allowed in an IRI outside percent-encoding.
      IRI_ASCII = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz" \
                  "0123456789-._~:/?#[]@!$&'()*+,;=%".bytes.freeze

      module_function

      # @param value [String] a term or IRI
      # @return [Boolean] true when `value` is a JSON-LD 1.1 keyword
      def keyword?(value)
        KEYWORDS.include?(value)
      end

      # @param value [String] a term or IRI
      # @return [Boolean] true when `value` has the form of a keyword
      #   (`@` followed by one or more ASCII letters)
      def looks_like_keyword?(value)
        return false unless value.start_with?("@") && value.length > 1

        value[1..].match?(/\A[A-Za-z]+\z/)
      end

      # @param value [String] a term or IRI
      # @return [Boolean] true when `value` is a blank node identifier
      def blank_node_id?(value)
        value.start_with?("_:") && value.length > 2
      end

      # @param value [String] a term or IRI
      # @return [Boolean] true when `value` begins with a valid RFC 3986
      #   scheme followed by `:`
      def has_scheme?(value)
        colon = value.index(":")
        return false unless colon

        scheme = value[0...colon]
        scheme.match?(/\A[A-Za-z][A-Za-z0-9+.-]*\z/)
      end

      # @param value [String] a term or IRI
      # @return [Boolean] true when `value` is an absolute IRI or a blank
      #   node identifier
      def absolute_iri?(value)
        has_scheme?(value) || blank_node_id?(value)
      end

      # @param value [String] a candidate IRI
      # @return [Boolean] true when `value` is a well-formed RFC 3987 IRI
      def well_formed_iri?(value)
        return false unless has_scheme?(value)
        return false if value.count("#") > 1

        index = 0
        bytes = value.bytes
        while index < bytes.length
          byte = bytes[index]
          if byte == 0x25 # %
            return false if index + 2 >= bytes.length
            return false unless hex?(bytes[index + 1]) && hex?(bytes[index + 2])

            index += 3
            next
          end
          if byte < 0x80
            return false unless IRI_ASCII.include?(byte)

            index += 1
          else
            char = value[index..].each_char.first
            return false unless iri_unicode?(char)

            index += char.bytesize
          end
        end
        true
      end

      # @param value [String] a candidate blank node identifier
      # @return [Boolean] true when `value` is a well-formed blank node
      #   identifier
      def well_formed_blank_node?(value)
        label = value.delete_prefix("_:")
        return false if label.empty? || label == value

        first = label[0]
        return false unless first.match?(/\A[A-Za-z0-9_]\z/)

        label[1..].each_char.all? do |char|
          char.match?(/\A[A-Za-z0-9_.-]\z/) || !char.ascii_only?
        end
      end

      # @param value [String] a candidate language tag
      # @return [Boolean] true when `value` is a well-formed language tag
      #   (conservative BCP 47 section 2.2.9 reading)
      def well_formed_language?(value)
        return false if value.empty?

        subtags = value.split("-", -1)
        primary = subtags.shift
        return false if primary.empty? || primary.length > 8
        return false unless primary.match?(/\A[A-Za-z]+\z/)

        subtags.all? do |subtag|
          !subtag.empty? && subtag.length <= 8 &&
            subtag.match?(/\A[A-Za-z0-9]+\z/)
        end
      end

      # Removes `.` and `..` segments per RFC 3986 Section 5.2.4.
      #
      # @param path [String] the path component
      # @return [String] the dot-segment-free path
      def remove_dot_segments(path)
        input = path.dup
        output = +""
        until input.empty?
          if input.start_with?("../")
            input = input[3..]
          elsif input.start_with?("./")
            input = input[2..]
          elsif input.start_with?("/./")
            input = "/#{input[3..]}"
          elsif input == "/."
            input = "/"
          elsif input.start_with?("/../")
            input = "/#{input[4..]}"
            pop_last_segment(output)
          elsif input == "/.."
            input = "/"
            pop_last_segment(output)
          elsif DOT_SEGMENTS.include?(input)
            input = ""
          else
            start = input.start_with?("/") ? 1 : 0
            finish = input.index("/", start) || input.length
            output << input[0...finish]
            input = input[finish..]
          end
        end
        output
      end

      # Resolves `reference` against `base` per RFC 3986 Section 5.2 (the
      # basic algorithm; no syntax- or scheme-based normalization).
      #
      # @param base [String] the base IRI
      # @param reference [String] the reference to resolve
      # @return [String] the resolved IRI
      def resolve(base, reference)
        ref = split_reference(reference)
        base_ref = split_reference(base)

        if ref[:scheme]
          scheme = ref[:scheme]
          authority = ref[:authority]
          path = remove_dot_segments(ref[:path])
          query = ref[:query]
        elsif ref[:authority]
          scheme = base_ref[:scheme]
          authority = ref[:authority]
          path = remove_dot_segments(ref[:path])
          query = ref[:query]
        elsif ref[:path].empty?
          scheme = base_ref[:scheme]
          authority = base_ref[:authority]
          path = base_ref[:path]
          query = ref[:query] || base_ref[:query]
        else
          scheme = base_ref[:scheme]
          authority = base_ref[:authority]
          merged = merge_paths(base_ref, ref[:path])
          path = remove_dot_segments(merged)
          query = ref[:query]
        end

        out = +""
        out << scheme << ":" if scheme
        out << "//" << authority if authority
        out << path
        out << "?" << query if query
        out << "#" << ref[:fragment] if ref[:fragment]
        out
      end

      # Resolves a document-relative IRI reference against an optional
      # base; a missing base leaves a relative reference unchanged.
      #
      # @param base [String, nil] the base IRI
      # @param reference [String] the reference to resolve
      # @return [String] the resolved IRI
      def resolve_against(base, reference)
        base ? resolve(base, reference) : reference
      end

      # RFC 3986 Appendix B component split.
      def split_reference(value)
        rest = value
        scheme = nil
        colon = rest.index(":")
        if colon
          candidate = rest[0...colon]
          if candidate.match?(/\A[A-Za-z][A-Za-z0-9+.-]*\z/)
            scheme = candidate
            rest = rest[(colon + 1)..]
          end
        end
        authority = nil
        if rest.start_with?("//")
          after = rest[2..]
          finish = after.index(%r{[/?#]}) || after.length
          authority = after[0...finish]
          rest = after[finish..]
        end
        fragment = nil
        hash = rest.index("#")
        if hash
          fragment = rest[(hash + 1)..]
          rest = rest[0...hash]
        end
        query = nil
        question = rest.index("?")
        if question
          query = rest[(question + 1)..]
          rest = rest[0...question]
        end
        { scheme: scheme, authority: authority, path: rest,
          query: query, fragment: fragment }
      end
      private_class_method :split_reference

      def merge_paths(base_ref, reference_path)
        if reference_path.start_with?("/")
          reference_path
        elsif base_ref[:authority] && base_ref[:path].empty?
          "/#{reference_path}"
        else
          index = base_ref[:path].rindex("/")
          index ? "#{base_ref[:path][0..index]}#{reference_path}" : reference_path
        end
      end
      private_class_method :merge_paths

      def pop_last_segment(output)
        index = output.rindex("/")
        index ? output.slice!(index..) : output.clear
      end
      private_class_method :pop_last_segment

      def hex?(byte)
        (0x30..0x39).cover?(byte) || (0x41..0x46).cover?(byte) ||
          (0x61..0x66).cover?(byte)
      end
      private_class_method :hex?

      def iri_unicode?(char)
        code = char.ord
        return false if code < 0xA0

        !(0xFDD0..0xFDEF).cover?(code) && code != 0xFFFE && code != 0xFFFF
      end
      private_class_method :iri_unicode?
    end
  end
end
