# frozen_string_literal: true

module Canon
  module Redline
    # JSON Pointer (RFC 6901) helpers for structured change paths.
    #
    # Canon's JSON/YAML comparators report flattened paths such as
    # +"outer.inner"+ or +"[1]"+ (dot-separated keys, bracketed array
    # indices). Redline renders those as RFC 6901 JSON Pointers
    # (+"/outer/inner"+, +"/1"+) so every changed value is addressable and
    # keyed by its final pointer token.
    #
    # XML/HTML paths (XPath-like +"/root[0]/item[1]"+) are already
    # element-level and pass through untouched.
    module PointerPath
      PATH_DELIMITER = /[.\[\]]/

      module_function

      # Convert a flattened comparator path into an RFC 6901 JSON Pointer.
      #
      # @param path [String, nil] flattened path (e.g. "outer.inner", "[1]")
      # @return [String] JSON Pointer (e.g. "/outer/inner", "/1")
      def to_pointer(path)
        segments = segments_for(path)
        return "/" if segments.empty?

        "/#{segments.map { |segment| escape(segment) }.join('/')}"
      end

      # Escape one reference token per RFC 6901 (+~+ becomes +~0+,
      # +/+ becomes +~1+).
      #
      # @param segment [String] unescaped reference token
      # @return [String] escaped reference token
      def escape(segment)
        segment.to_s.gsub("~", "~0").gsub("/", "~1")
      end

      # The final reference token of a flattened path: the keyed member or
      # index the change applies to.
      #
      # @param path [String, nil] flattened path
      # @return [String, nil] final token, or nil when the path is empty
      def key_for(path)
        segments = segments_for(path)
        segments.last
      end

      # Split a flattened path into reference tokens.
      #
      # @param path [String, nil] flattened path
      # @return [Array<String>] reference tokens
      def segments_for(path)
        path.to_s.split(PATH_DELIMITER).reject(&:empty?)
      end
    end
  end
end
