# frozen_string_literal: true

require "time"
require "yaml"

# Records the conformance gates' case counts when CANON_CONFORMANCE_REPORT
# points at a file, so `rake conformance:report` can render the published
# conformance matrix (moxml/canon#409). Unset — the normal spec run — every
# call is a no-op and nothing is written.
module ConformanceRegistry
  class << self
    def enabled?
      path = ENV.fetch("CANON_CONFORMANCE_REPORT", nil)
      !path.nil? && !path.empty?
    end

    # Record one suite row: `total` cases, `passed` cases, and the ledgered
    # divergences summarized by family. `notes` carries free-form row
    # qualifiers (e.g. an informational family count).
    def record(suite:, lane:, total:, passed:, ledger: {}, notes: nil)
      return unless enabled?

      records << {
        "suite" => suite,
        "lane" => lane,
        "total" => total.to_i,
        "passed" => passed.to_i,
        "ledger" => ledger.to_h.transform_keys(&:to_s).transform_values(&:to_i),
        "notes" => notes,
      }
    end

    # Per-spec-file example outcomes, so the matrix shows the gate's own
    # example counts next to the corpus numbers.
    def count_examples
      RSpec.world.all_examples.each do |example|
        file = File.basename(example.metadata[:file_path].to_s)
        status = example.execution_result.status.to_s
        bucket = examples[file] ||= { "passed" => 0, "failed" => 0, "pending" => 0 }
        key = bucket.key?(status) ? status : "pending"
        bucket[key] += 1
      end
    end

    def records
      @records ||= []
    end

    def examples
      @examples ||= {}
    end

    def flush!
      return unless enabled?

      payload = {
        "generated_at" => Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "ruby" => RUBY_VERSION,
        "platform" => RUBY_PLATFORM,
        "engines" => engine_versions,
        "xml_backend" => Canon::XmlBackend.active.to_s,
        "xml_adapter" => xml_adapter,
        "yaml_backend" => yaml_backend,
        "records" => records,
        "examples" => examples,
      }
      File.write(ENV.fetch("CANON_CONFORMANCE_REPORT"), YAML.dump(payload))
    end

    def reset!
      @records = []
      @examples = {}
    end

    private

    def xml_adapter
      Canon::XmlParsing.moxml_adapter_name.to_s
    rescue StandardError
      nil
    end

    def yaml_backend
      Canon::YamlBackend.active.to_s
    rescue StandardError
      nil
    end

    def engine_versions
      %w[moxml leptris yeptris teptris psych].each_with_object({}) do |name, map|
        spec = Gem.loaded_specs[name]
        map[name] = spec.version.to_s if spec
      end
    end
  end
end
