# frozen_string_literal: true

require "spec_helper"
require "support/explain_http_stub"

RSpec.describe Canon::Explain do
  def with_server(**options)
    server = ExplainHttpStub::Server.new(**options)
    yield server
  ensure
    server&.close
  end

  def with_env(overrides, &block)
    ExplainHttpStub::EnvHelper.with_env(overrides, &block)
  end

  # The structured payload carried in a provider prompt: the instructions
  # are followed by a blank line and the compact JSON of the summary.
  def provider_payload(prompt)
    Canon::JsonParsing.parse(prompt.split("\n\n", 2).last)
  end

  describe ".summary" do
    it "reports equivalent documents" do
      summary = described_class.summary('{"a":1}', '{"a":1}', format: :json)
      expect(summary.equivalent?).to be(true)
      expect(summary.changes).to eq([])
      expect(summary.counts[:total]).to eq(0)
      expect(summary.text).to eq("The two json documents are equivalent.")
      expect(summary.to_h.keys)
        .to eq(%i[format equivalent profile algorithm counts changes text])
      expect(summary.to_json).to include('"equivalent":true')
    end

    it "summarizes JSON changes deterministically" do
      summary = described_class.summary(
        '{"a":1,"b":{"c":2}}', '{"a":1,"b":{"c":3},"d":[1,2]}', format: :json
      )
      expect(summary.equivalent?).to be(false)
      expect(summary.counts.slice(:total, :normative, :added, :changed))
        .to eq(total: 2, normative: 2, added: 1, changed: 1)
      expect(summary.changes.map(&:path)).to eq(%w[b.c d])
      expect(summary.changes.map(&:kind)).to eq(%i[changed added])
      expect(summary.changes.first.description)
        .to eq("Changed value at b.c: 2 → 3.")
      expect(summary.changes.last.description).to eq("Added key at d: [1,2].")
      expect(summary.text).to eq(
        "The two json documents differ: 2 changes (1 added, 1 changed).\n" \
        "- Changed value at b.c: 2 → 3.\n" \
        "- Added key at d: [1,2].",
      )
    end

    it "sorts changes by path independent of input key order" do
      first = described_class.summary('{"x":1}', '{"x":1,"z":0,"y":2}', format: :json)
      second = described_class.summary('{"x":1}', '{"x":1,"y":2,"z":0}', format: :json)
      expect(first.changes.map(&:path)).to eq(%w[y z])
      expect(first.text).to eq(second.text)
      expect(first.to_h).to eq(second.to_h)
    end

    it "is byte-for-byte deterministic across calls" do
      first = described_class.summary('{"a":1}', '{"a":2}', format: :json)
      second = described_class.summary('{"a":1}', '{"a":2}', format: :json)
      expect(first.to_json).to eq(second.to_json)
      expect(first.text).to eq(second.text)
    end

    it "summarizes YAML changes" do
      summary = described_class.summary(
        "a: 1\nb: 2\n", "a: 1\nb: 3\nc: 4\n", format: :yaml
      )
      expect(summary.format).to eq(:yaml)
      expect(summary.changes.map { |change| [change.path, change.kind] })
        .to eq([["b", :changed], ["c", :added]])
      expect(summary.text)
        .to include("The two yaml documents differ: 2 changes (1 added, 1 changed).")
      expect(summary.text).to include("- Changed value at b: 2 → 3.")
      expect(summary.text).to include("- Added key at c: 4.")
    end

    it "summarizes XML changes with added, removed and changed kinds" do
      summary = described_class.summary(
        "<doc><a>1</a><b/></doc>", "<doc><a>2</a><c/></doc>", format: :xml
      )
      expect(summary.changes.map { |change| [change.kind, change.dimension] })
        .to contain_exactly(
          %i[changed text_content],
          %i[removed element_structure],
          %i[added element_structure],
        )
      expect(summary.counts.slice(:added, :removed, :changed))
        .to eq(added: 1, removed: 1, changed: 1)
      expect(summary.text).to include(
        "- Changed text content at " \
        "/#document[0]/doc[0]/a[0]/a/text()[0]: \"1\" → \"2\".",
      )
      expect(summary.text).to include(
        "- Added element structure at /#document[0]/doc[0]/c[0]: \"<c/>\".",
      )
      expect(summary.text).to include(
        "- Removed element structure at /#document[0]/doc[0]/b[0]: \"<b/>\".",
      )
    end

    it "classifies XML attribute presence as added, removed or changed" do
      added = described_class.summary(
        '<doc><a x="1"/></doc>', '<doc><a x="1" y="2"/></doc>', format: :xml
      )
      removed = described_class.summary(
        '<doc><a x="1" y="2"/></doc>', '<doc><a x="1"/></doc>', format: :xml
      )
      mixed = described_class.summary(
        '<doc><a x="1" y="2"/></doc>', '<doc><a x="1" z="3"/></doc>',
        format: :xml
      )
      expect(added.changes.first.kind).to eq(:added)
      expect(added.changes.first.description)
        .to eq("Added attributes at /#document[0]/doc[0]/a[0]: only in second: y.")
      expect(removed.changes.first.kind).to eq(:removed)
      expect(mixed.changes.first.kind).to eq(:changed)
      expect(mixed.changes.first.description)
        .to eq("Changed attributes at /#document[0]/doc[0]/a[0]: " \
               "only in first: y; only in second: z.")
    end

    it "summarizes HTML changes" do
      summary = described_class.summary("<p>hi</p>", "<p>hello</p>", format: :html)
      expect(summary.format).to eq(:html)
      expect(summary.changes.first.kind).to eq(:changed)
      expect(summary.changes.first.dimension).to eq(:text_content)
      expect(summary.text)
        .to include("The two html documents differ: 1 change (1 changed).")
      expect(summary.text).to include("\"hi\" → \"hello\"")
    end

    it "supports the semantic diff algorithm" do
      summary = described_class.summary(
        '{"a":1}', '{"a":2}', format: :json, diff_algorithm: :semantic
      )
      expect(summary.algorithm).to eq(:semantic)
      expect(summary.changes.first.kind).to eq(:changed)
      expect(summary.text).to include("The two json documents differ")
    end

    it "honors profiles for XML whitespace" do
      summary = described_class.summary(
        "<doc><a> 1 </a></doc>", "<doc><a>1</a></doc>",
        format: :xml, profile: :spec_friendly
      )
      expect(summary.equivalent?).to be(true)
      expect(summary.text).to include("equivalent under the spec_friendly profile")
      expect(summary.changes.first.kind).to eq(:formatting)
      expect(summary.counts.slice(:formatting, :informative))
        .to eq(formatting: 1, informative: 0)
    end

    it "honors profiles for JSON strict key order" do
      summary = described_class.summary(
        '{"a":1,"b":2}', '{"b":2,"a":1}', format: :json, profile: :strict
      )
      expect(summary.equivalent?).to be(false)
      expect(summary.changes.first.kind).to eq(:reordered)
      expect(summary.changes.first.dimension).to eq(:key_order)
      expect(summary.text).to include("under the strict profile: 1 change (1 reordered).")
    end

    it "supports a custom profile hash" do
      summary = described_class.summary(
        "<doc><a> 1 </a></doc>", "<doc><a>1</a></doc>",
        format: :xml, profile: { text_content: :ignore }
      )
      expect(summary.equivalent?).to be(true)
      expect(summary.profile).to eq(text_content: :ignore)
      expect(summary.to_h[:profile]).to eq(text_content: :ignore)
      expect(summary.text).to include("under the custom profile")
    end

    it "marks informative changes and counts them separately" do
      summary = described_class.summary(
        '<r a="1" b="2"/>', '<r b="2" a="1"/>', format: :xml
      )
      change = summary.changes.first
      expect(summary.equivalent?).to be(true)
      expect(change.kind).to eq(:reordered)
      expect(change.informative?).to be(true)
      expect(change.normative?).to be(false)
      expect(summary.counts.slice(:normative, :informative, :formatting))
        .to eq(normative: 0, informative: 1, formatting: 0)
      expect(summary.text)
        .to include("equivalent; no normative differences. 1 change (1 reordered):")
      expect(summary.text).to include("(informative).")
    end

    it "auto-detects the format when none is given" do
      expect(described_class.summary('{"a":1}', '{"a":2}').format).to eq(:json)
      expect(described_class.summary("a: 1\n", "a: 2\n").format).to eq(:yaml)
      expect(described_class.summary("<doc><a>1</a></doc>", "<doc><a>2</a></doc>").format)
        .to eq(:xml)
    end

    it "accepts a ComparisonResult" do
      result = Canon::Comparison.equivalent?(
        '{"a":1}', '{"a":2}', verbose: true, format: :json
      )
      expected = described_class.summary('{"a":1}', '{"a":2}', format: :json)
      expect(described_class.summary(result).to_h).to eq(expected.to_h)
    end

    it "accepts the verbose differences Array" do
      diffs = Canon::Comparison.equivalent?("a", "b", verbose: true, format: :string)
      summary = described_class.summary(diffs, format: :string)
      expect(summary.format).to eq(:string)
      expect(summary.equivalent?).to be(false)
      expect(summary.changes.first.description)
        .to eq("Changed document at (root): different.")
    end

    it "accepts parsed JSON values" do
      summary = described_class.summary({ "a" => 1 }, { "a" => 2 })
      expect(summary.format).to eq(:json)
      expect(summary.changes.first.description).to eq("Changed value at a: 1 → 2.")
    end

    it "resolves null-valued member adds and removes from the documents" do
      added = described_class.summary('{"a":1}', '{"a":1,"b":null}', format: :json)
      removed = described_class.summary('{"a":1,"b":null}', '{"a":1}', format: :json)
      nested = described_class.summary(
        '{"a":{"b":1}}', '{"a":{"b":1,"c":null}}', format: :json
      )
      expect(added.changes.first.kind).to eq(:added)
      expect(added.changes.first.description).to eq("Added key at b: null.")
      expect(removed.changes.first.kind).to eq(:removed)
      expect(removed.changes.first.description).to eq("Removed key at b: null.")
      expect(nested.changes.first.path).to eq("a.c")
      expect(nested.changes.first.kind).to eq(:added)
    end

    it "reports null member diffs from a bare result as ambiguous" do
      result = Canon::Comparison.equivalent?(
        '{"a":1,"b":null}', '{"a":1}', verbose: true, format: :json
      )
      summary = described_class.summary(result)
      expect(summary.changes.first.kind).to eq(:changed)
      expect(summary.changes.first.description)
        .to eq("Changed key at b: null-valued key added or removed.")
    end

    it "resolves null-valued member adds for YAML documents" do
      added = described_class.summary("a: 1\n", "a: 1\nb: null\n", format: :yaml)
      expect(added.changes.first.kind).to eq(:added)
      expect(added.changes.first.description).to eq("Added key at b: null.")
    end

    it "raises Canon::Error for invalid input and profiles" do
      expect { described_class.summary("only-one-document") }
        .to raise_error(Canon::Error, /expects two documents or a diff result/)
      expect { described_class.summary('{"a":1}', '{"a":2}', profile: 42) }
        .to raise_error(Canon::Error, /Invalid profile type: Integer/)
    end
  end

  describe ".explain" do
    let(:a) { '{"a":1,"keep":"untouched-marker"}' }
    let(:b) { '{"a":2,"keep":"untouched-marker"}' }

    it "returns the offline deterministic narrative by default" do
      summary = described_class.summary(a, b, format: :json)
      text = described_class.explain(a, b, format: :json)
      expect(text).to eq(summary.text)
      expect(text).to eq(described_class.explain(a, b, format: :json))
      expect(text).not_to include("untouched-marker")
    end

    it "narrates an existing summary" do
      summary = described_class.summary(a, b, format: :json)
      expect(described_class.explain(summary)).to eq(summary.text)
    end

    it "returns a provider response alongside the structured prompt" do
      provider = ExplainHttpStub::RecordingProvider.new("The value of a changed.")
      text = described_class.explain(a, b, format: :json, provider: provider)
      expect(text).to eq("The value of a changed.")
      expect(provider.prompts.length).to eq(1)
      payload = provider_payload(provider.prompts.first)
      expect(payload["changes"].first["path"]).to eq("a")
      expect(payload["changes"].first["kind"]).to eq("changed")
      expect(payload["counts"]["total"]).to eq(1)
      expect(provider.prompts.first).not_to include("untouched-marker")
    end

    it "accepts a Proc provider" do
      prompts = []
      provider = lambda do |prompt|
        prompts << prompt
        "proc narrative"
      end
      text = described_class.explain(a, b, format: :json, provider: provider)
      expect(text).to eq("proc narrative")
      expect(prompts.first).to include("deterministic change summary")
    end

    it "masks redacted values in the offline narrative" do
      text = described_class.explain(
        '{"token":"secret-token-123"}', '{"token":"other-token-999"}',
        format: :json, redact: ["secret-token-123", "other-token-999"]
      )
      expect(text).not_to include("secret-token-123")
      expect(text).not_to include("other-token-999")
      expect(text).to include("[REDACTED]")
    end

    it "masks redacted values before sending to a provider" do
      provider = ExplainHttpStub::RecordingProvider.new("narrative")
      described_class.explain(
        '{"token":"secret-token-123"}', '{"token":"other-token-999"}',
        format: :json, provider: provider,
        redact: ["secret-token-123", /other-token-\d+/]
      )
      prompt = provider.prompts.first
      expect(prompt).not_to include("secret-token-123")
      expect(prompt).not_to include("other-token-999")
      expect(prompt).to include("[REDACTED]")
    end

    it "wraps provider failures in ProviderError" do
      failing = ExplainHttpStub::FailingProvider.new(RuntimeError.new("boom"))
      expect { described_class.explain(a, b, format: :json, provider: failing) }
        .to raise_error(
          Canon::Explain::ProviderError,
          /explain provider failed: RuntimeError: boom/,
        )
    end

    it "rejects provider results that are not Strings" do
      expect do
        described_class.explain(a, b, format: :json, provider: ->(_) { 42 })
      end.to raise_error(
        Canon::Explain::ProviderError,
        /returned Integer, expected String/,
      )
    end

    it "rejects unknown symbol providers" do
      expect do
        described_class.explain(a, b, format: :json, provider: :bogus)
      end.to raise_error(
        Canon::Explain::ProviderError,
        /unknown explain provider: :bogus/,
      )
    end

    it "validates provider endpoint configuration cleanly" do
      expect do
        described_class.explain(
          a, b, format: :json, provider: { endpoint: "ftp://example.test/x" }
        )
      end.to raise_error(
        Canon::Explain::ProviderError,
        /must be an http or https URL/,
      )
      expect do
        described_class.explain(
          a, b, format: :json, provider: { endpoint: "not a url" }
        )
      end.to raise_error(
        Canon::Explain::ProviderError,
        /must be an http or https URL/,
      )
    end
  end

  describe "isolation from canonical, digest and equivalence results" do
    it "never changes XML canonical form, digest or equivalence" do
      first = '<doc b="2" a="1"><x> 1 </x><y/></doc>'
      second = '<doc a="1" b="2"><x>2</x><z/></doc>'
      before = [
        Canon.format_xml(first), Canon.format_xml(second),
        Canon.digest_xml(first), Canon.digest_xml(second),
        Canon::Comparison.equivalent?(first, second)
      ]
      described_class.summary(first, second, format: :xml)
      described_class.explain(first, second, format: :xml)
      after = [
        Canon.format_xml(first), Canon.format_xml(second),
        Canon.digest_xml(first), Canon.digest_xml(second),
        Canon::Comparison.equivalent?(first, second)
      ]
      expect(after).to eq(before)
      expect(first).to eq('<doc b="2" a="1"><x> 1 </x><y/></doc>')
    end

    it "never changes JSON canonical form, digest or equivalence" do
      first = '{"b":2,"a":1}'
      second = '{"a":1,"b":3}'
      before = [
        Canon.format_json(first), Canon.digest_json(first),
        Canon.digest_json(second),
        Canon::Comparison.equivalent?(first, second)
      ]
      described_class.summary(first, second, format: :json)
      described_class.explain(
        first, second, format: :json, provider: ->(_) { "ok" }
      )
      after = [
        Canon.format_json(first), Canon.digest_json(first),
        Canon.digest_json(second),
        Canon::Comparison.equivalent?(first, second)
      ]
      expect(after).to eq(before)
    end
  end

  describe "HTTP provider against a local stub server" do
    it "POSTs the structured summary and returns the response text" do
      with_server do |server|
        provider = Canon::Explain::HttpProvider.new(
          endpoint: server.url, model: "canon-test", api_key: "sk-test-key",
        )
        text = described_class.explain(
          '{"a":1}', '{"a":2}', format: :json, provider: provider
        )
        expect(text).to eq("stub narrative")
        request = server.requests.first
        expect(request.http_method).to eq("POST")
        expect(request.path).to eq("/explain")
        expect(request.headers["content-type"]).to eq("application/json")
        expect(request.headers["authorization"]).to eq("Bearer sk-test-key")
        body = Canon::JsonParsing.parse(request.body)
        expect(body["model"]).to eq("canon-test")
        payload = provider_payload(body["prompt"])
        expect(payload["changes"].first["description"])
          .to eq("Changed value at a: 1 → 2.")
      end
    end

    it "omits model and Authorization when none is configured" do
      with_server do |server|
        with_env(
          "CANON_EXPLAIN_MODEL" => nil,
          "CANON_EXPLAIN_API_KEY" => nil,
        ) do
          provider = Canon::Explain::HttpProvider.new(endpoint: server.url)
          described_class.explain(
            '{"a":1}', '{"a":2}', format: :json, provider: provider
          )
          request = server.requests.first
          expect(request.headers).not_to have_key("authorization")
          body = Canon::JsonParsing.parse(request.body)
          expect(body).not_to have_key("model")
          expect(body["prompt"]).to include("deterministic change summary")
        end
      end
    end

    it "reads CANON_EXPLAIN_ENDPOINT, MODEL and API_KEY at call time" do
      with_server do |server|
        provider = Canon::Explain::HttpProvider.new
        with_env(
          "CANON_EXPLAIN_ENDPOINT" => server.url,
          "CANON_EXPLAIN_MODEL" => "env-model",
          "CANON_EXPLAIN_API_KEY" => "sk-env-key",
        ) do
          text = described_class.explain(
            '{"a":1}', '{"a":2}', format: :json, provider: provider
          )
          expect(text).to eq("stub narrative")
          request = server.requests.first
          expect(request.headers["authorization"]).to eq("Bearer sk-env-key")
          expect(Canon::JsonParsing.parse(request.body)["model"])
            .to eq("env-model")
        end
      end
    end

    it "supports provider: :http through the environment" do
      with_server do |server|
        with_env("CANON_EXPLAIN_ENDPOINT" => server.url) do
          text = described_class.explain(
            '{"a":1}', '{"a":2}', format: :json, provider: :http
          )
          expect(text).to eq("stub narrative")
          expect(server.requests.first.http_method).to eq("POST")
          expect(server.requests.first.path).to eq("/explain")
        end
      end
    end

    it "never sends the raw documents, only the summary" do
      with_server do |server|
        provider = Canon::Explain::HttpProvider.new(endpoint: server.url)
        described_class.explain(
          '{"a":1,"keep":"untouched-marker"}',
          '{"a":2,"keep":"untouched-marker"}',
          format: :json, provider: provider,
        )
        request = server.requests.first
        expect(request.body).not_to include("untouched-marker")
        body = Canon::JsonParsing.parse(request.body)
        expect(body["prompt"]).to include("Changed value at a")
      end
    end

    it "raises ProviderError on an HTTP error status without leaking the key" do
      with_server(status: "500 Internal Server Error", body: '{"error":"x"}') do |server|
        provider = Canon::Explain::HttpProvider.new(
          endpoint: server.url, api_key: "sk-secret-key",
        )
        expect { provider.complete("prompt") }
          .to raise_error(Canon::Explain::ProviderError, /returned HTTP 500/) do |error|
            expect(error.message).not_to include("sk-secret-key")
          end
      end
    end

    it "raises ProviderError on non-JSON and malformed responses" do
      with_server(body: "not json") do |server|
        provider = Canon::Explain::HttpProvider.new(endpoint: server.url)
        expect { provider.complete("prompt") }
          .to raise_error(Canon::Explain::ProviderError, /non-JSON response/)
      end
      with_server(body: '{"result":"no text field"}') do |server|
        provider = Canon::Explain::HttpProvider.new(endpoint: server.url)
        expect { provider.complete("prompt") }
          .to raise_error(
            Canon::Explain::ProviderError,
            /missing a string "text" field/,
          )
      end
    end

    it "raises ProviderError when the endpoint is missing or unreachable" do
      with_env("CANON_EXPLAIN_ENDPOINT" => nil) do
        provider = Canon::Explain::HttpProvider.new
        expect { provider.complete("prompt") }
          .to raise_error(
            Canon::Explain::ProviderError,
            /no explain provider endpoint configured/,
          )
      end
      with_server do |server|
        url = server.url
        server.close
        provider = Canon::Explain::HttpProvider.new(endpoint: url)
        expect { provider.complete("prompt") }
          .to raise_error(
            Canon::Explain::ProviderError,
            /explain provider request failed/,
          )
      end
    end

    it "never echoes endpoint credentials in error messages" do
      provider = Canon::Explain::HttpProvider.new(
        endpoint: "http://user:secret-pass@bad host/",
      )
      expect { provider.complete("prompt") }
        .to raise_error(Canon::Explain::ProviderError) do |error|
          expect(error.message)
            .to eq("explain provider endpoint must be an http or https URL")
        end
    end

    it "logs nothing to stderr when a provider call fails" do
      with_server(status: "500 Internal Server Error") do |server|
        provider = Canon::Explain::HttpProvider.new(
          endpoint: server.url, api_key: "sk-never-log-me",
        )
        call = lambda do
          described_class.explain(
            '{"a":"secret-value"}', '{"a":"other-value"}',
            format: :json, provider: provider
          )
        end
        expect do
          expect(&call).to raise_error(Canon::Explain::ProviderError)
        end.not_to output.to_stderr
        expect(server.requests.first.body).to include("Changed value at a")
      end
    end
  end
end
