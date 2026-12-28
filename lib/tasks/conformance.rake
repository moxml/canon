# frozen_string_literal: true

require "fileutils"
require_relative "../../scripts/conformance_report"

namespace :conformance do
  desc "Run the corpus gates and render docs/_references/conformance-matrix.adoc"
  task :report do
    report_path = File.join(Dir.pwd, "tmp", "conformance-report.yml")
    FileUtils.mkdir_p(File.dirname(report_path))
    FileUtils.rm_f(report_path)

    ok = system({ "CANON_CONFORMANCE_REPORT" => report_path },
                "bundle", "exec", "rspec", *ConformanceReport::GATE_SPECS)
    abort "conformance gates failed — the matrix was not updated" unless ok

    File.write(ConformanceReport::OUTPUT, ConformanceReport.render(report_path))
    puts "wrote #{ConformanceReport::OUTPUT}"
  end
end
