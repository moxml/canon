# frozen_string_literal: true

# Simulate "nokogiri not installed" BEFORE anything can load it. Must run
# ahead of `require "canon"` so Canon::NokogiriLoader and every
# `defined?(Nokogiri)` guard see genuine absence.
require "support/nokogiri_less" if
  ENV["CANON_SIMULATE_NO_NOKOGIRI"] == "1"

require "canon"
require "support/conformance_registry"

# The generated parity matrix (docs/_references/parity-matrix.json) is not
# committed; fetch it from moxml/conformance at the pinned ref
# (moxml/conformance#3) when absent so every rspec entry point — including
# workflows that invoke rspec directly instead of `rake spec` — has the
# manifest before the parity contract specs load.
unless File.exist?(File.expand_path("../docs/_references/parity-matrix.json", __dir__))
  script = File.expand_path("../scripts/fetch-parity-matrix.sh", __dir__)
  unless system("bash", script)
    abort("parity:fetch failed: #{script} could not fetch the generated " \
          "parity matrix (moxml/conformance#3)")
  end
end

# The W3C C14N example fixtures and the JCS / agent-payload / RDFC-1.0 /
# JSON-LD suite views are derived from the pinned moxml/conformance corpus
# (moxml/conformance#2) when absent, so direct rspec entry points see them
# before the fixture-backed specs load.
unless File.exist?(File.expand_path("fixtures/c14n/example-3.1-pis-comments.input.xml", __dir__)) &&
       File.exist?(File.expand_path("fixtures/jcs_vectors/vectors.json", __dir__)) &&
       File.exist?(File.expand_path("fixtures/agent_payload/vectors.json", __dir__)) &&
       File.exist?(File.expand_path("fixtures/rdfc10/manifest.csv", __dir__)) &&
       File.exist?(File.expand_path("fixtures/jsonld/manifest.json", __dir__)) &&
       File.exist?(File.expand_path("fixtures/jsonld/draft12/manifest.json", __dir__))
  script = File.expand_path("../scripts/fetch-conformance-views.sh", __dir__)
  abort("conformance:fetch failed: #{script} could not fetch the corpus-derived " \
        "fixture views from moxml/conformance (moxml/conformance#2)") unless system("bash", script)
end

# Ensure file reads use UTF-8 regardless of system locale (LC_ALL/LANG).
# Fixture files contain non-ASCII characters (e.g. em-dashes) and will raise
# ArgumentError / Encoding::CompatibilityError on US-ASCII systems without this.
Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8

RSpec.configure do |config|
  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end

  # Nokogiri-less run (CANON_SIMULATE_NO_NOKOGIRI=1): exclude specs that
  # genuinely need nokogiri. Trees are tagged by file path via derived
  # metadata; individual examples outside those trees can set
  # `:requires_nokogiri => true` explicitly.
  if ENV["CANON_SIMULATE_NO_NOKOGIRI"] == "1"
    config.filter_run_excluding requires_nokogiri: true
    # Spec files that REQUIRE nokogiri at load time (HTML support, the
    # raw-nokogiri legacy paths, engine-parity fixtures) must be excluded
    # from LOADING — metadata filters only run after load.
    # exclude_pattern takes a GLOB (not a regex): the enumerated trees
    # below load libs with load-time nokogiri requires. HTML COMPARISON
    # is engine-served (moxml WHATWG fragments → Canon trees) and runs
    # nokogiri-less: html_comparator_spec, whitespace_adjacency_spec,
    # html_compare_profile_spec, html4_html5_whitespace_parity_spec,
    # comparison_html_spec, html/matcher_spec and html/
    # rendered_whitespace_spec are deliberately NOT excluded.
    # file_glob_from wraps this comma-separated list in one brace group.
    config.exclude_pattern =
      "spec/**/*{comparison_refactored,fixtures_integrity}*, " \
      "spec/canon/pretty_printer/html*_spec.rb, " \
      "spec/canon/html/formatter_spec.rb, " \
      "spec/canon/tree_diff/adapters/html_adapter_spec.rb, " \
      "spec/canon/diff_formatter/by_line/html_formatter_spec.rb, "

    # Spec trees that construct raw Nokogiri objects or exercise
    # nokogiri-only pipelines (engine parity, display preprocessing,
    # legacy adapters, the top-level comparison spec's Nokogiri-document
    # examples, and the direct-comparator HTML specs — direct calls
    # parse through the legacy XML-fragment lane).
    config.define_derived_metadata(
      file_path: %r{
        /spec/canon/(
          html/formatter_spec|
          comparison_spec|
          comparison/(html_comparator_spec|node_inspector|comments_asymmetry|
                      whitespace_sensitivity|diff_node_builder|
                      parse_error_surface|pipeline_spec)|
          validators/xml_validator_spec|
          pretty_printer/xml_normalized_spec|
          xml/engine_parity_spec|xml/tree_builder_spec|
          diff/(node_serializer|path_builder|
                xml_serialization_formatter)|
          diff_formatter/(diff_detail_formatter|display_preprocessing|
                          pretty_diff)|
          tree_diff/(adapters/xml_adapter|(canon_)?integration|
                     whitespace_sensitive)|
          rspec_matchers_spec|informative_diffs_debug_spec|
          enriched_diffnode_spec|fixtures/isodoc_spec|
          match_profiles_integration_spec|isodoc_attribute_order_spec|
          table_class_attribute_bug_spec
        )}x,
    ) do |metadata|
      metadata[:requires_nokogiri] = true
    end
  end
end

# Conformance matrix (moxml/canon#409): when CANON_CONFORMANCE_REPORT is
# set, the corpus gates record their counts during the run and the report
# is written once the suite has finished. Unset, nothing happens.
RSpec.configure do |config|
  config.after(:suite) do
    if ConformanceRegistry.enabled?
      ConformanceRegistry.count_examples
      ConformanceRegistry.flush!
    end
  end
end
