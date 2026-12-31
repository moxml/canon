# frozen_string_literal: true

require "net/http"
require "uri"

module Canon
  module Explain
    # Opt-in HTTP explanation provider (moxml/canon#485).
    #
    # POSTs the structured change summary prompt to a user-configured
    # endpoint and returns the narrative text. The provider is disabled by
    # default: {Canon::Explain.explain} is offline unless a provider is
    # passed explicitly (the CLI passes one only with
    # <tt>--provider-endpoint</tt> or +CANON_EXPLAIN_ENDPOINT+).
    #
    # Configuration is read at call time: the endpoint, model and API key
    # may come from the constructor or, when not given, from
    # +CANON_EXPLAIN_ENDPOINT+, +CANON_EXPLAIN_MODEL+ and
    # +CANON_EXPLAIN_API_KEY+. The API key is sent only in the
    # <tt>Authorization: Bearer</tt> header and is never logged or included
    # in error messages.
    #
    # == Wire contract
    #
    # Request: +POST+ to the endpoint with
    # <tt>Content-Type: application/json</tt>, an
    # <tt>Authorization: Bearer &lt;key&gt;</tt> header when a key is
    # configured, and body:
    #
    #   {"model": "<model>", "prompt": "<prompt>"}
    #
    # ("model" is omitted when no model is configured; "prompt" is the
    # instruction preamble followed by the JSON of the structured summary,
    # never the documents themselves).
    #
    # Response: HTTP 2xx with a JSON object carrying the narrative in a
    # string "text" member:
    #
    #   {"text": "<narrative>"}
    #
    # Any other outcome — a non-2xx status, a non-JSON body, or a missing
    # string "text" member — raises {ProviderError}.
    class HttpProvider
      # Environment variable naming the endpoint (read at call time).
      ENV_ENDPOINT = "CANON_EXPLAIN_ENDPOINT"
      # Environment variable naming the model (read at call time).
      ENV_MODEL = "CANON_EXPLAIN_MODEL"
      # Environment variable holding the bearer key (read at call time).
      ENV_API_KEY = "CANON_EXPLAIN_API_KEY"

      DEFAULT_OPEN_TIMEOUT = 10
      DEFAULT_READ_TIMEOUT = 60
      RESPONSE_TEXT_KEY = "text"
      INVALID_ENDPOINT_MESSAGE = "explain provider endpoint must be an http " \
                                 "or https URL"

      attr_reader :endpoint, :model, :api_key, :open_timeout, :read_timeout

      # @param endpoint [String, nil] the POST URL (default:
      #   +CANON_EXPLAIN_ENDPOINT+ at call time)
      # @param model [String, nil] model name sent in the body (default:
      #   +CANON_EXPLAIN_MODEL+ at call time; omitted when unset)
      # @param api_key [String, nil] bearer key (default:
      #   +CANON_EXPLAIN_API_KEY+ at call time; no header when unset)
      # @param open_timeout [Numeric] connection open timeout in seconds
      # @param read_timeout [Numeric] response read timeout in seconds
      def initialize(endpoint: nil, model: nil, api_key: nil,
                     open_timeout: DEFAULT_OPEN_TIMEOUT,
                     read_timeout: DEFAULT_READ_TIMEOUT)
        @endpoint = endpoint
        @model = model
        @api_key = api_key
        @open_timeout = open_timeout
        @read_timeout = read_timeout
      end

      # Send the prompt to the configured endpoint and return the narrative.
      #
      # @param prompt [String]
      # @return [String]
      # @raise [Canon::Explain::ProviderError] on any request or response
      #   failure
      def complete(prompt)
        uri = resolve_endpoint
        response = post(uri, request_body(prompt))
        interpret(response)
      end

      private

      def resolve_endpoint
        value = endpoint || ENV.fetch(ENV_ENDPOINT, nil)
        if value.nil? || value.empty?
          raise ProviderError,
                "no explain provider endpoint configured " \
                "(set #{ENV_ENDPOINT} or pass --provider-endpoint)"
        end
        uri = URI.parse(value)
        unless uri.is_a?(URI::HTTP) && uri.host && !uri.host.empty?
          raise ProviderError, INVALID_ENDPOINT_MESSAGE
        end

        uri
      rescue URI::InvalidURIError
        # The parse error message echoes the raw URL, which may carry
        # credentials; raise a clean message instead.
        raise ProviderError, INVALID_ENDPOINT_MESSAGE
      end

      def request_body(prompt)
        body = { "prompt" => prompt }
        configured_model = model || ENV.fetch(ENV_MODEL, nil)
        if configured_model && !configured_model.empty?
          body["model"] = configured_model
        end
        Canon::JsonParsing.generate(body)
      end

      def post(uri, body)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = open_timeout
        http.read_timeout = read_timeout
        http.request(build_request(uri, body))
      rescue StandardError => e
        raise ProviderError,
              "explain provider request failed: #{e.class}: #{e.message}"
      end

      def build_request(uri, body)
        request = Net::HTTP::Post.new(uri.request_uri)
        request["Content-Type"] = "application/json"
        request["Accept"] = "application/json"
        configured_key = api_key || ENV.fetch(ENV_API_KEY, nil)
        if configured_key && !configured_key.empty?
          request["Authorization"] = "Bearer #{configured_key}"
        end
        request.body = body
        request
      end

      def interpret(response)
        unless response.is_a?(Net::HTTPSuccess)
          raise ProviderError,
                "explain provider returned HTTP #{response.code.to_i}"
        end
        text = response_text(parse_body(response.body))
        unless text.is_a?(String)
          raise ProviderError,
                "explain provider response is missing a string " \
                "\"#{RESPONSE_TEXT_KEY}\" field"
        end
        text
      end

      def response_text(parsed)
        parsed[RESPONSE_TEXT_KEY] if parsed.is_a?(Hash)
      end

      def parse_body(body)
        Canon::JsonParsing.parse(body.to_s)
      rescue StandardError
        raise ProviderError, "explain provider returned a non-JSON response"
      end
    end
  end
end
