# frozen_string_literal: true

require_relative "../../scripts/canon_fuzz"

namespace :fuzz do
  desc "Run the canon-level differential fuzz harness (moxml/canon#435)"
  task :canon do
    ENV["CANON_FUZZ_REPORT"] ||= "tmp/fuzz-report.yml"
    result = CanonFuzz::Runner.run_from_env
    unless result[:failures].empty?
      abort "canon differential fuzz failed — see " \
            "#{ENV.fetch('CANON_FUZZ_REPORT', nil)}"
    end
  end
end
