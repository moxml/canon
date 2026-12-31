# frozen_string_literal: true

require "spec_helper"
require "canon/server"

RSpec.describe Canon::Server::Api do
  subject(:api) { described_class.new }

  def build_request(method, path, body = nil, content_type: "application/json")
    body_text = if body.nil?
                  ""
                elsif body.is_a?(String)
                  body
                else
                  Canon::JsonParsing.generate(body)
                end
    headers = content_type.nil? ? {} : { "content-type" => content_type }
    Canon::Server::Http::Request.new(
      method: method, path: path, headers: headers, body: body_text,
    )
  end

  def call(method, path, body = nil, content_type: "application/json")
    response = api.call(build_request(method, path, body,
                                      content_type: content_type))
    parsed = response.body.empty? ? nil : Canon::JsonParsing.parse(response.body)
    [response.status, parsed, response]
  end

  def error_code(parsed)
    parsed["error"]["code"]
  end

  describe "GET /health" do
    it "reports status, service name and version" do
      status, body, response = call("GET", "/health")
      expect(status).to eq(200)
      expect(body).to eq(
        "status" => "ok",
        "service" => "canon",
        "version" => Canon::VERSION,
      )
      expect(response.headers["Content-Type"])
        .to eq("application/json; charset=utf-8")
      expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
    end
  end

  describe "routing errors" do
    it "answers an unknown path with 404 not_found" do
      status, body, = call("GET", "/v1/unknown")
      expect(status).to eq(404)
      expect(error_code(body)).to eq("not_found")
    end

    it "answers a wrong method with 405 and the Allow header" do
      status, body, response = call("GET", "/v1/digest")
      expect(status).to eq(405)
      expect(error_code(body)).to eq("method_not_allowed")
      expect(response.headers["Allow"]).to eq("POST")
    end

    it "allows only GET on /health" do
      status, body, response = call("POST", "/health", {})
      expect(status).to eq(405)
      expect(body["error"]["message"]).to include("POST")
      expect(response.headers["Allow"]).to eq("GET")
    end

    it "rejects PUT on /v1/diff" do
      status, body, response = call("PUT", "/v1/diff", {})
      expect(status).to eq(405)
      expect(error_code(body)).to eq("method_not_allowed")
      expect(response.headers["Allow"]).to eq("POST")
    end
  end

  describe "request body validation" do
    it "rejects malformed JSON with 400 invalid_json" do
      status, body, = call("POST", "/v1/digest", "{not json")
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_json")
    end

    it "rejects an empty body with 400 invalid_json" do
      status, body, = call("POST", "/v1/digest", "")
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_json")
    end

    it "rejects a non-object JSON body with 400 invalid_request" do
      status, body, = call("POST", "/v1/digest", "[1,2]")
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("JSON object")
    end

    it "rejects a non-JSON Content-Type with 415" do
      status, body, = call("POST", "/v1/digest", "{}",
                           content_type: "text/plain")
      expect(status).to eq(415)
      expect(error_code(body)).to eq("unsupported_media_type")
    end

    it "accepts application/json with parameters and +json types" do
      payload = { "content" => "<a/>", "format" => "xml" }
      status, = call("POST", "/v1/digest", payload,
                     content_type: "application/json; charset=utf-8")
      expect(status).to eq(200)
      status, = call("POST", "/v1/digest", payload,
                     content_type: "application/example+json")
      expect(status).to eq(200)
    end

    it "accepts a request without a Content-Type header" do
      status, = call("POST", "/v1/digest",
                     { "content" => "<a/>", "format" => "xml" },
                     content_type: nil)
      expect(status).to eq(200)
    end

    it "rejects unknown fields" do
      status, body, = call("POST", "/v1/digest",
                           { "content" => "<a/>", "format" => "xml",
                             "extra" => 1 })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("extra")
    end
  end

  describe "POST /v1/canonicalize" do
    it "canonicalizes XML to the library canonical form" do
      input = '<root z="1" a="2"><b>2</b><a>1</a></root>'
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => input, "format" => "xml" })
      expect(status).to eq(200)
      expect(body["format"]).to eq("xml")
      expect(body["mode"]).to eq("c14n")
      expect(body["content"]).to eq(Canon.format(input, :xml))
    end

    it "canonicalizes JSON and YAML to the library canonical form" do
      json = '{"z":3,"a":1}'
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => json, "format" => "json" })
      expect(status).to eq(200)
      expect(body["content"]).to eq(Canon.format(json, :json))

      yaml = "z: 3\na: 1\n"
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => yaml, "format" => "yaml" })
      expect(status).to eq(200)
      expect(body["content"]).to eq(Canon.format(yaml, :yaml))
    end

    it "canonicalizes HTML" do
      html = "<html><body><p>a</p></body></html>"
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => html, "format" => "html" })
      expect(status).to eq(200)
      expect(body["content"]).to eq(Canon.format(html, :html))
    end

    it "pretty-prints XML with the requested indent and indent type" do
      input = "<root><a>1</a></root>"
      expected = Canon::PrettyPrinter::Xml.new(
        indent: 4, indent_type: "tab",
      ).format(input)
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => input, "format" => "xml",
                             "mode" => "pretty", "indent" => 4,
                             "indent_type" => "tab" })
      expect(status).to eq(200)
      expect(body["mode"]).to eq("pretty")
      expect(body["content"]).to eq(expected)
    end

    it "pretty-prints JSON and YAML" do
      json = '{"b":2,"a":1}'
      expected = Canon::PrettyPrinter::Json.new(indent: 2).format(json)
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => json, "format" => "json",
                             "mode" => "pretty" })
      expect(status).to eq(200)
      expect(body["content"]).to eq(expected)

      yaml = "b: 2\na: 1\n"
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => yaml, "format" => "yaml",
                             "mode" => "pretty" })
      expect(status).to eq(200)
      expect(body["content"]).to eq(Canon.format(yaml, :yaml))
    end

    it "keeps XML comments when with_comments is true" do
      input = "<a><!-- keep me --><b/></a>"
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => input, "format" => "xml",
                             "with_comments" => true })
      expect(status).to eq(200)
      expect(body["content"]).to include("<!-- keep me -->")
      expect(body["content"])
        .to eq(Canon::Xml::C14n.canonicalize(input, with_comments: true))
    end

    it "rejects with_comments outside XML c14n" do
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => "{}", "format" => "json",
                             "with_comments" => true })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")

      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => "<a/>", "format" => "xml",
                             "mode" => "pretty", "with_comments" => true })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
    end

    it "rejects pretty mode for html4/html5" do
      status, body, = call("POST", "/v1/canonicalize",
                           { "content" => "<html><body/></html>",
                             "format" => "html4", "mode" => "pretty" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("Pretty")
    end

    it "validates content, format, mode, indent, indent_type and with_comments" do
      cases = [
        [{ "format" => "xml" }, "content"],
        [{ "content" => 1, "format" => "xml" }, "content"],
        [{ "content" => "<a/>" }, "format"],
        [{ "content" => "<a/>", "format" => "cbor" }, "format"],
        [{ "content" => "<a/>", "format" => "xml", "mode" => "raw" }, "mode"],
        [{ "content" => "<a/>", "format" => "xml", "indent" => 0 }, "indent"],
        [{ "content" => "<a/>", "format" => "xml", "indent" => 17 }, "indent"],
        [{ "content" => "<a/>", "format" => "xml", "indent" => "2" }, "indent"],
        [{ "content" => "<a/>", "format" => "xml", "mode" => "pretty",
           "indent_type" => "tabs" }, "indent_type"],
        [{ "content" => "<a/>", "format" => "xml",
           "with_comments" => "yes" }, "with_comments"],
      ]
      cases.each do |payload, field|
        status, body, = call("POST", "/v1/canonicalize", payload)
        expect(status).to eq(400), "expected 400 for #{payload.inspect}"
        expect(error_code(body)).to eq("invalid_request")
        expect(body["error"]["message"]).to include(field)
      end
    end

    it "reports malformed documents as 400 invalid_document" do
      [
        ["<a>", "xml"],
        ["{bad", "json"],
        ["a: [", "yaml"],
      ].each do |content, format|
        status, body, = call("POST", "/v1/canonicalize",
                             { "content" => content, "format" => format })
        expect(status).to eq(400), "expected 400 for #{format}: #{content}"
        expect(error_code(body)).to eq("invalid_document")
      end
    end
  end

  describe "POST /v1/digest" do
    it "returns the canonical digest of XML, JSON and YAML" do
      xml = "<a z=\"1\" a=\"2\"/>"
      status, body, = call("POST", "/v1/digest",
                           { "content" => xml, "format" => "xml" })
      expect(status).to eq(200)
      expect(body).to eq(
        "format" => "xml",
        "algorithm" => "sha256",
        "digest" => Canon.digest(xml, :xml),
      )

      json = '{"b":2,"a":1}'
      status, body, = call("POST", "/v1/digest",
                           { "content" => json, "format" => "json" })
      expect(status).to eq(200)
      expect(body["digest"]).to eq(Canon.digest(json, :json))
    end

    it "honors the algorithm option" do
      xml = "<a/>"
      status, body, = call("POST", "/v1/digest",
                           { "content" => xml, "format" => "xml",
                             "algorithm" => "sha512" })
      expect(status).to eq(200)
      expect(body["algorithm"]).to eq("sha512")
      expect(body["digest"])
        .to eq(Canon.digest(xml, :xml, algorithm: "sha512"))
    end

    it "rejects an unsupported algorithm" do
      status, body, = call("POST", "/v1/digest",
                           { "content" => "<a/>", "format" => "xml",
                             "algorithm" => "nope" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("nope")
    end

    it "rejects a non-string algorithm and unknown fields" do
      status, body, = call("POST", "/v1/digest",
                           { "content" => "<a/>", "format" => "xml",
                             "algorithm" => 256 })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("algorithm")

      status, body, = call("POST", "/v1/digest",
                           { "content" => "<a/>", "format" => "xml",
                             "verbose" => true })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
    end

    it "rejects malformed XML even though the digest lane is lenient" do
      status, body, = call("POST", "/v1/digest",
                           { "content" => "<a><b></a>", "format" => "xml" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_document")
    end

    it "rejects malformed JSON" do
      status, body, = call("POST", "/v1/digest",
                           { "content" => "{bad", "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_document")
    end
  end

  describe "POST /v1/diff" do
    it "reports equivalent XML documents with no differences" do
      status, body, = call("POST", "/v1/diff",
                           { "left" => "<a><b>1</b></a>",
                             "right" => "<a><b>1</b></a>",
                             "format" => "xml" })
      expect(status).to eq(200)
      expect(body).to eq(
        "equivalent" => true,
        "format" => "xml",
        "algorithm" => "dom",
        "profile" => nil,
        "differences" => [],
      )
    end

    it "reports XML text differences with the uniform difference shape" do
      status, body, = call("POST", "/v1/diff",
                           { "left" => "<root><a>1</a></root>",
                             "right" => "<root><a>2</a></root>",
                             "format" => "xml" })
      expect(status).to eq(200)
      expect(body["equivalent"]).to be(false)
      expect(body["differences"].length).to eq(1)
      diff = body["differences"].first
      expect(diff.keys).to match_array(described_class::DIFFERENCE_FIELDS)
      expect(diff["dimension"]).to eq("text_content")
      expect(diff["normative"]).to be(true)
      expect(diff["formatting"]).to be(false)
      expect(diff["before"]).to eq("1")
      expect(diff["after"]).to eq("2")
      expect(diff["path"]).to include("/root[0]/a[0]")
      expect(diff["reason"]).to include("1")
    end

    it "reports JSON differences with value before/after" do
      status, body, = call("POST", "/v1/diff",
                           { "left" => '{"a":1}', "right" => '{"a":2}',
                             "format" => "json" })
      expect(status).to eq(200)
      expect(body["equivalent"]).to be(false)
      diff = body["differences"].first
      expect(diff.keys).to match_array(described_class::DIFFERENCE_FIELDS)
      expect(diff["dimension"]).to be_nil
      expect(diff["reason"]).to eq("primitives differ")
      expect(diff["path"]).to eq("a")
      expect(diff["before"]).to eq(1)
      expect(diff["after"]).to eq(2)
      expect(diff["normative"]).to be(true)
    end

    it "reports YAML differences" do
      status, body, = call("POST", "/v1/diff",
                           { "left" => "a: 1\n", "right" => "a: 2\n",
                             "format" => "yaml" })
      expect(status).to eq(200)
      expect(body["equivalent"]).to be(false)
      expect(body["differences"].first["path"]).to eq("a")
      expect(body["differences"].first["before"]).to eq(1)
      expect(body["differences"].first["after"]).to eq(2)
    end

    it "compares HTML documents" do
      status, body, = call("POST", "/v1/diff",
                           { "left" => "<html><body><p>a</p></body></html>",
                             "right" => "<html><body><p>b</p></body></html>",
                             "format" => "html" })
      expect(status).to eq(200)
      expect(body["equivalent"]).to be(false)
      expect(body["differences"]).not_to be_empty
    end

    it "passes the profile through to the comparison" do
      left = "<root> <a>1</a> </root>"
      right = "<root><a>1</a></root>"
      status, body, = call("POST", "/v1/diff",
                           { "left" => left, "right" => right,
                             "format" => "xml",
                             "profile" => "spec_friendly" })
      expect(status).to eq(200)
      expect(body["profile"]).to eq("spec_friendly")
      expect(body["equivalent"]).to be(true)
      expected = Canon::Comparison.equivalent?(
        left, right, verbose: true, format: :xml,
                     match_profile: :spec_friendly
      )
      expect(body["equivalent"]).to eq(expected.equivalent?)
    end

    it "validates the profile for the document format" do
      status, body, = call("POST", "/v1/diff",
                           { "left" => "{}", "right" => "{}",
                             "format" => "json", "profile" => "rendered" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("spec_friendly")

      status, body, = call("POST", "/v1/diff",
                           { "left" => "<a/>", "right" => "<a/>",
                             "format" => "xml", "profile" => "nonsense" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
    end

    it "supports the semantic algorithm" do
      status, body, = call("POST", "/v1/diff",
                           { "left" => "<root><a>1</a></root>",
                             "right" => "<root><b>1</b></root>",
                             "format" => "xml", "algorithm" => "semantic" })
      expect(status).to eq(200)
      expect(body["algorithm"]).to eq("semantic")
      expect(body["equivalent"]).to be(false)
      expect(body["differences"]).not_to be_empty
    end

    it "supports preprocessing and validates options" do
      status, = call("POST", "/v1/diff",
                     { "left" => "<a>1</a>", "right" => "<a> 1 </a>",
                       "format" => "xml",
                       "preprocessing" => "normalize" })
      expect(status).to eq(200)

      status, body, = call("POST", "/v1/diff",
                           { "left" => "<a/>", "right" => "<a/>",
                             "format" => "xml",
                             "preprocessing" => "bogus" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")

      status, body, = call("POST", "/v1/diff",
                           { "left" => "<a/>", "right" => "<a/>",
                             "format" => "xml", "algorithm" => "bogus" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
    end

    it "rejects malformed documents and missing fields" do
      status, body, = call("POST", "/v1/diff",
                           { "left" => "<a>", "right" => "<a/>",
                             "format" => "xml" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_document")

      status, body, = call("POST", "/v1/diff",
                           { "left" => "{bad", "right" => "{}",
                             "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_document")

      status, body, = call("POST", "/v1/diff",
                           { "left" => "<a/>", "format" => "xml" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("right")
    end

    it "rejects unsupported formats" do
      status, body, = call("POST", "/v1/diff",
                           { "left" => "a", "right" => "b",
                             "format" => "html4" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("format")
    end
  end

  describe "POST /v1/merge" do
    it "merges clean JSON edits" do
      base = '{"a":1,"b":2}'
      ours = '{"a":9,"b":2}'
      theirs = '{"a":1,"b":8}'
      status, body, = call("POST", "/v1/merge",
                           { "base" => base, "ours" => ours,
                             "theirs" => theirs, "format" => "json" })
      expect(status).to eq(200)
      expect(body).to eq(
        "format" => "json",
        "clean" => true,
        "merged" => Canon.merge(base, ours, theirs, format: :json).render,
        "conflicts" => [],
      )
    end

    it "reports conflicts with pointers and reasons" do
      status, body, = call("POST", "/v1/merge",
                           { "base" => '{"a":1}', "ours" => '{"a":2}',
                             "theirs" => '{"a":3}', "format" => "json" })
      expect(status).to eq(200)
      expect(body["clean"]).to be(false)
      expect(body["merged"]).to eq('{"a":2}')
      expect(body["conflicts"]).to eq(
        [{ "path" => "/a", "reason" => "value",
           "base" => 1, "ours" => 2, "theirs" => 3 }],
      )
    end

    it "renders conflict markers with marker_size" do
      status, body, = call("POST", "/v1/merge",
                           { "base" => '{"a":1}', "ours" => '{"a":2}',
                             "theirs" => '{"a":3}', "format" => "json",
                             "conflict_style" => "markers",
                             "marker_size" => 4 })
      expect(status).to eq(200)
      expect(body["merged"]).to include("<<<< ours \"/a\" (value)")
      expect(body["merged"]).to include(">>>> theirs")
    end

    it "merges YAML documents" do
      status, body, = call("POST", "/v1/merge",
                           { "base" => "a: 1\nb: 2\n",
                             "ours" => "a: 9\nb: 2\n",
                             "theirs" => "a: 1\nb: 8\n",
                             "format" => "yaml" })
      expect(status).to eq(200)
      expect(body["clean"]).to be(true)
      expect(body["merged"]).to eq("---\na: 9\nb: 8\n")
    end

    it "rejects unsupported formats, styles and marker sizes" do
      base = { "base" => "{}", "ours" => "{}", "theirs" => "{}" }
      [
        base.merge("format" => "xml"),
        base.merge("format" => "json", "conflict_style" => "json"),
        base.merge("format" => "json", "marker_size" => 0),
        base.merge("format" => "json", "marker_size" => "7"),
      ].each do |payload|
        status, body, = call("POST", "/v1/merge", payload)
        expect(status).to eq(400), "expected 400 for #{payload.inspect}"
        expect(error_code(body)).to eq("invalid_request")
      end
    end

    it "rejects malformed documents and missing fields" do
      status, body, = call("POST", "/v1/merge",
                           { "base" => "{bad", "ours" => "{}",
                             "theirs" => "{}", "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_document")

      status, body, = call("POST", "/v1/merge",
                           { "base" => "{}", "ours" => "{}",
                             "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("theirs")
    end
  end

  describe "POST /v1/patch" do
    it "generates an RFC 6902 JSON Patch" do
      from = '{"a":1,"b":2}'
      to = '{"a":3}'
      status, body, = call("POST", "/v1/patch",
                           { "from" => from, "to" => to, "format" => "json" })
      expect(status).to eq(200)
      expect(body["operation"]).to eq("generate")
      expect(body["format"]).to eq("json")
      expect(body["patch"]).to eq(Canon::Patch.generate(from, to, format: :json))
    end

    it "generates an RFC 5261 XML diff document" do
      from = "<doc><a>1</a></doc>"
      to = "<doc><a>2</a></doc>"
      status, body, = call("POST", "/v1/patch",
                           { "from" => from, "to" => to, "format" => "xml" })
      expect(status).to eq(200)
      expect(body["patch"]).to be_a(String)
      expect(body["patch"]).to include("<diff")
      expect(body["patch"]).to eq(Canon::Patch.generate(from, to, format: :xml))
    end

    it "applies a JSON Patch given as an array" do
      document = '{"a":1,"b":2}'
      patch = [{ "op" => "replace", "path" => "/a", "value" => 9 }]
      status, body, = call("POST", "/v1/patch",
                           { "document" => document, "patch" => patch,
                             "format" => "json" })
      expect(status).to eq(200)
      expect(body["operation"]).to eq("apply")
      expect(body["document"])
        .to eq(Canon::Patch.apply(document, patch, format: :json))
    end

    it "applies a JSON Patch given as JSON text" do
      document = '{"a":1}'
      patch = '[{"op":"replace","path":"/a","value":9}]'
      status, body, = call("POST", "/v1/patch",
                           { "document" => document, "patch" => patch,
                             "format" => "json" })
      expect(status).to eq(200)
      expect(body["document"])
        .to eq(Canon::Patch.apply(document, patch, format: :json))
    end

    it "round-trips an XML patch" do
      from = "<doc><a>1</a></doc>"
      to = "<doc><a>2</a></doc>"
      generated = Canon::Patch.generate(from, to, format: :xml)
      status, body, = call("POST", "/v1/patch",
                           { "document" => from, "patch" => generated,
                             "format" => "xml" })
      expect(status).to eq(200)
      expect(body["document"]).to eq(Canon::Patch.apply(from, generated,
                                                        format: :xml))
    end

    it "answers a failed patch application with 422 patch_failed" do
      status, body, = call("POST", "/v1/patch",
                           { "document" => "{}",
                             "patch" => [{ "op" => "remove", "path" => "/a" }],
                             "format" => "json" })
      expect(status).to eq(422)
      expect(error_code(body)).to eq("patch_failed")
      expect(body["error"]["message"]).to include("/a")
    end

    it "rejects malformed patch documents" do
      status, body, = call("POST", "/v1/patch",
                           { "document" => "{}", "patch" => "{not json",
                             "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_json")

      status, body, = call("POST", "/v1/patch",
                           { "document" => "<a/>",
                             "patch" => ["<diff/>"], "format" => "xml" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")

      status, body, = call("POST", "/v1/patch",
                           { "document" => "{}", "patch" => 42,
                             "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")

      status, body, = call("POST", "/v1/patch",
                           { "document" => "<a/>",
                             "patch" => "<diff><bogus/></diff>",
                             "format" => "xml" })
      expect(status).to eq(422)
      expect(error_code(body)).to eq("patch_failed")
    end

    it "rejects ambiguous or incomplete patch requests" do
      status, body, = call("POST", "/v1/patch",
                           { "from" => "{}", "to" => "{}",
                             "document" => "{}",
                             "patch" => [], "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("not both")

      status, body, = call("POST", "/v1/patch", { "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")

      status, body, = call("POST", "/v1/patch",
                           { "from" => "{}", "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("to")

      status, body, = call("POST", "/v1/patch",
                           { "document" => "{}", "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
      expect(body["error"]["message"]).to include("patch")
    end

    it "rejects malformed source documents and unsupported formats" do
      status, body, = call("POST", "/v1/patch",
                           { "from" => "{bad", "to" => "{}",
                             "format" => "json" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_document")

      status, body, = call("POST", "/v1/patch",
                           { "from" => "a", "to" => "b",
                             "format" => "html" })
      expect(status).to eq(400)
      expect(error_code(body)).to eq("invalid_request")
    end
  end

  describe "documented surface constants" do
    it "publishes the routes, fields and error codes the docs gate reads" do
      expect(described_class::ROUTES.keys).to eq(
        ["GET /health", "POST /v1/canonicalize", "POST /v1/digest",
         "POST /v1/diff", "POST /v1/merge", "POST /v1/patch"],
      )
      expect(described_class::ALLOWED_METHODS).to eq(
        "/health" => ["GET"],
        "/v1/canonicalize" => ["POST"],
        "/v1/digest" => ["POST"],
        "/v1/diff" => ["POST"],
        "/v1/merge" => ["POST"],
        "/v1/patch" => ["POST"],
      )
      expect(described_class::ERROR_CODES).to include(
        "invalid_request", "invalid_json", "invalid_document", "not_found",
        "method_not_allowed", "unsupported_media_type", "payload_too_large",
        "patch_failed", "processing_error", "internal_error"
      )
      expect(Canon::Server::Http::ERROR_CODES).to include(
        "bad_request", "invalid_encoding", "request_timeout",
        "length_required", "payload_too_large", "header_too_large",
        "not_implemented"
      )
    end
  end
end
