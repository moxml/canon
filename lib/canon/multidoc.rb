# frozen_string_literal: true

module Canon
  # Multi-document stream canonicalization: YAML multi-document streams
  # (`---`-separated) and JSON Lines / NDJSON (moxml/canon#447, the Ruby
  # half of moxml/canon-rs#42).
  #
  # Neither stream is a new format: every document (or record) is
  # canonicalized by the existing single-document canonicalizer
  # ({Canon::Formatters::YamlFormatter} for YAML, {Canon::Json::JCS} for
  # JSON Lines), and the stream canonical form is the deterministic
  # framing of those canonical documents.
  #
  # == YAML multi-document streams
  #
  # {Canon::Multidoc::Yaml} — document boundaries follow the moxml YAML
  # face's stream parser (`Moxml::YAML.parse_stream`):
  #
  # * a document-less stream (empty, whitespace-only, or comments only)
  #   yields zero documents and the empty canonical stream (`""`);
  # * a bare `---` (or `...`-terminated empty document) is one null
  #   document (`--- \n`);
  # * a trailing `---` opens one more null document;
  # * every document is canonicalized with the single-document YAML
  #   canonicalizer (key sort + engine dump bytes), whose output already
  #   starts with `---` and ends with `\n`.
  #
  # The canonical stream is the concatenation of the per-document
  # canonical forms, so a one-document stream is byte-identical to
  # `Canon.format_yaml(input)` and its digest equals
  # `Canon.digest_yaml(input)`. The canonical digest is the SHA-256 hex
  # of the canonical stream bytes; the per-document digests are the
  # SHA-256 hex of each document's canonical form in stream order;
  # equivalence is document-count-aware (same document count and same
  # canonical form per document). Document-end markers (`...`) are input
  # syntax only and never appear in the canonical stream.
  #
  # == JSON Lines (NDJSON)
  #
  # {Canon::Multidoc::Jsonl} — one RFC 8259 JSON record per line,
  # canonicalized with RFC 8785 JCS:
  #
  # * lines are separated by `\n`; a `\r\n` line ending is accepted and
  #   normalized to `\n`; a trailing `\n` terminates the last record (it
  #   does not open an empty record); a blank or whitespace-only line is
  #   refused with {Canon::JsonlParseError} carrying the 1-based line;
  # * the canonical form is one canonical JSON value per line, each
  #   terminated with `\n` (`""` for zero records);
  # * the canonical digest is the SHA-256 hex of the canonical records
  #   joined by `\n` WITHOUT the final terminator — so a one-record
  #   stream's digest equals the SHA-256 of the single-document JCS
  #   form, and the digest is independent of a trailing newline; zero
  #   records hash the empty input;
  # * {Canon::Multidoc::Jsonl.digests} returns the per-record SHA-256
  #   hex digests (of each canonical JSON record, no newline) in
  #   canonical order;
  # * order-sensitive by default; `sorted: true` selects the sorted-set
  #   dataset mode (canonical records sorted bytewise before emission,
  #   hashing and comparison; duplicate records are preserved — a sorted
  #   multiset);
  # * {Canon::Multidoc::Jsonl.canonicalize_io} and
  #   {Canon::Multidoc::Jsonl.digest_io} read one record at a time:
  #   order-sensitive mode is bounded by the longest record; sorted mode
  #   buffers all canonical records to sort them.
  #
  # == Hazard limits
  #
  # * A YAML stream with more than {MAX_DOCUMENTS} (1,000,000) documents
  #   is refused with {Canon::SizeLimitExceededError} (`limit_type:
  #   :multidoc_documents`).
  # * A JSON Lines stream with more than {MAX_RECORDS} (1,000,000)
  #   records is refused with `limit_type: :jsonl_lines`.
  # * The streaming JSON Lines reader refuses a record longer than
  #   {MAX_RECORD_BYTES} (64 MiB) with `limit_type: :jsonl_record_bytes`.
  module Multidoc
    # Default digest algorithm for the canonical digest lanes.
    DEFAULT_ALGORITHM = "sha256"

    # Maximum number of documents accepted in one YAML multi-document
    # stream (`SizeLimitExceededError` limit_type `:multidoc_documents`).
    MAX_DOCUMENTS = 1_000_000

    # Maximum number of records accepted in one JSON Lines stream
    # (`:jsonl_lines`).
    MAX_RECORDS = 1_000_000

    # Maximum byte length of one JSON Lines record accepted by the
    # streaming reader (`:jsonl_record_bytes`).
    MAX_RECORD_BYTES = 64 * 1024 * 1024

    autoload :Jsonl, "canon/multidoc/jsonl"
    autoload :Yaml, "canon/multidoc/yaml"
  end
end
