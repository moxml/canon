# frozen_string_literal: true

module Canon
  module Cborld
    # Registry of the CBOR-LD codecs implemented by canon, keyed by the
    # specification's codec identifiers (`url`, `xsd-date`,
    # `xsd-date-time`, `multibase`), plus the Context Codec helpers.
    module Codecs
      autoload :Context, "canon/cborld/codecs/context"
      autoload :Multibase, "canon/cborld/codecs/multibase"
      autoload :Url, "canon/cborld/codecs/url"
      autoload :XsdDate, "canon/cborld/codecs/xsd_date"
      autoload :XsdDateTime, "canon/cborld/codecs/xsd_date_time"

      # Codec identifier => constant name under {Codecs}.
      IDENTIFIERS = {
        "url" => :Url,
        "xsd-date" => :XsdDate,
        "xsd-date-time" => :XsdDateTime,
        "multibase" => :Multibase,
      }.freeze

      module_function

      # @param identifier [String] the processing-model codec identifier
      # @return [Module, nil] the codec implementation, or nil when the
      #   identifier is not implemented
      def fetch(identifier)
        name = IDENTIFIERS[identifier]
        name ? const_get(name) : nil
      end
    end
  end
end
