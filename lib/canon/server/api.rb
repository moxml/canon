# frozen_string_literal: true

require "openssl"
require "yaml"

module Canon
  class Server
    # JSON-over-HTTP API of the `canon serve` service (moxml/canon#483).
    #
    # Routes (every request and response body is a JSON object; every
    # response carries `Content-Type: application/json`):
    #
    #   GET  /health          -> {status, service, version}
    #   POST /v1/canonicalize -> {format, mode, content}
    #   POST /v1/digest       -> {format, algorithm, digest}
    #   POST /v1/diff         -> {equivalent, format, algorithm, profile, differences}
    #   POST /v1/merge        -> {format, clean, merged, conflicts}
    #   POST /v1/patch        -> {format, operation, patch|document}
    #
    # Errors use `{"error": {"code": ..., "message": ...}}` with the HTTP
    # status naming the failure class (400 request/document validation,
    # 404 unknown route, 405 wrong method, 413 size limit, 415 media
    # type, 422 patch/merge failure, 500 internal error).
    class Api
      ROUTES = {
        "GET /health" => :health,
        "POST /v1/canonicalize" => :canonicalize,
        "POST /v1/digest" => :digest,
        "POST /v1/diff" => :diff,
        "POST /v1/merge" => :merge,
        "POST /v1/patch" => :patch,
      }.freeze

      ALLOWED_METHODS = ROUTES.keys.each_with_object({}) do |route, methods|
        method, path = route.split(" ", 2)
        (methods[path] ||= []) << method
      end.freeze

      CANONICALIZE_FORMATS = %w[xml json yaml html html4 html5].freeze
      DIGEST_FORMATS = CANONICALIZE_FORMATS
      DIFF_FORMATS = %w[xml html json yaml].freeze
      MERGE_FORMATS = %w[json yaml].freeze
      PATCH_FORMATS = %w[json yaml xml].freeze

      CANONICALIZE_MODES = %w[c14n pretty].freeze
      INDENT_TYPES = %w[space tab].freeze
      CONFLICT_STYLES = %w[report markers].freeze
      DIFF_ALGORITHMS = %w[dom semantic].freeze
      DIFF_PREPROCESSING = %w[none c14n normalize format].freeze

      CANONICALIZE_FIELDS = %w[content format mode indent indent_type
                               with_comments].freeze
      DIGEST_FIELDS = %w[content format algorithm].freeze
      DIFF_FIELDS = %w[left right format profile algorithm preprocessing].freeze
      MERGE_FIELDS = %w[base ours theirs format conflict_style marker_size].freeze
      PATCH_FIELDS = %w[from to document patch format].freeze

      # Every difference object in a `/v1/diff` response carries these keys.
      DIFFERENCE_FIELDS = %w[dimension reason path normative formatting
                             before after].freeze

      # Error codes the API layer produces (the wire layer's protocol
      # codes live in {Http::ERROR_CODES}).
      ERROR_CODES = %w[
        invalid_request invalid_json invalid_document not_found
        method_not_allowed unsupported_media_type payload_too_large
        patch_failed processing_error internal_error
      ].freeze

      INDENT_RANGE = (1..16)
      MARKER_SIZE_RANGE = (1..1000)

      # An API-level failure: the HTTP status to answer with, the JSON
      # error code, a human message and optional response headers.
      class Error < StandardError
        attr_reader :status, :code, :headers

        def initialize(status, code, message, headers: {})
          @status = status
          @code = code
          @headers = headers
          super(message)
        end
      end

      # Dispatch one parsed request to its handler and turn any failure
      # into the JSON error response.
      def call(request)
        allowed = ALLOWED_METHODS[request.path]
        if allowed.nil?
          raise Error.new(404, "not_found",
                          "No route for #{request.method} #{request.path}")
        end
        unless allowed.include?(request.method)
          raise Error.new(
            405, "method_not_allowed",
            "Method #{request.method} is not allowed for #{request.path}",
            headers: { "Allow" => allowed.join(", ") }
          )
        end

        dispatch(ROUTES["#{request.method} #{request.path}"], request)
      rescue Error => e
        error_response(e)
      rescue Canon::SizeLimitExceededError => e
        error_response(Error.new(413, "payload_too_large", e.message))
      rescue Canon::PatchError => e
        error_response(Error.new(422, "patch_failed", e.message))
      rescue Moxml::ParseError, Canon::ValidationError, Psych::SyntaxError => e
        error_response(Error.new(400, "invalid_document", e.message.to_s.strip))
      rescue ::Yeptris::JSON::ParseError => e
        error_response(Error.new(400, "invalid_json", e.message.to_s.strip))
      rescue Canon::Error => e
        error_response(Error.new(422, "processing_error", e.message.to_s.strip))
      rescue StandardError
        error_response(Error.new(500, "internal_error", "Internal server error"))
      end

      private

      def dispatch(handler, request)
        case handler
        when :health then health
        when :canonicalize then canonicalize(request)
        when :digest then digest(request)
        when :diff then diff(request)
        when :merge then merge(request)
        when :patch then patch(request)
        else
          raise Error.new(404, "not_found",
                          "No route for #{request.method} #{request.path}")
        end
      end

      def error_response(error)
        Http::Response.json(
          error.status,
          { "error" => { "code" => error.code, "message" => error.message } },
          error.headers,
        )
      end

      def health
        Http::Response.json(
          200,
          {
            "status" => "ok",
            "service" => "canon",
            "version" => Canon::VERSION,
          },
        )
      end

      # -- /v1/canonicalize -------------------------------------------------

      def canonicalize(request)
        body = json_body(request)
        reject_unknown_fields!(body, CANONICALIZE_FIELDS)
        content = require_string(body, "content")
        format = require_enum(body, "format", CANONICALIZE_FORMATS)
        mode = optional_enum(body, "mode", CANONICALIZE_MODES, "c14n")
        with_comments = optional_boolean(body, "with_comments", false)
        indent = optional_integer(body, "indent", 2, INDENT_RANGE)
        indent_type = optional_enum(body, "indent_type", INDENT_TYPES, "space")
        validate_canonicalize_options!(format, mode, with_comments)
        format_sym = format.to_sym
        validate_document!(content, format_sym)
        result = canonical_form(
          content, format_sym, mode,
          indent: indent, indent_type: indent_type,
          with_comments: with_comments
        )
        Http::Response.json(
          200,
          { "format" => format, "mode" => mode, "content" => result },
        )
      end

      def validate_canonicalize_options!(format, mode, with_comments)
        if mode == "pretty" && !%w[xml json yaml html].include?(format)
          raise Error.new(400, "invalid_request",
                          "Pretty mode is not supported for format '#{format}'")
        end
        return unless with_comments
        if format != "xml"
          raise Error.new(400, "invalid_request",
                          "Field 'with_comments' only applies to XML documents")
        end
        return if mode == "c14n"

        raise Error.new(400, "invalid_request",
                        "Field 'with_comments' only applies to c14n mode")
      end

      def canonical_form(content, format, mode, indent:, indent_type:,
                         with_comments:)
        if mode == "pretty"
          pretty_form(content, format, indent, indent_type)
        elsif format == :xml && with_comments
          Canon::Xml::C14n.canonicalize(content, with_comments: true)
        else
          Canon.format(content, format)
        end
      end

      def pretty_form(content, format, indent, indent_type)
        case format
        when :xml
          Canon::PrettyPrinter::Xml.new(indent: indent,
                                        indent_type: indent_type).format(content)
        when :json
          Canon::PrettyPrinter::Json.new(indent: indent,
                                         indent_type: indent_type).format(content)
        when :html
          Canon::PrettyPrinter::Html.new(indent: indent,
                                         indent_type: indent_type).format(content)
        else
          Canon.format(content, :yaml)
        end
      end

      # -- /v1/digest -------------------------------------------------------

      def digest(request)
        body = json_body(request)
        reject_unknown_fields!(body, DIGEST_FIELDS)
        content = require_string(body, "content")
        format = require_enum(body, "format", DIGEST_FORMATS)
        algorithm = digest_algorithm(body)
        format_sym = format.to_sym
        validate_document!(content, format_sym)
        value = Canon.digest(content, format_sym, algorithm: algorithm)
        Http::Response.json(
          200,
          { "format" => format, "algorithm" => algorithm, "digest" => value },
        )
      end

      def digest_algorithm(body)
        algorithm = optional_string(body, "algorithm",
                                    Canon::Digest::DEFAULT_ALGORITHM)
        begin
          OpenSSL::Digest.new(algorithm.to_s)
        rescue RuntimeError
          raise Error.new(400, "invalid_request",
                          "Unsupported digest algorithm '#{algorithm}'")
        end
        algorithm
      end

      # -- /v1/diff ---------------------------------------------------------

      def diff(request)
        body = json_body(request)
        reject_unknown_fields!(body, DIFF_FIELDS)
        left = require_string(body, "left")
        right = require_string(body, "right")
        format = require_enum(body, "format", DIFF_FORMATS)
        profile = optional_string(body, "profile")
        preprocessing = optional_enum(body, "preprocessing", DIFF_PREPROCESSING)
        algorithm = optional_enum(body, "algorithm", DIFF_ALGORITHMS, "dom")
        format_sym = format.to_sym
        validate_profile!(format_sym, profile) if profile
        validate_document!(left, format_sym)
        validate_document!(right, format_sym)
        result = compare(left, right, format_sym, profile, preprocessing,
                         algorithm)
        Http::Response.json(200,
                            diff_payload(result, format, algorithm, profile))
      end

      # Returns a Canon::Comparison::ComparisonResult (not a boolean), so
      # the predicate-method cop's trailing `equivalent?` heuristic misfires.
      def compare(left, right, format, profile, preprocessing, algorithm) # rubocop:disable Naming/PredicateMethod
        options = {
          verbose: true,
          format: format,
          diff_algorithm: algorithm.to_sym,
        }
        options[:match_profile] = profile.to_sym if profile
        options[:preprocessing] = preprocessing.to_sym if preprocessing
        Canon::Comparison.equivalent?(left, right, options)
      end

      def diff_payload(result, format, algorithm, profile)
        {
          "equivalent" => result.equivalent?,
          "format" => format,
          "algorithm" => algorithm,
          "profile" => profile,
          "differences" => result.differences.map do |item|
            difference_hash(item)
          end,
        }
      end

      def validate_profile!(format, profile)
        resolver = profile_resolver(format)
        allowed = resolver::MATCH_PROFILES.keys.map(&:to_s)
        return if allowed.include?(profile)

        raise Error.new(400, "invalid_request",
                        "Field 'profile' must be one of: #{allowed.join(', ')}")
      end

      def profile_resolver(format)
        case format
        when :json then Canon::Comparison::MatchOptions::Json
        when :yaml then Canon::Comparison::MatchOptions::Yaml
        else Canon::Comparison::MatchOptions::Xml
        end
      end

      def difference_hash(item)
        if item.is_a?(Canon::Diff::DiffNode)
          diff_node_hash(item)
        elsif item.is_a?(Hash)
          legacy_diff_hash(item)
        else
          empty_difference(item)
        end
      end

      def diff_node_hash(node)
        {
          "dimension" => node.dimension&.to_s,
          "reason" => node.reason,
          "path" => node.path,
          "normative" => node.normative?,
          "formatting" => node.formatting?,
          "before" => json_value(node.serialized_before),
          "after" => json_value(node.serialized_after),
        }
      end

      # JSON/YAML comparisons produce the library's hash difference shape
      # (`path`, `value1`, `value2`, `diff_code`).
      def legacy_diff_hash(diff)
        {
          "dimension" => nil,
          "reason" => Canon::Comparison.code_label(diff[:diff_code]),
          "path" => json_value(diff[:path]),
          "normative" => true,
          "formatting" => false,
          "before" => json_value(diff[:value1]),
          "after" => json_value(diff[:value2]),
        }
      end

      def empty_difference(item)
        {
          "dimension" => nil,
          "reason" => json_value(item).to_s,
          "path" => nil,
          "normative" => true,
          "formatting" => false,
          "before" => nil,
          "after" => nil,
        }
      end

      # -- /v1/merge --------------------------------------------------------

      def merge(request)
        body = json_body(request)
        reject_unknown_fields!(body, MERGE_FIELDS)
        base = require_string(body, "base")
        ours = require_string(body, "ours")
        theirs = require_string(body, "theirs")
        format = require_enum(body, "format", MERGE_FORMATS)
        style = optional_enum(body, "conflict_style", CONFLICT_STYLES, "report")
        marker_size = optional_integer(body, "marker_size",
                                       Canon::Merge::DEFAULT_MARKER_SIZE,
                                       MARKER_SIZE_RANGE)
        format_sym = format.to_sym
        validate_document!(base, format_sym)
        validate_document!(ours, format_sym)
        validate_document!(theirs, format_sym)
        result = Canon::Merge.merge(
          base, ours, theirs,
          format: format_sym, conflict_style: style.to_sym
        )
        Http::Response.json(
          200,
          {
            "format" => format,
            "clean" => result.clean?,
            "merged" => result.render(style.to_sym, marker_size: marker_size),
            "conflicts" => result.conflicts.map { |conflict| conflict_hash(conflict) },
          },
        )
      end

      def conflict_hash(conflict)
        {
          "path" => conflict[:path].to_s,
          "reason" => conflict[:reason].to_s,
          "base" => json_value(conflict[:base]),
          "ours" => json_value(conflict[:ours]),
          "theirs" => json_value(conflict[:theirs]),
        }
      end

      # -- /v1/patch --------------------------------------------------------

      def patch(request)
        body = json_body(request)
        reject_unknown_fields!(body, PATCH_FIELDS)
        format = require_enum(body, "format", PATCH_FORMATS)
        generate = body.key?("from") || body.key?("to")
        apply = body.key?("document") || body.key?("patch")
        if generate && apply
          raise Error.new(400, "invalid_request",
                          "Specify either from/to (generate) or document/patch (apply), not both")
        end
        unless generate || apply
          raise Error.new(400, "invalid_request",
                          "Missing fields: provide from/to (generate) or document/patch (apply)")
        end

        if generate
          patch_generate(body, format)
        else
          patch_apply(body, format)
        end
      end

      def patch_generate(body, format)
        from = require_string(body, "from")
        to = require_string(body, "to")
        format_sym = format.to_sym
        validate_document!(from, format_sym)
        validate_document!(to, format_sym)
        generated = Canon::Patch.generate(from, to, format: format_sym)
        Http::Response.json(
          200,
          { "format" => format, "operation" => "generate",
            "patch" => json_value(generated) },
        )
      end

      def patch_apply(body, format)
        document = require_string(body, "document")
        unless body.key?("patch")
          raise Error.new(400, "invalid_request", "Field 'patch' is required")
        end

        patch_input = body["patch"]
        format_sym = format.to_sym
        validate_patch_input!(patch_input, format_sym)
        validate_document!(document, format_sym)
        result = Canon::Patch.apply(document, patch_input, format: format_sym)
        Http::Response.json(
          200,
          { "format" => format, "operation" => "apply", "document" => result },
        )
      end

      def validate_patch_input!(patch_input, format)
        if format == :xml
          unless patch_input.is_a?(String)
            raise Error.new(400, "invalid_request",
                            "Field 'patch' must be an XML diff document (string)")
          end
          validate_xml!(patch_input)
        elsif [String, Array, Hash].none? { |type| patch_input.is_a?(type) }
          raise Error.new(400, "invalid_request",
                          "Field 'patch' must be a JSON Patch document (array, object or JSON string)")
        end
      end

      # -- request parsing helpers -----------------------------------------

      def json_body(request)
        content_type = request.headers["content-type"]
        if content_type && !json_content_type?(content_type)
          raise Error.new(415, "unsupported_media_type",
                          "Content-Type must be application/json")
        end

        raw = request.body.to_s
        if raw.strip.empty?
          raise Error.new(400, "invalid_json",
                          "Request body must be a JSON object")
        end

        parsed = Canon::JsonParsing.parse(raw)
        unless parsed.is_a?(Hash)
          raise Error.new(400, "invalid_request",
                          "Request body must be a JSON object")
        end
        parsed
      rescue ::Yeptris::JSON::ParseError => e
        raise Error.new(400, "invalid_json",
                        "Malformed JSON request body: #{e.message}")
      end

      def json_content_type?(value)
        type = value.to_s.split(";", 2).first.to_s.strip.downcase
        type == "application/json" || type.end_with?("+json")
      end

      def reject_unknown_fields!(body, allowed)
        unknown = body.keys - allowed
        return if unknown.empty?

        raise Error.new(400, "invalid_request",
                        "Unknown field(s): #{unknown.sort.join(', ')}")
      end

      def require_string(body, key)
        unless body.key?(key)
          raise Error.new(400, "invalid_request",
                          "Missing required field '#{key}'")
        end

        value = body[key]
        unless value.is_a?(String)
          raise Error.new(400, "invalid_request",
                          "Field '#{key}' must be a string")
        end

        value
      end

      def optional_string(body, key, default = nil)
        value = body[key]
        return default if value.nil?

        unless value.is_a?(String)
          raise Error.new(400, "invalid_request",
                          "Field '#{key}' must be a string")
        end

        value
      end

      def require_enum(body, key, allowed)
        value = require_string(body, key)
        validate_enum!(key, value, allowed)
        value
      end

      def optional_enum(body, key, allowed, default = nil)
        value = body[key]
        return default if value.nil?

        unless value.is_a?(String)
          raise Error.new(400, "invalid_request",
                          "Field '#{key}' must be a string")
        end

        validate_enum!(key, value, allowed)
        value
      end

      def validate_enum!(key, value, allowed)
        return if allowed.include?(value)

        raise Error.new(400, "invalid_request",
                        "Field '#{key}' must be one of: #{allowed.join(', ')}")
      end

      def optional_boolean(body, key, default)
        value = body[key]
        return default if value.nil?

        unless [true, false].include?(value)
          raise Error.new(400, "invalid_request",
                          "Field '#{key}' must be a boolean")
        end

        value
      end

      def optional_integer(body, key, default, range)
        value = body[key]
        return default if value.nil?

        unless value.is_a?(Integer) && range.cover?(value)
          raise Error.new(400, "invalid_request",
                          "Field '#{key}' must be an integer between #{range.first} and #{range.last}")
        end

        value
      end

      # -- document validation ----------------------------------------------

      def validate_document!(content, format)
        case format
        when :xml
          validate_xml!(content)
        when :json
          validate_json_document!(content)
        when :yaml
          validate_yaml_document!(content)
        end
        nil
      end

      def validate_json_document!(content)
        Canon::JsonParsing.parse(content)
      rescue ::Yeptris::JSON::ParseError => e
        raise Error.new(400, "invalid_document", "JSON parse error: #{e.message}")
      end

      def validate_yaml_document!(content)
        Canon::YamlParsing.safe_load(content)
      rescue Psych::SyntaxError => e
        raise Error.new(400, "invalid_document", "YAML parse error: #{e.message}")
      end

      def validate_xml!(content)
        document = Canon::XmlParsing.parse(content)
        errors = xml_parse_errors(document)
        return if errors.empty?

        raise Error.new(400, "invalid_document",
                        "XML parse error: #{errors.first}")
      rescue Moxml::ParseError => e
        raise Error.new(400, "invalid_document", "XML parse error: #{e.message}")
      end

      def xml_parse_errors(document)
        if Canon::XmlBackend.nokogiri?
          Canon::Comparison.parse_errors_for(document)
        else
          Canon::XmlParsing.recover_records(document)
        end
      end

      # -- response value normalization -------------------------------------

      def json_value(value)
        case value
        when String, Integer, Float, TrueClass, FalseClass, nil
          value
        when Symbol
          value.to_s
        when Array
          value.map { |item| json_value(item) }
        when Hash
          value.each_with_object({}) do |(key, item), result|
            result[key.to_s] = json_value(item)
          end
        else
          value.to_s
        end
      end
    end
  end
end
