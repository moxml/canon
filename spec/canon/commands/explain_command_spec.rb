# frozen_string_literal: true

require "spec_helper"
require "canon/commands/explain_command"
require "support/explain_http_stub"
require "tmpdir"
require "fileutils"
require "stringio"

RSpec.describe Canon::Commands::ExplainCommand do
  let(:temp_dir) { Dir.mktmpdir }

  after { FileUtils.rm_rf(temp_dir) }

  def write(name, content)
    path = File.join(temp_dir, name)
    File.write(path, content)
    path
  end

  # Runs the command capturing stdout, stderr and the exit status
  # (`exit(1)` when the documents differ and `abort` on errors raise
  # SystemExit).
  def invoke_options(options, first, second)
    stdout = StringIO.new
    stderr = StringIO.new
    old_stdout = $stdout
    old_stderr = $stderr
    $stdout = stdout
    $stderr = stderr
    status = 0
    begin
      described_class.new(options).run(first, second)
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = old_stdout
      $stderr = old_stderr
    end
    [stdout.string, stderr.string, status]
  end

  def invoke(first, second, **options)
    invoke_options(options, first, second)
  end

  def with_server(**server_options)
    server = ExplainHttpStub::Server.new(**server_options)
    yield server
  ensure
    server&.close
  end

  def with_env(overrides, &block)
    ExplainHttpStub::EnvHelper.with_env(overrides, &block)
  end

  def provider_payload(prompt)
    Canon::JsonParsing.parse(prompt.split("\n\n", 2).last)
  end

  describe "offline text summary" do
    it "prints the summary and exits 0 for equivalent JSON files" do
      first = write("a.json", '{"a":1}')
      second = write("b.json", '{"a":1}')
      stdout, stderr, status = invoke(first, second)
      expect(status).to eq(0)
      expect(stderr).to eq("")
      expect(stdout).to eq("The two json documents are equivalent.\n")
    end

    it "prints the summary and exits 1 for differing JSON files" do
      first = write("a.json", '{"a":1,"b":2}')
      second = write("b.json", '{"a":1,"b":3}')
      stdout, stderr, status = invoke(first, second)
      expect(status).to eq(1)
      expect(stderr).to eq("")
      expect(stdout).to eq(
        "The two json documents differ: 1 change (1 changed).\n" \
        "- Changed value at b: 2 → 3.\n",
      )
    end

    it "summarizes YAML files" do
      first = write("a.yml", "a: 1\nb: 2\n")
      second = write("b.yml", "a: 1\nb: 3\n")
      stdout, _stderr, status = invoke(first, second)
      expect(status).to eq(1)
      expect(stdout).to include("The two yaml documents differ: 1 change (1 changed).")
      expect(stdout).to include("- Changed value at b: 2 → 3.")
    end

    it "summarizes XML files" do
      first = write("a.xml", "<doc><a>1</a></doc>")
      second = write("b.xml", "<doc><a>2</a><b/></doc>")
      stdout, _stderr, status = invoke(first, second)
      expect(status).to eq(1)
      expect(stdout).to include("The two xml documents differ: 2 changes (1 added, 1 changed).")
      expect(stdout).to include("- Added element structure at /#document[0]/doc[0]/b[0]: \"<b/>\".")
    end

    it "summarizes HTML files" do
      first = write("a.html", "<p>hi</p>")
      second = write("b.html", "<p>hello</p>")
      stdout, _stderr, status = invoke(first, second)
      expect(status).to eq(1)
      expect(stdout).to include("The two html documents differ: 1 change (1 changed).")
      expect(stdout).to include("\"hi\" → \"hello\"")
    end

    it "honors --format for extensionless inputs" do
      first = write("a.txt", "a: 1\n")
      second = write("b.txt", "a: 2\n")
      stdout, _stderr, status = invoke(first, second, format: "yaml")
      expect(status).to eq(1)
      expect(stdout).to include("The two yaml documents differ: 1 change (1 changed).")
    end

    it "honors --profile" do
      first = write("a.xml", "<doc><a> 1 </a></doc>")
      second = write("b.xml", "<doc><a>1</a></doc>")
      stdout, _stderr, status = invoke(first, second, profile: "spec_friendly")
      expect(status).to eq(0)
      expect(stdout).to include("equivalent under the spec_friendly profile")
    end

    it "masks redacted values with --redact" do
      first = write("a.json", '{"token":"secret-token-123"}')
      second = write("b.json", '{"token":"other-token-999"}')
      stdout, _stderr, status = invoke(
        first, second, redact: ["secret-token-123", "other-token-999"]
      )
      expect(status).to eq(1)
      expect(stdout).not_to include("secret-token-123")
      expect(stdout).not_to include("other-token-999")
      expect(stdout).to include("[REDACTED]")
    end
  end

  describe "--json" do
    it "emits the deterministic structured summary" do
      first = write("a.json", '{"a":1,"b":2}')
      second = write("b.json", '{"a":1,"b":3,"c":4}')
      stdout, _stderr, status = invoke(first, second, json: true)
      expect(status).to eq(1)
      parsed = Canon::JsonParsing.parse(stdout)
      expect(parsed["format"]).to eq("json")
      expect(parsed["equivalent"]).to be(false)
      expect(parsed["counts"]["total"]).to eq(2)
      expect(parsed["changes"].map { |change| change["path"] }).to eq(%w[b c])
      expect(parsed["text"]).to include("The two json documents differ")
      expect(stdout).to end_with("\n")
    end

    it "exits 0 for equivalent documents" do
      first = write("a.xml", "<doc><a>1</a></doc>")
      second = write("b.xml", "<doc><a>1</a></doc>")
      stdout, _stderr, status = invoke(first, second, json: true)
      expect(status).to eq(0)
      parsed = Canon::JsonParsing.parse(stdout)
      expect(parsed["equivalent"]).to be(true)
      expect(parsed["changes"]).to eq([])
    end

    it "masks redacted values in the JSON output" do
      first = write("a.json", '{"token":"secret-token-123"}')
      second = write("b.json", '{"token":"other-token-999"}')
      stdout, _stderr, status = invoke(
        first, second, json: true, redact: ["secret-token-123"]
      )
      expect(status).to eq(1)
      expect(stdout).not_to include("secret-token-123")
      expect(stdout).to include("[REDACTED]")
    end
  end

  describe "provider endpoint" do
    it "prints the provider narrative and honors its exit code" do
      with_server do |server|
        first = write("a.json", '{"a":1}')
        second = write("b.json", '{"a":2}')
        stdout, stderr, status = invoke(
          first, second, provider_endpoint: server.url
        )
        expect(status).to eq(1)
        expect(stderr).to eq("")
        expect(stdout).to eq("stub narrative\n")
        request = server.requests.first
        expect(request.http_method).to eq("POST")
        expect(request.path).to eq("/explain")
        body = Canon::JsonParsing.parse(request.body)
        payload = provider_payload(body["prompt"])
        expect(payload["changes"].first["description"])
          .to eq("Changed value at a: 1 → 2.")
      end
    end

    it "reads CANON_EXPLAIN_ENDPOINT, MODEL and API_KEY from the environment" do
      with_server do |server|
        first = write("a.json", '{"a":1}')
        second = write("b.json", '{"a":2}')
        with_env(
          "CANON_EXPLAIN_ENDPOINT" => server.url,
          "CANON_EXPLAIN_MODEL" => "env-model",
          "CANON_EXPLAIN_API_KEY" => "sk-env-key",
        ) do
          stdout, _stderr, status = invoke(first, second)
          expect(status).to eq(1)
          expect(stdout).to eq("stub narrative\n")
          request = server.requests.first
          expect(request.headers["authorization"]).to eq("Bearer sk-env-key")
          expect(Canon::JsonParsing.parse(request.body)["model"])
            .to eq("env-model")
        end
      end
    end

    it "lets --provider-endpoint win over the environment" do
      with_server do |server|
        first = write("a.json", '{"a":1}')
        second = write("b.json", '{"a":2}')
        with_env("CANON_EXPLAIN_ENDPOINT" => "http://127.0.0.1:1/wrong") do
          stdout, _stderr, status = invoke(
            first, second, provider_endpoint: server.url
          )
          expect(status).to eq(1)
          expect(stdout).to eq("stub narrative\n")
          expect(server.requests.length).to eq(1)
        end
      end
    end

    it "masks --redact values before sending to the provider" do
      with_server do |server|
        first = write("a.json", '{"token":"secret-token-123"}')
        second = write("b.json", '{"token":"other-token-999"}')
        _stdout, _stderr, status = invoke(
          first, second,
          provider_endpoint: server.url,
          redact: ["secret-token-123", "other-token-999"]
        )
        expect(status).to eq(1)
        request = server.requests.first
        expect(request.body).not_to include("secret-token-123")
        expect(request.body).not_to include("other-token-999")
        expect(request.body).to include("[REDACTED]")
      end
    end

    it "reports provider failures cleanly and exits 1" do
      with_server(status: "500 Internal Server Error", body: "{}") do |server|
        first = write("a.json", '{"a":1}')
        second = write("b.json", '{"a":2}')
        with_env("CANON_EXPLAIN_API_KEY" => "sk-never-log-me") do
          stdout, stderr, status = invoke(
            first, second, provider_endpoint: server.url
          )
          expect(status).to eq(1)
          expect(stdout).to eq("")
          expect(stderr).to include("Error: explain provider returned HTTP 500")
          expect(stderr).not_to include("sk-never-log-me")
        end
      end
    end
  end

  describe "errors" do
    it "reports a missing file and exits 1" do
      first = write("a.json", '{"a":1}')
      second = File.join(temp_dir, "missing.json")
      stdout, stderr, status = invoke(first, second)
      expect(status).to eq(1)
      expect(stdout).to eq("")
      expect(stderr).to include("Error:")
      expect(stderr).to include("missing.json")
    end

    it "reports an undetectable format and exits 1" do
      first = write("a.txt", "some text")
      second = write("b.txt", "more text")
      _stdout, stderr, status = invoke(first, second)
      expect(status).to eq(1)
      expect(stderr).to include("Cannot detect format from extension '.txt'")
    end

    it "reports mismatched file formats and exits 1" do
      first = write("a.json", '{"a":1}')
      second = write("b.yaml", "a: 1\n")
      _stdout, stderr, status = invoke(first, second)
      expect(status).to eq(1)
      expect(stderr).to include("Cannot compare different formats: json vs yaml")
    end

    it "reports an unknown profile and exits 1" do
      first = write("a.json", '{"a":1}')
      second = write("b.json", '{"a":2}')
      _stdout, stderr, status = invoke(first, second, profile: "nonexistent")
      expect(status).to eq(1)
      expect(stderr).to include("Error:")
      expect(stderr).to include("Unknown match profile")
    end
  end
end
