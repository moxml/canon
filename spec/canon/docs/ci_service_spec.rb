# frozen_string_literal: true

require "spec_helper"
require "yaml"

# Review gate for the CI and service surface (moxml/canon#483): the
# HTTP API reference and the CI integration guide cover every route,
# error code, action input, hook id and CLI flag the implementation
# exposes, and the container/CI files keep their contracts.
RSpec.describe "CI and service surface document review" do
  let(:root) { File.expand_path("../../..", __dir__) }
  let(:http_api_doc) { File.read(File.join(root, "docs/interfaces/http-api/index.adoc")) }
  let(:ci_doc) { File.read(File.join(root, "docs/guides/ci-integration.adoc")) }
  let(:readme) { File.read(File.join(root, "README.adoc")) }
  let(:action) do
    YAML.safe_load_file(File.join(root, ".github/actions/canon/action.yml"))
  end
  let(:hooks) do
    YAML.safe_load_file(File.join(root, ".pre-commit-hooks.yaml"))
  end
  let(:api) { Canon::Server::Api }
  let(:http) { Canon::Server::Http }

  describe "HTTP API reference" do
    it "exists with its front matter and covers every route" do
      expect(http_api_doc).to start_with("---\nlayout: default\ntitle: HTTP API")
      api::ROUTES.each_key do |route|
        expect(http_api_doc).to include(route), "HTTP API doc misses route #{route}"
      end
      expect(http_api_doc).to include("canon serve")
    end

    it "documents every error code and status" do
      (api::ERROR_CODES + http::ERROR_CODES).each do |code|
        expect(http_api_doc).to include("`#{code}`"),
                                "HTTP API doc misses error code #{code}"
      end
      http::STATUS_TEXT.each_key do |status|
        expect(http_api_doc).to include("`#{status}`"),
                                "HTTP API doc misses status #{status}"
      end
    end

    it "documents the difference object fields and option values" do
      api::DIFFERENCE_FIELDS.each do |field|
        expect(http_api_doc).to include("`#{field}`")
      end
      (api::CANONICALIZE_FORMATS + api::DIFF_FORMATS + api::MERGE_FORMATS +
        api::PATCH_FORMATS).uniq.each do |format|
        expect(http_api_doc).to include("`#{format}`")
      end
      (api::CANONICALIZE_MODES + api::INDENT_TYPES + api::CONFLICT_STYLES +
        api::DIFF_ALGORITHMS + api::DIFF_PREPROCESSING).uniq.each do |value|
        expect(http_api_doc).to include("`#{value}`")
      end
      %w[strict rendered spec_friendly content_only].each do |profile|
        expect(http_api_doc).to include("`#{profile}`")
      end
      %w[with_comments indent_type marker_size conflict_style
         preprocessing --host --port --max-size --timeout].each do |token|
        expect(http_api_doc).to include(token)
      end
    end

    it "documents the serve defaults and limits" do
      expect(Canon::Server::DEFAULT_HOST).to eq("127.0.0.1")
      expect(Canon::Server::DEFAULT_PORT).to eq(4567)
      expect(Canon::Server::DEFAULT_MAX_SIZE).to eq(5_242_880)
      expect(Canon::Server::DEFAULT_TIMEOUT).to eq(30)
      %w[127.0.0.1 4567 5242880 30].each do |value|
        expect(http_api_doc).to include("`#{value}`")
      end
      expect(http_api_doc).to include("CANON_MAX_NODE_COUNT")
      expect(http_api_doc).to include("CANON_MAX_FILE_SIZE")
      expect(http_api_doc).to include("Connection: close")
    end

    it "covers the container recipe and the related issues" do
      expect(http_api_doc).to include("Dockerfile")
      expect(http_api_doc).to include("docker build -t canon:latest .")
      expect(http_api_doc).to include("docker run --rm -p 4567:4567 canon:latest")
      expect(http_api_doc).to include("#453")
      expect(http_api_doc).to include("#454")
    end
  end

  describe "CI integration guide" do
    it "exists with its front matter and covers the action surface" do
      expect(ci_doc).to start_with("---\ntitle: CI and Service Integration")
      action["inputs"].each_key do |input|
        expect(ci_doc).to include("`#{input}`"),
                          "CI guide misses action input #{input}"
      end
      action["outputs"].each_key do |output|
        expect(ci_doc).to include("`#{output}`"),
                          "CI guide misses action output #{output}"
      end
      expect(ci_doc).to include("uses: moxml/canon/.github/actions/canon@")
      expect(ci_doc).to include("output-format")
      expect(ci_doc).to include("canon-report/report")
      expect(ci_doc).to include("github/codeql-action/upload-sarif@v3")
      expect(ci_doc).to include("canon-action-demo.yml")
      expect(ci_doc).to include("examples/ci/")
    end

    it "documents every pre-commit hook and the manifest recipe" do
      hooks.each do |hook|
        expect(ci_doc).to include("id: #{hook['id']}")
        expect(ci_doc).to include("`#{hook['id']}`")
      end
      expect(ci_doc).to include(".pre-commit-config.yaml")
      expect(ci_doc).to include(".canon-digests")
      expect(ci_doc).to include("CANON_BIN")
      expect(ci_doc).to include("CANON_DIGEST_MANIFEST")
      expect(ci_doc).to include("canon digest")
    end

    it "documents the container recipe and the related issues" do
      expect(ci_doc).to include("docker build -t canon:latest .")
      expect(ci_doc).to include("docker run --rm -p 4567:4567 canon:latest")
      expect(ci_doc).to include("canon serve")
      expect(ci_doc).to include("#453")
      expect(ci_doc).to include("#454")
    end
  end

  describe "navigation and README" do
    it "links the new pages from the indexes and CLI references" do
      interfaces = File.read(File.join(root, "docs/interfaces/index.adoc"))
      expect(interfaces).to include("link:http-api/")
      guides = File.read(File.join(root, "docs/guides/index.adoc"))
      expect(guides).to include("link:ci-integration[")
      cli_options = File.read(File.join(root, "docs/reference/cli-options.adoc"))
      expect(cli_options).to include("canon serve")
      cli_index = File.read(File.join(root, "docs/interfaces/cli/index.adoc"))
      expect(cli_index).to include("canon serve")
    end

    it "carries the CI, pre-commit and serve recipes in the README" do
      %w[.github/actions/canon canon-format-check canon-digest-check
         .pre-commit-hooks.yaml canon\ serve Dockerfile].each do |token|
        expect(readme).to include(token)
      end
    end
  end

  describe "container and CI files" do
    let(:dockerfile) { File.read(File.join(root, "Dockerfile")) }
    let(:ci_workflow) do
      File.read(File.join(root, ".github/workflows/ci-service.yml"))
    end
    let(:demo_workflow) do
      File.read(File.join(root, ".github/workflows/canon-action-demo.yml"))
    end

    it "keeps the Dockerfile contract" do
      expect(dockerfile).to include("FROM ruby:3.4-slim AS build")
      expect(dockerfile).to include("FROM ruby:3.4-slim\n")
      expect(dockerfile).to include("gem build canon.gemspec")
      expect(dockerfile).to include("gem install /tmp/canon.gem")
      expect(dockerfile).to include('ENTRYPOINT ["canon"]')
      expect(dockerfile).to include(
        'CMD ["serve", "--host", "0.0.0.0", "--port", "4567"]',
      )
      expect(dockerfile).to include("EXPOSE 4567")
      expect(dockerfile).to include("USER canon")
      expect(dockerfile).to include("org.opencontainers.image.source")
    end

    it "wires the server specs and the container smoke test into CI" do
      parsed = YAML.safe_load(ci_workflow)
      expect(parsed["jobs"].keys).to eq(%w[specs container])
      expect(ci_workflow).to include("spec/canon/server")
      expect(ci_workflow).to include("spec/canon/ci")
      expect(ci_workflow).to include("spec/canon/docs/ci_service_spec.rb")
      expect(ci_workflow).to include("docker build -t canon:ci .")
      expect(ci_workflow).to include("docker run --rm canon:ci --help")
      expect(ci_workflow).to include("/health")
      expect(ci_workflow).to include("/v1/digest")
      expect(ci_workflow).to include("docker rm -f canon-ci")
    end

    it "demonstrates the composite action in a workflow" do
      parsed = YAML.safe_load(demo_workflow)
      steps = parsed["jobs"]["demo"]["steps"]
      uses = steps.select { |step| step.key?("uses") }
        .map { |step| step["uses"] }
      expect(uses.count("./.github/actions/canon")).to eq(3)
      expect(demo_workflow).to include("gem build canon.gemspec")
      expect(demo_workflow).to include("install: 'false'")
    end
  end
end
