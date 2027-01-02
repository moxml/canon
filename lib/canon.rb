# frozen_string_literal: true

require "canon/version"
require "canon/errors"
require "canon/limits"
require "canon/ractor_support"

# The autoloads are declared before the requires below because
# Canon::Config resolves Canon::ColorDetector while it loads, and a
# non-main Ractor cannot autoload on Ruby 3.3.
module Canon
  autoload :AgentPayload, "canon/agent_payload"
  autoload :Cache, "canon/cache"
  autoload :Cbor, "canon/cbor"
  autoload :Cborld, "canon/cborld"
  autoload :Cli, "canon/cli"
  autoload :ColorDetector, "canon/color_detector"
  autoload :Cose, "canon/cose"
  autoload :DataIntegrity, "canon/data_integrity"
  autoload :DiffFormatter, "canon/diff_formatter"
  autoload :Digest, "canon/digest"
  autoload :Explain, "canon/explain"
  autoload :FileTree, "canon/file_tree"
  autoload :Json, "canon/json"
  autoload :Jsonld, "canon/jsonld"
  autoload :Merge, "canon/merge"
  autoload :Multidoc, "canon/multidoc"
  autoload :Native, "canon/native"
  autoload :Package, "canon/package"
  autoload :PackageError, "canon/package/errors"
  autoload :Patch, "canon/patch"
  autoload :Pdf, "canon/pdf"
  autoload :Policy, "canon/policy"
  autoload :Profiles, "canon/profiles"
  autoload :Rdfc, "canon/rdfc"
  autoload :Redline, "canon/redline"
  autoload :Schema, "canon/schema"
  autoload :Server, "canon/server"
  autoload :Toml, "canon/toml"
  autoload :Xmldsig, "canon/xmldsig"

  SUPPORTED_FORMATS = %i[xml yaml json html html4 html5 string].freeze

  # Format content based on the specified format type
  # @param content [String] The content to format
  # @param format [Symbol] The format type (:xml, :yaml, :json)
  # @return [String] The formatted content
  def self.format(content, format = :xml)
    get_formatter(format).format(content)
  end

  # Parse content based on the specified format type
  # @param content [String] The content to parse
  # @param format [Symbol] The format type (:xml, :yaml, :json)
  # @return [Object] The parsed content
  def self.parse(content, format = :xml)
    get_formatter(format).parse(content)
  end

  # rubocop:disable-next Metrics/MethodLength
  def self.get_formatter(format)
    case format.to_sym
    when :xml
      Formatters::XmlFormatter
    when :yaml
      Formatters::YamlFormatter
    when :json
      Formatters::JsonFormatter
    when :html
      Formatters::HtmlFormatter
    when :html4
      Formatters::Html4Formatter
    when :html5
      Formatters::Html5Formatter
    else
      raise Error, "Unsupported format: #{format}"
    end
  end

  # The format shorthands: parse_{format}, format_{format} and
  # digest_{format} for every formatter-backed format in
  # SUPPORTED_FORMATS (+:string+ is comparison-only and has none).
  #
  # These are plain +def+s, not methods generated from a block: Ruby
  # refuses to call a Proc-defined method outside the Ractor that defined
  # it, so generating the family from a block made the whole shorthand API
  # raise "defined with an un-shareable Proc in a different Ractor" inside
  # a worker (moxml/canon#365). The format list is small and closed, so
  # the methods are spelled out; SUPPORTED_FORMATS names the list and
  # {get_formatter} resolves it.
  def self.parse_xml(content)
    parse(content, :xml)
  end

  def self.parse_yaml(content)
    parse(content, :yaml)
  end

  def self.parse_json(content)
    parse(content, :json)
  end

  def self.parse_html(content)
    parse(content, :html)
  end

  def self.parse_html4(content)
    parse(content, :html4)
  end

  def self.parse_html5(content)
    parse(content, :html5)
  end

  def self.format_xml(content)
    format(content, :xml)
  end

  def self.format_yaml(content)
    format(content, :yaml)
  end

  def self.format_json(content)
    format(content, :json)
  end

  def self.format_html(content)
    format(content, :html)
  end

  def self.format_html4(content)
    format(content, :html4)
  end

  def self.format_html5(content)
    format(content, :html5)
  end

  def self.digest_xml(content, algorithm: Canon::Digest::DEFAULT_ALGORITHM)
    digest(content, :xml, algorithm: algorithm)
  end

  def self.digest_yaml(content, algorithm: Canon::Digest::DEFAULT_ALGORITHM)
    digest(content, :yaml, algorithm: algorithm)
  end

  def self.digest_json(content, algorithm: Canon::Digest::DEFAULT_ALGORITHM)
    digest(content, :json, algorithm: algorithm)
  end

  def self.digest_html(content, algorithm: Canon::Digest::DEFAULT_ALGORITHM)
    digest(content, :html, algorithm: algorithm)
  end

  def self.digest_html4(content, algorithm: Canon::Digest::DEFAULT_ALGORITHM)
    digest(content, :html4, algorithm: algorithm)
  end

  def self.digest_html5(content, algorithm: Canon::Digest::DEFAULT_ALGORITHM)
    digest(content, :html5, algorithm: algorithm)
  end

  # The canonical digest of a document (W5.3): the hash of its
  # canonical form. See Canon::Digest for the stability contract.
  def self.digest(content, format = :xml, algorithm: Canon::Digest::DEFAULT_ALGORITHM)
    Canon::Digest.digest(content, format, algorithm: algorithm)
  end

  # Stream the canonical form of io into out. See
  # Canon::Digest.canonicalize_io for the streaming lanes and their
  # byte-identity contract.
  def self.canonicalize_io(io, out, format: :xml,
                           chunk: Canon::Digest::DEFAULT_CHUNK_SIZE,
                           xml_profile: :c14n10_stream, native: :auto)
    Canon::Digest.canonicalize_io(io, out, format: format, chunk: chunk,
                                           xml_profile: xml_profile,
                                           native: native)
  end

  # Whether two document sources have the same canonical digest,
  # computed in constant memory. See Canon::Digest.equivalent_io?.
  def self.equivalent_io?(io1, io2, format: :xml,
                          algorithm: Canon::Digest::DEFAULT_ALGORITHM,
                          chunk: Canon::Digest::DEFAULT_CHUNK_SIZE,
                          xml_profile: :c14n10_stream, native: :auto)
    Canon::Digest.equivalent_io?(io1, io2, format: format,
                                           algorithm: algorithm,
                                           chunk: chunk,
                                           xml_profile: xml_profile,
                                           native: native)
  end

  # The deterministic digest of a directory tree. See
  # Canon::Digest.digest_tree and Canon::Digest::Tree.
  def self.digest_tree(path, format: :auto,
                       algorithm: Canon::Digest::DEFAULT_ALGORITHM,
                       ignore: [], manifest: false,
                       chunk: Canon::Digest::DEFAULT_CHUNK_SIZE,
                       xml_profile: :c14n10_stream)
    Canon::Digest.digest_tree(path, format: format, algorithm: algorithm,
                                    ignore: ignore, manifest: manifest,
                                    chunk: chunk, xml_profile: xml_profile)
  end

  # The standard patch taking one JSON/YAML document to another: an
  # RFC 6902 JSON Patch over the canonical data model (canon#410). See
  # Canon::Patch for the round-trip guarantee.
  def self.patch(from, to, format: :json)
    Canon::Patch.generate(from, to, format: format)
  end

  # Apply a patch document and return the canonical form of the result.
  def self.apply_patch(document, patch, format: :json)
    Canon::Patch.apply(document, patch, format: format)
  end

  # Apply an RFC 7396 JSON Merge Patch and return the canonical form of
  # the result.
  def self.merge_patch(document, patch, format: :json)
    Canon::Patch.merge_patch(document, patch, format: format)
  end

  # Structurally merge two divergent edits of a base JSON, YAML, XML or
  # HTML document (moxml/canon#442, moxml/canon#478). See Canon::Merge
  # for the semantics and the conflict shape.
  def self.merge(base, ours, theirs, format: nil, conflict_style: :report,
                 native: :auto, identity_attribute: nil, **options)
    options = { format: format, conflict_style: conflict_style,
                native: native, identity_attribute: identity_attribute }
      .merge(options)
    Canon::Merge.merge(base, ours, theirs, **options)
  end

  # Natural-language change explanations derived strictly from canon's
  # deterministic diff (moxml/canon#485). Offline by default; see
  # Canon::Explain for the summary shape and the opt-in provider contract.
  def self.explain(first, second = nil, **options)
    Explain.explain(first, second, **options)
  end

  # The deterministic structured change summary for two documents (or a
  # diff result). See Canon::Explain.summary.
  def self.explain_summary(first, second = nil, **options)
    Explain.summary(first, second, **options)
  end

  # The deterministic CBOR face (RFC 8949 Section 4.2.1, moxml/canon#445):
  # the canonical bytes of a CBOR document. Inputs and outputs are
  # Strings of bytes. See Canon::Cbor for the rules and limits.
  def self.cbor_canonical_form(bytes)
    Cbor.canonical_form(bytes)
  end

  # The lowercase hex digest of the deterministic CBOR encoding of
  # +bytes+ (SHA-256 by default; any OpenSSL digest name is accepted).
  def self.cbor_canonical_digest(bytes, algorithm: Canon::Cbor::DEFAULT_ALGORITHM)
    Cbor.canonical_digest(bytes, algorithm: algorithm)
  end

  # Whether two CBOR documents share one canonical form (data-model
  # equivalence).
  def self.cbor_equivalent?(first, second)
    Cbor.equivalent?(first, second)
  end

  # Structured data-model diff of two CBOR documents. See
  # Canon::Cbor::DiffResult and Canon::Cbor::Difference.
  def self.cbor_diff(first, second)
    Cbor.diff(first, second)
  end

  # The RDFC-1.0 canonical N-Quads form of an N-Quads document
  # (moxml/canon#446): deterministic blank node relabeling (`_:c14n0`,
  # `_:c14n1`, ...), statements in code point order, canonical escaping.
  # See Canon::Rdfc for the algorithm, hazard limits and the issued
  # identifiers map.
  def self.rdfc_canonicalize(content, max_deep_iterations: nil)
    Rdfc.canonicalize(content, max_deep_iterations: max_deep_iterations)
  end

  # The lowercase SHA-256 hex digest of the RDFC-1.0 canonical N-Quads
  # form of an N-Quads document. SHA-256 is RDFC-1.0's hash algorithm;
  # other algorithms are refused.
  def self.rdfc_canonical_digest(content, algorithm: Rdfc::DEFAULT_ALGORITHM)
    Rdfc.canonical_digest(content, algorithm: algorithm)
  end

  # Whether two N-Quads documents describe equivalent RDF datasets:
  # identical canonical N-Quads forms (isomorphic up to blank node
  # relabeling).
  def self.rdfc_equivalent?(first, second)
    Rdfc.equivalent?(first, second)
  end

  # Structured statement-level diff of two N-Quads documents over their
  # canonical N-Quads forms. See Canon::Rdfc::DiffResult.
  def self.rdfc_diff(first, second)
    Rdfc.diff(first, second)
  end

  # The XMLDSig Reference octet stream (moxml/canon#448): dereference
  # +uri+ against +xml+, apply +transforms+, and canonicalize. See
  # Canon::Xmldsig.reference_octets for the transform descriptions.
  def self.xmldsig_reference_octets(xml, uri: "", transforms: [],
                                    signature_id: nil)
    Xmldsig.reference_octets(xml, uri: uri, transforms: transforms,
                                  signature_id: signature_id)
  end

  # The digest of Canon::Xmldsig.reference_octets: +digest_algorithm+
  # is a hash name or XMLDSig DigestMethod URI, +encoding+ :hex
  # (default), :base64 (ds:DigestValue) or :binary.
  def self.xmldsig_reference_digest(xml, uri: "", transforms: [],
                                    digest_algorithm: Xmldsig::DEFAULT_DIGEST_ALGORITHM,
                                    signature_id: nil, encoding: :hex)
    Xmldsig.reference_digest(xml, uri: uri, transforms: transforms,
                                  digest_algorithm: digest_algorithm,
                                  signature_id: signature_id,
                                  encoding: encoding)
  end

  # Whether the Reference digest matches the base64 ds:DigestValue
  # text +digest_value+.
  def self.xmldsig_reference_matches?(xml, digest_value:, uri: "",
                                      transforms: [],
                                      digest_algorithm: Xmldsig::DEFAULT_DIGEST_ALGORITHM,
                                      signature_id: nil)
    Xmldsig.reference_matches?(xml, digest_value: digest_value, uri: uri,
                                    transforms: transforms,
                                    digest_algorithm: digest_algorithm,
                                    signature_id: signature_id)
  end

  # The canonicalized ds:SignedInfo signing input. See
  # Canon::Xmldsig.signed_info_octets.
  def self.xmldsig_signed_info_octets(xml, signature_id: nil)
    Xmldsig.signed_info_octets(xml, signature_id: signature_id)
  end

  # The digest of the canonicalized ds:SignedInfo signing input. See
  # Canon::Xmldsig.signed_info_digest.
  def self.xmldsig_signed_info_digest(xml,
                                      digest_algorithm: Xmldsig::DEFAULT_DIGEST_ALGORITHM,
                                      signature_id: nil, encoding: :hex)
    Xmldsig.signed_info_digest(xml, digest_algorithm: digest_algorithm,
                                    signature_id: signature_id,
                                    encoding: encoding)
  end

  # The RFC 7515 JWS signing input over the JCS-canonicalized header.
  # See Canon::Xmldsig.jcs_signing_input.
  def self.jcs_signing_input(header, payload)
    Xmldsig.jcs_signing_input(header, payload)
  end

  # The RFC 7638 JWK thumbprint (SHA-256 by default). See
  # Canon::Xmldsig.jwk_thumbprint.
  def self.jwk_thumbprint(jwk_hash, digest: Xmldsig::DEFAULT_DIGEST_ALGORITHM)
    Xmldsig.jwk_thumbprint(jwk_hash, digest: digest)
  end

  # The deterministic canonical digest of a document package
  # (moxml/canon#457): OOXML, ODF and EPUB ZIP containers. The digest
  # covers every part's canonical form (XML via C14N 1.1, (X)HTML via
  # the HTML canonical form, everything else raw) and ignores ZIP
  # entry order, timestamps and compression. Pass `manifest: true` for
  # the structured `{ digest:, algorithm:, format:, subtype:, parts: }`
  # manifest. See Canon::Package for the full contract and limits.
  def self.package_digest(input,
                          algorithm: Canon::Package::DEFAULT_ALGORITHM,
                          ignore: [], manifest: false, **limits)
    Canon::Package.digest(input, algorithm: algorithm, ignore: ignore,
                                 manifest: manifest, **limits)
  end

  # Whether two document packages share one canonical digest. See
  # Canon::Package.equivalent?.
  def self.package_equivalent?(first, second,
                               algorithm: Canon::Package::DEFAULT_ALGORITHM,
                               ignore: [], **limits)
    Canon::Package.equivalent?(first, second, algorithm: algorithm,
                                              ignore: ignore, **limits)
  end

  # Semantic part comparison of two document packages: added, removed
  # and changed parts, with a structured Canon::Comparison result for
  # changed XML/(X)HTML parts. See Canon::Package.diff and
  # Canon::Package::DiffResult.
  def self.package_diff(first, second,
                        algorithm: Canon::Package::DEFAULT_ALGORITHM,
                        ignore: [], semantic: true, **limits)
    Canon::Package.diff(first, second, algorithm: algorithm,
                                       ignore: ignore,
                                       semantic: semantic, **limits)
  end

  # The RDFC-1.0 canonical N-Quads form of a JSON-LD document's RDF
  # dataset (moxml/canon#486): JSON-LD 1.1 expansion to RDF followed by
  # RDFC-1.0 canonicalization. See Canon::Jsonld for the supported
  # surface, the offline context loader and the hazard limits.
  def self.jsonld_canonical_rdf(content, **options)
    Jsonld.canonical_rdf(content, **options)
  end

  # The lowercase SHA-256 hex digest of the canonical N-Quads form of a
  # JSON-LD document's RDF dataset.
  def self.jsonld_canonical_digest(content, **options)
    Jsonld.canonical_digest(content, **options)
  end

  # Whether two JSON-LD documents describe equivalent RDF datasets:
  # identical canonical N-Quads forms.
  def self.jsonld_equivalent?(first, second, **options)
    Jsonld.equivalent?(first, second, **options)
  end

  # The canonical TOML form of a TOML 1.1 document (moxml/canon#444):
  # key-sorted tables and arrays of tables, canonical scalars,
  # normalized table/inline-table surface forms. See Canon::Toml for the
  # rules and hazard limits.
  def self.toml_canonical_form(content)
    Toml.canonical_form(content)
  end

  # The lowercase hex digest of the canonical TOML form of +content+
  # (SHA-256 by default; any OpenSSL digest name is accepted).
  def self.toml_canonical_digest(content, algorithm: Canon::Toml::DEFAULT_ALGORITHM)
    Toml.canonical_digest(content, algorithm: algorithm)
  end

  # Whether two TOML documents share one canonical form (data-model
  # equivalence across surface forms).
  def self.toml_equivalent?(first, second)
    Toml.equivalent?(first, second)
  end

  # Structured data-model diff of two TOML documents. See
  # Canon::Toml::DiffResult and Canon::Toml::Difference.
  def self.toml_diff(first, second, strict_key_order: false)
    Toml.diff(first, second, strict_key_order: strict_key_order)
  end

  # The canonical form of a YAML multi-document stream
  # (moxml/canon#447): the concatenation of every document's
  # single-document canonical form. A document-less stream is ""; a
  # one-document stream is byte-identical to `Canon.format_yaml`.
  # See Canon::Multidoc::Yaml for the document-boundary rules and the
  # document-count hazard limit.
  def self.yaml_multidoc_canonical_form(content,
                                        max_documents: Multidoc::MAX_DOCUMENTS)
    Multidoc::Yaml.canonical_form(content, max_documents: max_documents)
  end

  # The lowercase hex digest of the canonical YAML multi-document stream
  # (SHA-256 by default; any OpenSSL digest name is accepted).
  def self.yaml_multidoc_canonical_digest(
    content,
    algorithm: Multidoc::DEFAULT_ALGORITHM,
    max_documents: Multidoc::MAX_DOCUMENTS
  )
    Multidoc::Yaml.canonical_digest(content, algorithm: algorithm,
                                             max_documents: max_documents)
  end

  # The per-document hex digests of a YAML multi-document stream, in
  # stream order. For a one-document stream the single element equals
  # Canon.yaml_multidoc_canonical_digest.
  def self.yaml_multidoc_digests(content,
                                 algorithm: Multidoc::DEFAULT_ALGORITHM,
                                 max_documents: Multidoc::MAX_DOCUMENTS)
    Multidoc::Yaml.digests(content, algorithm: algorithm,
                                    max_documents: max_documents)
  end

  # Whether two YAML multi-document streams are equivalent:
  # document-count-aware — same document count and same canonical form
  # per document.
  def self.yaml_multidoc_equivalent?(first, second,
                                     max_documents: Multidoc::MAX_DOCUMENTS)
    Multidoc::Yaml.equivalent?(first, second, max_documents: max_documents)
  end

  # The canonical form of a JSON Lines / NDJSON stream (moxml/canon#447):
  # one RFC 8785 JCS record per line, each terminated with "\n". Pass
  # `sorted: true` for the sorted-set dataset mode (a sorted multiset).
  # See Canon::Multidoc::Jsonl for the framing, digest rule and hazard
  # limits.
  def self.jsonl_canonical_form(content, sorted: false,
                                max_records: Multidoc::MAX_RECORDS)
    Multidoc::Jsonl.canonical_form(content, sorted: sorted,
                                            max_records: max_records)
  end

  # The lowercase hex digest of the canonical JSON Lines stream: the
  # canonical records joined by "\n" without the final terminator (so a
  # one-record digest equals the single-document JCS digest).
  def self.jsonl_canonical_digest(content, sorted: false,
                                  algorithm: Multidoc::DEFAULT_ALGORITHM,
                                  max_records: Multidoc::MAX_RECORDS)
    Multidoc::Jsonl.canonical_digest(
      content, sorted: sorted, algorithm: algorithm,
               max_records: max_records
    )
  end

  # The per-record hex digests of a JSON Lines stream, in canonical order.
  def self.jsonl_digests(content, sorted: false,
                         algorithm: Multidoc::DEFAULT_ALGORITHM,
                         max_records: Multidoc::MAX_RECORDS)
    Multidoc::Jsonl.digests(content, sorted: sorted, algorithm: algorithm,
                                     max_records: max_records)
  end

  # Whether two JSON Lines streams are equivalent: the same canonical
  # records (order-sensitive by default; as a sorted multiset with
  # `sorted: true`).
  def self.jsonl_equivalent?(first, second, sorted: false,
                             max_records: Multidoc::MAX_RECORDS)
    Multidoc::Jsonl.equivalent?(
      first, second,
      sorted: sorted, max_records: max_records
    )
  end

  # Stream JSON Lines from io to out, writing the canonical form. out is
  # any object that accepts `<<` with a String (IO, StringIO, String).
  # Order-sensitive mode reads one record at a time.
  def self.jsonl_canonicalize_io(io, out, sorted: false,
                                 chunk: Multidoc::Jsonl::DEFAULT_CHUNK_SIZE,
                                 max_records: Multidoc::MAX_RECORDS,
                                 max_record_bytes: Multidoc::MAX_RECORD_BYTES)
    Multidoc::Jsonl.canonicalize_io(io, out, sorted: sorted, chunk: chunk,
                                             max_records: max_records,
                                             max_record_bytes: max_record_bytes)
  end

  # Stream JSON Lines from io and return the canonical digest.
  def self.jsonl_digest_io(io, sorted: false,
                           algorithm: Multidoc::DEFAULT_ALGORITHM,
                           chunk: Multidoc::Jsonl::DEFAULT_CHUNK_SIZE,
                           max_records: Multidoc::MAX_RECORDS,
                           max_record_bytes: Multidoc::MAX_RECORD_BYTES)
    Multidoc::Jsonl.digest_io(io, sorted: sorted, algorithm: algorithm,
                                  chunk: chunk, max_records: max_records,
                                  max_record_bytes: max_record_bytes)
  end
