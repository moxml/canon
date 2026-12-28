# frozen_string_literal: true

require_relative "../lib/canon"

# Diagnostic companion to spec/canon/xml/exclusive_c14n_spec.rb:
# runs the ExclusiveC14n reference processor over the vendored W3C
# Exc-C14N corpus and prints the per-case verdict against the libxml2
# result/c14n/exc-without-comments expected bytes (cases 15/16/25
# expect the empty string — see PROVENANCE.txt). The byte gate lives
# in the spec; this script prints the first difference per case.
CORPUS = File.join(__dir__, "../spec/fixtures/corpora/exc-c14n")

Dir.glob(File.join(CORPUS, "*.xml")).each do |input|
  base = File.basename(input, ".xml")
  ns_file = File.join(CORPUS, "#{base}.ns")
  ns_list = File.exist?(ns_file) ? File.read(ns_file).split : []
  xpath_file = File.join(CORPUS, "#{base}.xpath")

  mine =
    if File.exist?(xpath_file)
      Canon::Xml::ExclusiveC14n.canonicalize(
        File.read(input),
        xpath: File.read(xpath_file).strip,
        inclusive_ns_prefixes: ns_list,
      )
    else
      Canon::Xml::ExclusiveC14n.canonicalize(
        File.read(input),
        inclusive_ns_prefixes: ns_list,
      )
    end

  expected_path = File.join(CORPUS, "expected", base)
  expected = File.exist?(expected_path) ? File.read(expected_path) : ""

  if mine == expected
    puts "#{base}: match"
  else
    i = 0
    i += 1 while i < [mine.size, expected.size].min && mine[i] == expected[i]
    puts "#{base}: DIFF at #{i}"
    puts "  mine    : #{mine[[i - 40, 0].max, 120].inspect}"
    puts "  expected: #{expected[[i - 40, 0].max, 120].inspect}"
  end
end
