# frozen_string_literal: true

require_relative "../../scripts/parity_matrix_report"

namespace :parity do
  desc "Render docs/_references/parity-matrix.adoc from the manifest"
  task :report do
    puts "wrote #{ParityMatrixReport.write}"
  end

  desc "Fail when docs/_references/parity-matrix.adoc drifts from the manifest"
  task :check do
    expected = ParityMatrixReport.new(ParityMatrixReport.load_manifest).render
    actual = File.read(ParityMatrixReport::OUTPUT)
    unless expected == actual
      abort "#{ParityMatrixReport::OUTPUT} is out of sync with " \
            "#{ParityMatrixReport::MANIFEST}; run: rake parity:report"
    end

    puts "#{ParityMatrixReport::OUTPUT} is in sync with #{ParityMatrixReport::MANIFEST}"
  end
end
