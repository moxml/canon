# frozen_string_literal: true

require "spec_helper"
require "date"

RSpec.describe Canon::Schema::ValueComparator do
  def space(kind, timezone: nil, items: [])
    Canon::Schema::ValueSpace.new(kind: kind, timezone: timezone, items: items)
  end

  def node_for(value_space, facets: {}, name: "test")
    datatype = Canon::Schema::Datatype.new(name: name,
                                           value_space: value_space,
                                           facets: facets)
    Canon::Schema::Node.new(kind: :string, datatype: datatype,
                            facets: facets)
  end

  def compare(left, right, value_space, facets: {}, **options)
    described_class.compare(left, right, node: node_for(value_space, facets: facets),
                                         **options)
  end

  describe "numeric value spaces" do
    it "compares decimals by exact mathematical value" do
      decimal = space(:decimal)
      expect(compare("1.0", "1.00", decimal, lexical: true)).to be_equivalent
      result = compare("1.0", "1.01", decimal, lexical: true)
      expect(result.equivalent?).to be(false)
      expect(result.typed?).to be(true)
    end

    it "treats 1 and 1.0 as equal natively and applies tolerance" do
      number = space(:decimal)
      expect(compare(1, 1.0, number)).to be_equivalent
      expect(compare(1.0, 1.004, number, tolerance: 0.01)).to be_equivalent
      expect(compare(1.0, 1.0005, number,
                     tolerance: { absolute: 0.0, relative: 0.001 }))
        .to be_equivalent
      expect(compare(1.0, 1.1, number, tolerance: 0.01).equivalent?).to be(false)
    end

    it "never equates NaN and compares infinities by sign" do
      double = space(:double)
      nan = compare("NaN", "NaN", double, lexical: true)
      expect(nan.equivalent?).to be(false)
      expect(compare("INF", "+INF", double, lexical: true)).to be_equivalent
      expect(compare("INF", "-INF", double, lexical: true).equivalent?).to be(false)
    end

    it "falls back to lexical comparison for invalid numbers" do
      decimal = space(:decimal)
      result = compare("abc", "abc", decimal, lexical: true)
      expect(result.lexical_fallback?).to be(true)
      expect(result.valid1).to be(false)
      expect(result.equivalent?).to be(true)
      expect(compare("abc", "2", decimal, lexical: true).equivalent?).to be(false)
    end
  end

  describe "temporal value spaces" do
    it "normalizes timezone-aware dateTimes to instants" do
      dt = space(:date_time, timezone: :optional)
      result = compare("2000-01-01T00:00:00Z",
                       "1999-12-31T19:00:00-05:00", dt, lexical: true)
      expect(result).to be_equivalent
      local = compare("2000-01-01T00:00:00", "2000-01-01T00:00:00Z",
                      dt, lexical: true)
      expect(local.equivalent?).to be(false)
      expect(local.reason).to include("timezone")
    end

    it "enforces timezone requirements" do
      required = space(:date_time, timezone: :required)
      missing = compare("2000-01-01T00:00:00", "2000-01-01T00:00:00Z",
                        required, lexical: true)
      expect(missing.lexical_fallback?).to be(true)
      prohibited = space(:date, timezone: :prohibited)
      expect(compare("2000-01-01", "2000-01-01Z", prohibited,
                     lexical: true).lexical_fallback?).to be(true)
    end

    it "compares dates, times and durations" do
      date = space(:date, timezone: :optional)
      time = space(:time, timezone: :optional)
      duration = space(:duration)
      expect(compare("2000-01-01", "2000-01-01", date, lexical: true))
        .to be_equivalent
      expect(compare("13:20:00-05:00", "18:20:00Z", time, lexical: true))
        .to be_equivalent
      expect(compare("P1Y", "P12M", duration, lexical: true)).to be_equivalent
      expect(compare("PT1H", "PT60M", duration, lexical: true)).to be_equivalent
      expect(compare("P1D", "PT24H", duration, lexical: true)).to be_equivalent
    end

    it "handles TOML and Ruby temporal objects" do
      dt = space(:date_time, timezone: :optional)
      utc = Canon::Toml::Datetime.new(kind: :offset, year: 1979, month: 5,
                                      day: 27, hour: 7, minute: 32,
                                      second: 0, offset_seconds: 0)
      plus = Canon::Toml::Datetime.new(kind: :offset, year: 1979, month: 5,
                                       day: 27, hour: 8, minute: 32,
                                       second: 0, offset_seconds: 3600)
      local = Canon::Toml::Datetime.new(kind: :local, year: 1979, month: 5,
                                        day: 27, hour: 7, minute: 32,
                                        second: 0)
      expect(compare(utc, plus, dt)).to be_equivalent
      expect(compare(utc, local, dt).equivalent?).to be(false)
      expect(compare(Date.new(2027, 1, 1), "2027-01-01",
                     space(:date))).to be_equivalent
      expect(compare(Time.utc(2027, 1, 1, 10, 0, 0),
                     "2027-01-01T10:00:00Z", dt)).to be_equivalent
    end
  end

  describe "string, binary and URI value spaces" do
    it "applies Unicode normalization and whitespace facets" do
      string = space(:string)
      decomposed = "cafe\u0301"
      composed = "caf\u00e9"
      expect(compare(decomposed, composed, string).equivalent?).to be(false)
      expect(compare(decomposed, composed, string,
                     unicode_normalization: :nfc)).to be_equivalent
      token = space(:token)
      expect(compare(" a   b ", "a b", token, lexical: true)).to be_equivalent
      normalized = space(:normalized_string)
      expect(compare("a\tb", "a b", normalized, lexical: true)).to be_equivalent
    end

    it "compares booleans, QName, URI, base64 and hex" do
      bool = space(:boolean)
      expect(compare("1", "true", bool, lexical: true)).to be_equivalent
      expect(compare(true, false, bool)).not_to be_equivalent
      qname = space(:qname)
      ns = { "a" => "urn:x", "b" => "urn:x" }
      expect(compare("a:item", "b:item", qname, lexical: true,
                                                namespaces: ns))
        .to be_equivalent
      uri = space(:any_uri)
      expect(compare("HTTP://Example.COM:80/a%2fb",
                     "http://example.com/a%2Fb", uri, lexical: true))
        .to be_equivalent
      base64 = space(:base64_binary)
      expect(compare("YWJj", "Y W J j", base64, lexical: true)).to be_equivalent
      hex = space(:hex_binary)
      expect(compare("ABcd", "abcd", hex, lexical: true)).to be_equivalent
    end

    it "compares list and union value spaces" do
      list = space(:list, items: [space(:token)])
      expect(compare("a  b", "a b", list, lexical: true)).to be_equivalent
      expect(compare("a b", "a c", list, lexical: true).equivalent?).to be(false)
      union = space(:union, items: [space(:integer), space(:string)])
      expect(compare("1", "01", union, lexical: true)).to be_equivalent
      expect(compare("x", "x", union, lexical: true)).to be_equivalent
    end
  end

  describe "validation and facets" do
    it "reports lexical, enum and facet violations" do
      decimal = node_for(space(:decimal),
                         facets: { minimum: 1, maximum: 10 })
      issues = described_class.validate_lexical("0.5", decimal)
      expect(issues.map(&:first)).to include(:minimum)
      string = node_for(space(:string),
                        facets: { minLength: 2, maxLength: 4,
                                  pattern: "^[a-z]+$" })
      issues = described_class.validate_lexical("A", string)
      expect(issues.map(&:first)).to include(:minLength, :pattern)
      enum_node = Canon::Schema::Node.new(kind: :string,
                                          enum: %w[a b],
                                          datatype: Canon::Schema::Datatype.new(
                                            name: "xs:string",
                                            value_space: space(:string),
                                          ))
      expect(described_class.validate_lexical("c", enum_node).map(&:first))
        .to include(:enum)
      expect(described_class.validate_lexical("abc", string)).to be_empty
    end
  end
end
