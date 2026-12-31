# frozen_string_literal: true

module Canon
  module Rdfc
    # RDF dataset equivalence and structured statement-level diff over
    # the canonical N-Quads form (the canonicalized, relabeled
    # datasets).
    module Comparison
      module_function

      # Compares two canonicalized (relabeled) datasets statement by
      # statement, grouped by graph.
      #
      # @param first [Dataset] canonicalized first dataset
      # @param second [Dataset] canonicalized second dataset
      # @return [DiffResult] the equivalence verdict and differences,
      #   sorted by `(graph, statement, kind)`
      def diff_datasets(first, second)
        first_statements = statements_by_line(first)
        second_statements = statements_by_line(second)
        differences = []
        first_statements.each do |statement, graph|
          next if second_statements.key?(statement)

          differences << Difference.new(
            graph, :missing_quad, statement,
            "quad present only in the first dataset"
          )
        end
        second_statements.each do |statement, graph|
          next if first_statements.key?(statement)

          differences << Difference.new(
            graph, :extra_quad, statement,
            "quad present only in the second dataset"
          )
        end
        differences.sort_by! do |difference|
          [difference.graph, difference.statement, difference.kind.to_s]
        end
        DiffResult.new(differences.empty?, differences)
      end

      # Maps each canonical statement (without the trailing newline) to
      # its graph label display: `""` for the default graph, otherwise
      # the canonical N-Quads term (`<iri>` or `_:c14nN`).
      def statements_by_line(dataset)
        statements = {}
        dataset.quads.each do |quad|
          line = NQuads.serialize_quad(quad)
          line = line[0...-1] if line.end_with?("\n")
          graph = quad.graph ? NQuads.serialize_term(quad.graph) : ""
          statements[line] = graph
        end
        statements
      end
    end
  end
end
