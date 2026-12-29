# frozen_string_literal: true

require "stringio"
require_relative "generator"
require_relative "ledger"

module CanonFuzz
  # Runs the differential properties over generated cases and records
  # per-property/format counts, ledgered findings, and live failures.
  class Harness
    PROPERTIES = %w[
      engine_lane formatter_idempotency determinism streaming_digest
      comparator_verdict
    ].freeze

    STREAMING_FORMATS = %i[xml json yaml].freeze
    ALL_FORMATS = %i[xml json yaml html].freeze

    attr_reader :seed, :iterations, :case_index, :properties

    def initialize(seed:, iterations:, case_index: nil, properties: nil)
      @seed = Integer(seed)
      @iterations = Integer(iterations)
      @case_index =
        if case_index.nil? || case_index.to_s.empty?
          nil
        else
          Integer(case_index)
        end
      @properties = normalize_properties(properties)
    end

    def run
      result = {
        seed: seed,
        iterations: iterations,
        case_index: case_index,
        environment: environment_info,
        properties: {},
        ledger: Ledger::ENTRIES,
        failures: [],
      }
      properties.each do |property|
        case property
        when "engine_lane" then run_engine_lane(result)
        when "formatter_idempotency" then run_formatter_idempotency(result)
        when "determinism" then run_determinism(result)
        when "streaming_digest" then run_streaming_digest(result)
        when "comparator_verdict" then run_comparator_verdict(result)
        end
      end
      result
    end

    def self.describe_failures(result)
      result[:failures].map do |failure|
        lines = []
        lines << "FAIL #{failure[:property]}/#{failure[:format]} " \
                 "seed=#{failure[:seed]} case=#{failure[:index]} " \
                 "(#{failure[:kind]})"
        lines << "  features: #{failure[:features].inspect}"
        lines << "  message: #{failure[:message]}"
        lines << "  input: #{failure[:input].inspect}"
        lines << "  input_base64: #{failure[:input_base64]}"
        lines << "  reproduce: #{failure[:reproduce]}"
        lines << "  details: #{failure[:details].inspect}" if failure[:details]
        lines.join("\n")
      end.join("\n\n")
    end

    private

    def normalize_properties(list)
      return PROPERTIES.dup if list.nil? || list.empty?

      selected =
        if list.is_a?(String)
          list.split(",")
        else
          Array(list)
        end
      selected = selected.map { |item| item.to_s.strip }.reject(&:empty?)
      invalid = selected - PROPERTIES
      unless invalid.empty?
        raise ArgumentError, "unknown fuzz properties: #{invalid.join(', ')}"
      end

      selected
    end

    def indices
      case_index.nil? ? (0...iterations).to_a : [case_index]
    end

    def generate_case(format, index)
      case format
      when :xml then Generator.xml_case(seed, index)
      when :json then Generator.json_case(seed, index)
      when :yaml then Generator.yaml_case(seed, index)
      when :html then Generator.html_case(seed, index)
      else
        raise ArgumentError, "unknown format #{format.inspect}"
      end
    end

    def bucket(result, property, format)
      key = "#{property}/#{format}"
      result[:properties][key] ||= {
        cases: 0, passed: 0, rejected: 0, ledgered: {}, failed: 0,
        skipped: nil
      }
    end

    def attempt
      [:ok, yield]
    rescue StandardError => e
      [:err, e]
    end

    def error_signature(error)
      "#{error.class}: #{error.message}"
    end

    def ledgered?(bucket, ledger_key, features)
      found = Ledger.lookup(ledger_key, features)
      return false unless found

      family, = found
      name = family.to_s
      bucket[:ledgered][name] = (bucket[:ledgered][name] || 0) + 1
      true
    end

    def add_failure(result, bucket, property:, format:, case_hash:, kind:,
                    message:, details: nil)
      bucket[:failed] += 1
      input = case_hash[:input].to_s
      result[:failures] << {
        property: property,
        format: format.to_s,
        kind: kind,
        seed: seed,
        index: case_hash[:index],
        case_id: case_hash[:id],
        features: case_hash[:features],
        message: message,
        input: input,
        input_base64: [input].pack("m0"),
        reproduce: "CANON_FUZZ_SEED=#{seed} " \
                   "CANON_FUZZ_CASE=#{case_hash[:index]} " \
                   "CANON_FUZZ_PROPERTIES=#{property} " \
                   "bundle exec rake fuzz:canon",
        details: details,
      }
    end

    def with_xml_backend(backend)
      previous = ENV.fetch("CANON_XML_BACKEND", nil)
      ENV["CANON_XML_BACKEND"] = backend
      Canon::XmlBackend.reset!
      yield
    ensure
      if previous.nil?
        ENV.delete("CANON_XML_BACKEND")
      else
        ENV["CANON_XML_BACKEND"] = previous
      end
      Canon::XmlBackend.reset!
    end

    def environment_info
      {
        ruby: RUBY_VERSION,
        platform: RUBY_PLATFORM,
        canon: Canon::VERSION,
        xml_backend: Canon::XmlBackend.active.to_s,
        xml_adapter: safe_adapter_name,
        yaml_backend: safe_yaml_backend,
        engines: engine_versions,
      }
    end

    def safe_adapter_name
      Canon::XmlParsing.moxml_adapter_name.to_s
    rescue StandardError
      nil
    end

    def safe_yaml_backend
      Canon::YamlBackend.active.to_s
    rescue StandardError
      nil
    end

    def engine_versions
      %w[moxml leptris yeptris psych nokogiri].each_with_object({}) do |name, map|
        spec = Gem.loaded_specs[name]
        map[name] = spec.version.to_s if spec
      end
    end

    # -- properties --

    def run_formatter_idempotency(result)
      ALL_FORMATS.each do |format|
        bucket = bucket(result, "formatter_idempotency", format)
        ledger_key = "formatter_idempotency/#{format}"
        indices.each do |index|
          case_hash = generate_case(format, index)
          bucket[:cases] += 1
          first = attempt { Canon.format(case_hash[:input], format) }
          if case_hash[:expected_rejected]
            if first[0] == :err
              bucket[:rejected] += 1
            else
              add_failure(
                result, bucket, property: "formatter_idempotency",
                                format: format, case_hash: case_hash,
                                kind: :unexpected_acceptance,
                                message: "expected a #{format} rejection but the formatter " \
                                         "accepted the input"
              )
            end
            next
          end
          if first[0] == :err
            add_failure(
              result, bucket, property: "formatter_idempotency",
                              format: format, case_hash: case_hash,
                              kind: :unexpected_rejection,
                              message: "unexpected #{format} rejection: " \
                                       "#{error_signature(first[1])}"
            )
            next
          end
          twice = attempt { Canon.format(first[1], format) }
          if twice[0] == :err || twice[1] != first[1]
            if ledgered?(bucket, ledger_key, case_hash[:features])
              next
            end

            message =
              if twice[0] == :err
                "format(format(x)) raised: #{error_signature(twice[1])}"
              else
                "format(format(x)) != format(x)"
              end
            add_failure(
              result, bucket, property: "formatter_idempotency",
                              format: format, case_hash: case_hash,
                              kind: :non_idempotent, message: message,
                              details: {
                                once: first[1],
                                twice: twice[0] == :ok ? twice[1] : error_signature(twice[1]),
                              }
            )
          else
            bucket[:passed] += 1
          end
        end
      end
    end

    def run_determinism(result)
      ALL_FORMATS.each do |format|
        bucket = bucket(result, "determinism", format)
        indices.each do |index|
          case_hash = generate_case(format, index)
          bucket[:cases] += 1
          first = attempt { Canon.format(case_hash[:input], format) }
          second = attempt { Canon.format(case_hash[:input], format) }
          if case_hash[:expected_rejected]
            if both_same_rejection?(first, second)
              bucket[:rejected] += 1
            else
              add_failure(
                result, bucket, property: "determinism", format: format,
                                case_hash: case_hash, kind: :nondeterministic_rejection,
                                message: "expected rejection was not deterministic: " \
                                         "#{describe_outcome(first)} vs #{describe_outcome(second)}"
              )
            end
            next
          end
          if first[0] != :ok || second[0] != :ok || first[1] != second[1]
            add_failure(
              result, bucket, property: "determinism", format: format,
                              case_hash: case_hash, kind: :nondeterministic_format,
                              message: "format(x) differed across calls: " \
                                       "#{describe_outcome(first)} vs #{describe_outcome(second)}"
            )
            next
          end
          digest_failure = determinism_failure(
            "digest", case_hash[:input], format
          ) { Canon.digest(case_hash[:input], format) }
          if digest_failure
            unless ledgered?(bucket, "determinism/#{format}",
                             case_hash[:features])
              add_failure(
                result, bucket, property: "determinism", format: format,
                                case_hash: case_hash, kind: :nondeterministic_digest,
                                message: digest_failure
              )
            end
            next
          end
          if STREAMING_FORMATS.include?(format)
            stream_failure = determinism_failure(
              "digest_io", case_hash[:input], format
            ) do
              Canon::Digest.digest_io(StringIO.new(case_hash[:input]), format)
            end
            if stream_failure
              unless ledgered?(bucket, "determinism/#{format}",
                               case_hash[:features])
                add_failure(
                  result, bucket, property: "determinism", format: format,
                                  case_hash: case_hash, kind: :nondeterministic_digest_io,
                                  message: stream_failure
                )
              end
              next
            end
          end
          bucket[:passed] += 1
        end
      end
    end

    def determinism_failure(label, input, _format, &block)
      first = attempt(&block)
      second = attempt(&block)
      if both_same_rejection?(first, second)
        return "unexpected #{label} rejection: #{error_signature(first[1])}"
      end
      return nil if first[0] == :ok && second[0] == :ok && first[1] == second[1]

      "#{label} differed across calls for #{input.bytesize} bytes: " \
        "#{describe_outcome(first)} vs #{describe_outcome(second)}"
    end

    def both_same_rejection?(first, second)
      first[0] == :err && second[0] == :err &&
        error_signature(first[1]) == error_signature(second[1])
    end

    def describe_outcome(outcome)
      outcome[0] == :ok ? "ok" : error_signature(outcome[1])
    end

    def run_streaming_digest(result)
      STREAMING_FORMATS.each do |format|
        bucket = bucket(result, "streaming_digest", format)
        ledger_key = "streaming_digest/#{format}"
        indices.each do |index|
          case_hash = generate_case(format, index)
          bucket[:cases] += 1
          memory = attempt { Canon.digest(case_hash[:input], format) }
          streaming = attempt do
            Canon::Digest.digest_io(StringIO.new(case_hash[:input]), format)
          end
          if case_hash[:expected_rejected]
            if memory[0] == :err && streaming[0] == :err
              bucket[:rejected] += 1
            else
              add_failure(
                result, bucket, property: "streaming_digest",
                                format: format, case_hash: case_hash,
                                kind: :unexpected_acceptance,
                                message: "expected both digest lanes to reject; " \
                                         "memory=#{describe_outcome(memory)} " \
                                         "streaming=#{describe_outcome(streaming)}"
              )
            end
            next
          end
          if memory[0] == :err && streaming[0] == :err
            add_failure(
              result, bucket, property: "streaming_digest",
                              format: format, case_hash: case_hash, kind: :both_raised,
                              message: "both digest lanes raised: " \
                                       "memory=#{error_signature(memory[1])} " \
                                       "streaming=#{error_signature(streaming[1])}"
            )
            next
          end
          if memory[0] == :ok && streaming[0] == :ok &&
              memory[1] == streaming[1]
            bucket[:passed] += 1
            next
          end
          if ledgered?(bucket, ledger_key, case_hash[:features])
            next
          end

          message =
            if memory[0] == :err
              "in-memory digest raised: #{error_signature(memory[1])}"
            elsif streaming[0] == :err
              "streaming digest raised: #{error_signature(streaming[1])}"
            else
              "digest mismatch: in-memory=#{memory[1]} " \
                "streaming=#{streaming[1]}"
            end
          details = {
            memory_digest: memory[0] == :ok ? memory[1] : error_signature(memory[1]),
            streaming_digest: streaming[0] == :ok ? streaming[1] : error_signature(streaming[1]),
          }
          details[:canonical_form] = safe_canonical_form(case_hash[:input], format)
          add_failure(
            result, bucket, property: "streaming_digest", format: format,
                            case_hash: case_hash, kind: :digest_mismatch,
                            message: message, details: details
          )
        end
      end
    end

    def safe_canonical_form(input, format)
      Canon::Digest.canonical_form(input, format)
    rescue StandardError => e
      "canonical_form raised: #{error_signature(e)}"
    end

    def run_engine_lane(result)
      bucket = bucket(result, "engine_lane", :xml)
      unless Canon::NokogiriLoader.available?
        bucket[:skipped] = "nokogiri not installed"
        return
      end
      adapter = begin
        Canon::XmlParsing.moxml_adapter_name
      rescue StandardError
        nil
      end
      unless adapter == :leptris
        bucket[:skipped] =
          "moxml adapter is #{adapter.inspect} (no leptris lane to compare)"
        return
      end

      cases = indices.map { |index| generate_case(:xml, index) }
      moxml = with_xml_backend("moxml") do
        cases.map { |item| attempt { Canon.format_xml(item[:input]) } }
      end
      nokogiri = with_xml_backend("nokogiri") do
        cases.map { |item| attempt { Canon.format_xml(item[:input]) } }
      end
      cases.each_with_index do |case_hash, position|
        bucket[:cases] += 1
        left = moxml[position]
        right = nokogiri[position]
        if left[0] == :ok && right[0] == :ok && left[1] == right[1]
          bucket[:passed] += 1
          next
        end
        if left[0] == :err && right[0] == :err
          add_failure(
            result, bucket, property: "engine_lane", format: :xml,
                            case_hash: case_hash, kind: :both_raised,
                            message: "both XML lanes raised: " \
                                     "moxml=#{error_signature(left[1])} " \
                                     "nokogiri=#{error_signature(right[1])}"
          )
          next
        end
        if ledgered?(bucket, "engine_lane", case_hash[:features])
          next
        end

        message =
          if left[0] == :err
            "moxml lane raised: #{error_signature(left[1])}"
          elsif right[0] == :err
            "nokogiri lane raised: #{error_signature(right[1])}"
          else
            "format_xml bytes differ between the moxml and nokogiri lanes"
          end
        add_failure(
          result, bucket, property: "engine_lane", format: :xml,
                          case_hash: case_hash, kind: :lane_divergence,
                          message: message,
                          details: {
                            moxml: left[0] == :ok ? left[1] : error_signature(left[1]),
                            nokogiri: right[0] == :ok ? right[1] : error_signature(right[1]),
                          }
        )
      end
    end

    def run_comparator_verdict(result)
      ALL_FORMATS.each do |format|
        bucket = bucket(result, "comparator_verdict", format)
        ledger_key = "comparator_verdict/#{format}"
        indices.each do |index|
          case_hash = generate_case(format, index)
          case_hash[:pairs].each do |pair|
            bucket[:cases] += 1
            options = pair[:options]
            dom = attempt do
              Canon::Comparison.equivalent?(pair[:left], pair[:right], options)
            end
            semantic = attempt do
              Canon::Comparison.equivalent?(
                pair[:left], pair[:right],
                options.merge(diff_algorithm: :semantic)
              )
            end
            expected = pair[:expected]
            if dom[0] == :ok && semantic[0] == :ok &&
                dom[1] == expected && semantic[1] == expected
              bucket[:passed] += 1
              next
            end
            if ledgered?(bucket, ledger_key, case_hash[:features])
              next
            end

            dom_text = dom[0] == :ok ? dom[1].inspect : error_signature(dom[1])
            sem_text = semantic[0] == :ok ? semantic[1].inspect : error_signature(semantic[1])
            add_failure(
              result, bucket, property: "comparator_verdict",
                              format: format, case_hash: case_hash, kind: pair[:kind],
                              message: "DOM=#{dom_text} semantic=#{sem_text} " \
                                       "expected=#{expected} (#{pair[:kind]})",
                              details: {
                                kind: pair[:kind],
                                expected: expected,
                                options: options,
                                left: pair[:left],
                                right: pair[:right],
                                dom: dom_text,
                                semantic: sem_text,
                              }
            )
          end
        end
      end
    end
  end
end
