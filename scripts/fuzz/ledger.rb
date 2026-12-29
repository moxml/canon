# frozen_string_literal: true

module CanonFuzz
  # Known divergences the differential fuzz harness must not fail on.
  # Every entry is keyed by property (property/format) and matched by a
  # generator feature tag; the disposition names the existing ledger or
  # documented contract that owns the family. Anything not listed here
  # is a live failure — never silently skip a divergence.
  module Ledger
    ENTRIES = {
      "engine_lane" => {
        whitespace_only_text:
          "known engine gap family: the default moxml/leptris lane drops " \
          "whitespace-only text nodes under noblanks while the " \
          "Nokogiri/libxml2 fallback keeps whitespace-only leaf content " \
          "(same family as the corpus ledger's leptris#2511 entry in " \
          "spec/fixtures/corpora/xml-conformance/canon-findings.yml). " \
          "The default (moxml) lane is canon's product; ledgered.",
        pi_whitespace:
          "PI payload whitespace: the moxml/leptris serializer keeps the " \
          "raw leading runs of a processing-instruction payload while " \
          "the Nokogiri/libxml2 fallback normalizes them (the same " \
          "payload-whitespace family the digest ledger records as " \
          "c14n/example-1 in spec/canon/digest_stream_parity_spec.rb).",
        entity_reference:
          "entity-marker preprocessing (moxml/canon#428, the same family " \
          "documented in spec/canon/digest_stream_parity_spec.rb): a DTD " \
          "internal subset routes the moxml parse through entity markers " \
          "and the pretty printer leaves character references " \
          "double-escaped (&amp;#13;/&amp;#32;) where libxml2 decodes " \
          "them. Ledgered on the default moxml lane.",
        cr_text_ref:
          "moxml/leptris pretty-printer serializer emits a literal CR for " \
          "a &#13; character reference in text when the element also " \
          "carries attributes; Nokogiri/libxml2 keeps &#13;. Plain " \
          "(attribute-free) elements and attribute-free documents agree.",
        adjacent_cdata:
          "moxml/leptris preserves adjacent CDATA sections while " \
          "Nokogiri/libxml2 merges them into one (<![CDATA[a]]>" \
          "<![CDATA[b]]> becomes <![CDATA[ab]]>). Serialization shape " \
          "difference, not a parse-tree difference.",
      },
      "formatter_idempotency/xml" => {
        cr_text_ref:
          "the moxml/leptris serializer emits a literal CR in text for " \
          "an &#13; character reference when the element also carries " \
          "attributes, so the pretty canonical form is not a fixed " \
          "point: the reparse normalizes CR to LF and the second pass " \
          "answers a newline. Same upstream serializer gap as the " \
          "engine_lane cr_text_ref entry; ledgered.",
      },
      "formatter_idempotency/html" => {
        head_comment:
          "upstream moxml/leptris HTML parse: a comment in <head> " \
          "immediately after <title> plus the serializer-inserted newline " \
          "reparses outside </html>, so the second canonicalization pass " \
          "moves it. Repro: moxml Context#parse_html(" \
          "\"<html><head><title>t</title>\\n<!--c--></head>" \
          "<body><p>x</p></body></html>\") emits the comment after " \
          "</html>. Ledgered pending upstream; canon's HTML canonicalizer " \
          "is unchanged.",
      },
      "streaming_digest/xml" => {
        entity_reference:
          "documented in spec/canon/digest_stream_parity_spec.rb " \
          "(moxml/canon#428): in-memory C14N entity-marker preprocessing " \
          "vs the streaming SAX lane's entity expansion.",
        attribute_charref_whitespace:
          "documented in lib/canon/digest/c14n_stream.rb: the SAX seam " \
          "cannot tell literal attribute whitespace from " \
          "character-reference whitespace, so the streaming writer " \
          "normalizes both while in-memory C14N 1.1 preserves the " \
          "&#10;/&#9;/&#13; references.",
        pi_whitespace:
          "documented in spec/canon/digest_stream_parity_spec.rb " \
          "(c14n/example-1): in-memory C14N keeps raw PI payload spacing; " \
          "the SAX event carries it normalized.",
        cdata_whitespace_only:
          "native C14N 1.1 lane (leptris) retains whitespace-only CDATA " \
          "content while canon's Ruby C14N processor and the streaming " \
          "SAX writer drop whitespace-only character data (see the CDATA " \
          "note in lib/canon/digest/c14n_stream.rb and " \
          "spec/canon/digest_streaming_spec.rb); the divergence exists " \
          "only on the native default lane. Ledgered.",
      },
      "determinism/xml" => {
        entity_reference:
          "moxml/canon#428: moxml's per-document randomized entity-marker " \
          "key (the GHSA-rxc2-66gj-vrmx follow-up) leaks into the native " \
          "C14N bytes whenever a DTD entity reference is present, so the " \
          "in-memory canonical form (and Canon::Digest) differs call to " \
          "call. Same canon#428 family already ledgered for streaming " \
          "digest parity; ledgered until the entity-marker lane is " \
          "fixed upstream.",
      },
      "streaming_digest/json" => {
        tiny_fraction:
          "documented in spec/canon/digest_stream_parity_spec.rb " \
          "(y_number_double_close_to_zero.json, leptris/yeptris#1962): " \
          "the in-memory strict engine parses the 78-digit fraction as " \
          "0.0 while the streaming lane's Float reads -1e-78.",
        decimal_float:
          "in-memory yeptris formats some non-integer doubles with a " \
          "longer round-trip spelling than Ruby Float#to_s, which the " \
          "streaming JsonStream writer uses: e.g. 482.868347 formats as " \
          "482.86834700000003 in memory and 482.868347 in the stream. " \
          "Same double, different canonical bytes; ledgered.",
      },
    }.freeze

    module_function

    # Returns [feature, disposition] for the first feature matching a
    # ledgered family of the property, or nil.
    def lookup(property_key, features)
      entries = ENTRIES[property_key]
      return nil if entries.nil?

      features.each do |feature|
        disposition = entries[feature]
        return [feature, disposition] if disposition
      end
      nil
    end
  end
end