end

# Nokogiri is optional: loaded lazily by Canon::NokogiriLoader only for
# HTML support and the raw CANON_XML_BACKEND=nokogiri engine. XML runs on
# moxml's resolved adapter (leptris), which ships native gems for every
# platform nokogiri does not.
require "canon/nokogiri_loader"
require "canon/xml_backend"
require "canon/xml_parsing"
require "canon/yaml_backend"
require "canon/yaml_parsing"
require "canon/json_parsing"
# moxml's format faces load their engine gems lazily on the first face
# call. Ruby < 3.4 cannot require or autoload from a worker Ractor, so
# warm the engines on the main Ractor at load time — the eager engine
# load canon had before the moxml faces — keeping worker Ractors
# working on those Rubies (moxml's {Moxml.preload_for_ractors!}
# contract). Ruby 3.4+ loads engines lazily in workers itself.
Moxml.preload_for_ractors! if Canon::RactorSupport.legacy_ractor_loading?
require "canon/config"
require "canon/data_model"
require "canon/xml"
require "canon/html"
require "canon/formatters"
require "canon/comparison"
require "canon/diff"
require "canon/tree_diff"
require "canon/validators"
require "canon/pretty_printer"
require "canon/options"
require "canon/commands"

require "canon/rspec_matchers" if defined?(RSpec.configure)
