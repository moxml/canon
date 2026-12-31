# frozen_string_literal: true

module Canon
  # Semantic tree-diff algorithm — distinct from the DOM positional
  # diff in {Canon::Comparison}.
  #
  # This module computes signature-based tree matches and produces
  # INSERT/DELETE/UPDATE/MOVE/RENAME operations. Sub-namespaces:
  #
  # * Core — TreeNode, Matching, NodeSignature, NodeWeight,
  #   SubtreeHash, AttributeComparator, XmlEntityDecoder
  # * Matchers — HashMatcher, SimilarityMatcher, MoveMatcher,
  #   RenameMatcher, StructuralPropagator, UniversalMatcher
  # * Operations — Operation, OperationDetector
  # * Adapters — format-specific tree adapters (XML, JSON, HTML, YAML)
  # * OperationConverterHelpers — MetadataEnricher, ReasonBuilder,
  #   PostProcessor, UpdateChangeHandler
  #
  # Top-level entry points: OperationConverter and TreeDiffIntegrator.
  #
  # All children are autoloaded — never `require_relative` them.
  module TreeDiff
    # Largest before/after text (bytes, per side) the semantic lane
    # computes word-level change spans for. Beyond this the node still
    # carries the difference and its serialized text; only the inline
    # token spans are omitted so a single huge text change cannot
    # dominate a comparison.
    WORD_DIFF_MAX_BYTES = 65_536

    autoload :Adapters, "canon/tree_diff/adapters"
    autoload :Core, "canon/tree_diff/core"
    autoload :Matchers, "canon/tree_diff/matchers"
    autoload :NativeMatcher, "canon/tree_diff/native_matcher"
    autoload :OperationConverter, "canon/tree_diff/operation_converter"
    autoload :OperationConverterHelpers,
             "canon/tree_diff/operation_converter_helpers"
    autoload :Operations, "canon/tree_diff/operations"
    autoload :TreeDiffIntegrator, "canon/tree_diff/tree_diff_integrator"
  end
end
