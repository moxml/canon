# frozen_string_literal: true

require_relative "../../scripts/parity_matrix_report"

namespace :parity do
  desc "Fetch the generated parity matrix from moxml/conformance (pinned ref)"
  task :fetch do
    script = File.expand_path("../../scripts/fetch-parity-matrix.sh", __dir__)
    unless system("bash", script)
      abort("parity:fetch failed: " \
            "scripts/fetch-parity-matrix.sh could not fetch the generated " \
            "parity matrix (moxml/conformance#3)")
    end
  end

  desc "Render docs/_references/parity-matrix.adoc from the manifest"
  task report: :fetch do
    puts "wrote #{ParityMatrixReport.write}"
  end

  desc "Fail when docs/_references/parity-matrix.adoc drifts from the manifest"
  task check: :fetch do
    expected = ParityMatrixReport.new(ParityMatrixReport.load_manifest).render
    actual = File.read(ParityMatrixReport::OUTPUT)
    unless expected == actual
      abort "#{ParityMatrixReport::OUTPUT} is out of sync with " \
            "#{ParityMatrixReport::MANIFEST}; run: rake parity:report"
    end

    puts "#{ParityMatrixReport::OUTPUT} is in sync with #{ParityMatrixReport::MANIFEST}"
  end
end
