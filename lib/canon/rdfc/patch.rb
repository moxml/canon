# frozen_string_literal: true

module Canon
  module Rdfc
    # Generate and apply RDF Patch (moxml/canon#555) and simple SPARQL
    # Update (`DELETE DATA` / `INSERT DATA`) from canonical dataset diffs.
    #
    # The patch is computed over the RDFC-1.0 canonical N-Quads forms of
    # both datasets, so it is independent of input syntax and blank-node
    # labels. Operations are deterministic: deletes (`missing_quad`)
    # first, then adds (`extra_quad`), each sorted by graph and canonical
    # statement.
    #
    # Blank-node operations use RDFC-1.0 canonical labels (`_:c14nN`).
    # Those labels are not stable identifiers across unrelated changes —
    # they are stable only against the canonicalized first dataset they
    # were diffed with. `rdf_patch` marks each blank-node operation with a
    # comment by default (`blank_nodes: :mark`); `:refuse` rejects such
    # patches, and `:allow` emits them unmarked. `sparql_update` refuses
    # blank-node operations outright because SPARQL `DELETE DATA` cannot
    # express them and the labels are not stable store identifiers.
    module Patch
      # Default maximum number of emitted patch operations.
      MAX_OPERATIONS = 1_000_000

      # Default maximum emitted patch/update text size in bytes.
      MAX_PATCH_BYTES = 64 * 1024 * 1024

      # Comment prepended to blank-node operations under
      # `blank_nodes: :mark`.
      BLANK_NODE_WARNING =
        "# WARNING: blank-node operation uses RDFC-1.0 canonical labels; " \
        "stable only against the canonicalized first dataset.\n"

      # One emitted change: :delete (present only in the first dataset) or
      # :add (present only in the second dataset).
      class Operation
        # @return [Symbol] :delete or :add
        attr_reader :action

        # @return [Canon::Rdfc::Quad] the changed quad
        attr_reader :quad

        def initialize(action, quad)
          @action = action.to_sym
          unless %i[add delete].include?(@action)
            raise Canon::RdfPatchError,
                  "unknown patch action: #{action.inspect}"
          end

          @quad = quad
          @blank_node = Patch.blank_node_quad?(quad)
        end

        # @return [Boolean] true when any term is a blank node
        def blank_node?
          @blank_node
        end

        # The canonical N-Quads statement (without newline).
        def statement
          NQuads.serialize_quad(@quad).chomp
        end

        # The RDF Patch line, optionally marked with the blank-node
        # warning comment.
        def rdf_patch_line(blank_nodes: :mark)
          marker = @action == :add ? "A" : "D"
          line = "#{marker} #{NQuads.serialize_quad(@quad)}"
          return line unless @blank_node && blank_nodes == :mark

          "#{BLANK_NODE_WARNING}#{line}"
        end

        # @return [Hash] structured representation
        def to_h
          { action: @action, statement: statement, blank_node: @blank_node }
        end

        def ==(other)
          other.is_a?(Operation) && other.action == @action &&
            other.quad == @quad
        end
        alias eql? ==

        def hash
          [self.class, @action, @quad].hash
        end
      end

      module_function

      # True when any term of +quad+ is an RDF blank node.
      def blank_node_quad?(quad)
        [quad.subject, quad.object, quad.graph].any?(BlankNode)
      end

      # Canonical change operations turning +first+ into +second+:
      # deletes first, then adds, sorted by graph and canonical statement.
      #
      # @param first [String] first N-Quads document
      # @param second [String] second N-Quads document
      # @param native [Symbol, Boolean] RDFC engine option
      # @return [Array<Operation>]
      def operations(first, second, native: :auto)
        diff = Rdfc.diff(first, second, native: native)
        deletes = diff.differences.select { |d| d.kind == :missing_quad }
        adds = diff.differences.select { |d| d.kind == :extra_quad }
        sorted_operations(deletes, :delete) + sorted_operations(adds, :add)
      end

      # Emits an RDF Patch turning +first+ into +second+.
      #
      # @param first [String] first N-Quads document
      # @param second [String] second N-Quads document
      # @param prefixes [Hash{String, Symbol => String}] prefixes to add
      #   (`PA "prefix" "namespace" .`, sorted by prefix)
      # @param prefix_deletes [Hash{String, Symbol => String}] prefixes
      #   to delete (`PD "prefix" "namespace" .`, sorted by prefix)
      # @param transaction [Boolean] wrap changes in `TX .` / `TC .`
      # @param blank_nodes [Symbol] :mark (default), :allow or :refuse
      # @param native [Symbol, Boolean] RDFC engine option
      # @param max_operations [Integer] operation count limit
      # @param max_patch_bytes [Integer] emitted byte limit
      # @return [String] RDF Patch text, `""` when there are no changes
      def rdf_patch(first, second, prefixes: {}, prefix_deletes: {},
                    transaction: true, blank_nodes: :mark, native: :auto,
                    max_operations: MAX_OPERATIONS,
                    max_patch_bytes: MAX_PATCH_BYTES)
        validate_blank_nodes!(blank_nodes)
        validate_prefixes!(prefixes, "prefixes")
        validate_prefixes!(prefix_deletes, "prefix_deletes")
        ops = operations(first, second, native: native)
        check_operation_limit!(ops, max_operations)
        if blank_nodes == :refuse && ops.any?(&:blank_node?)
          raise Canon::RdfPatchError,
                "RDF Patch contains blank-node operations whose RDFC-1.0 " \
                "canonical labels are not stable across unrelated changes"
        end

        prefix_text = prefix_lines(prefixes, prefix_deletes).join
        body = ops.map { |op| op.rdf_patch_line(blank_nodes: blank_nodes) }
          .join
        return "" if prefix_text.empty? && body.empty?

        text = if transaction
                 "TX .\n#{prefix_text}#{body}TC .\n"
               else
                 "#{prefix_text}#{body}"
               end
        check_byte_limit!(text, max_patch_bytes)
        text
      end

      # Emits a simple SPARQL Update turning +first+ into +second+:
      # `DELETE DATA` for removals and `INSERT DATA` for additions, with
      # named-graph quads inside `GRAPH <iri> { ... }` blocks.
      #
      # Blank-node operations are refused: SPARQL `DELETE DATA` cannot
      # express them and RDFC canonical labels are not stable identifiers.
      #
      # @param first [String] first N-Quads document
      # @param second [String] second N-Quads document
      # @param native [Symbol, Boolean] RDFC engine option
      # @param max_operations [Integer] operation count limit
      # @param max_patch_bytes [Integer] emitted byte limit
      # @return [String] SPARQL Update text, `""` when there are no changes
      # @raise [Canon::RdfPatchError] blank-node operations present
      def sparql_update(first, second, native: :auto,
                        max_operations: MAX_OPERATIONS,
                        max_patch_bytes: MAX_PATCH_BYTES)
        ops = operations(first, second, native: native)
        check_operation_limit!(ops, max_operations)
        if ops.any?(&:blank_node?)
          raise Canon::RdfPatchError,
                "SPARQL Update cannot express blank-node operations: " \
                "RDFC-1.0 canonical labels are not stable identifiers"
        end

        deletes = ops.select { |op| op.action == :delete }
        adds = ops.select { |op| op.action == :add }
        blocks = []
        blocks << sparql_block("DELETE", deletes) unless deletes.empty?
        blocks << sparql_block("INSERT", adds) unless adds.empty?
        return "" if blocks.empty?

        text = "#{blocks.join(" ;\n")}\n"
        check_byte_limit!(text, max_patch_bytes)
        text
      end

      # Applies an RDF Patch text (the canonical subset emitted by
      # {rdf_patch}: comments, `TX`/`TC`, `PA`/`PD`, `A` and `D`) to an
      # N-Quads target.
      #
      # The target is canonicalized before applying (so canonical
      # blank-node labels align with the diffed first dataset), and the
      # result is returned in canonical N-Quads form.
      #
      # @param patch [String] RDF Patch text
      # @param target [String] N-Quads document to apply the patch to
      # @param native [Symbol, Boolean] RDFC engine option
      # @param max_operations [Integer] operation count limit
      # @return [String] canonical N-Quads result
      # @raise [Canon::RdfPatchError] malformed or unsupported patch line
      def apply(patch, target, native: :auto,
                max_operations: MAX_OPERATIONS)
        unless patch.is_a?(String) && target.is_a?(String)
          raise Canon::RdfPatchError,
                "RDF Patch and target must both be N-Quads/patch Strings"
        end

        ops = parse_patch(patch)
        check_operation_limit!(ops, max_operations)
        canonical_target = Rdfc.canonicalize(target, native: native)
        dataset = NQuads.parse(canonical_target)
        quads = {}
        dataset.quads.each { |quad| quads[quad] = true }
        ops.each do |op|
          if op.action == :delete
            quads.delete(op.quad)
          else
            quads[op.quad] = true
          end
        end
        result = NQuads.serialize(Dataset.new(quads.keys))
        Rdfc.canonicalize(result, native: native)
      end

      # Parses the canonical RDF Patch subset into operations.
      #
      # @param text [String] RDF Patch text
      # @return [Array<Operation>]
      def parse_patch(text)
        unless text.is_a?(String)
          raise Canon::RdfPatchError,
                "RDF Patch must be a String, got #{text.class}"
        end

        operations = []
        text.each_line.with_index(1) do |raw, line_number|
          line = raw.strip
          next if line.empty? || line.start_with?("#")

          case line
          when /\ATX\s*\.\z/, /\ATC\s*\.\z/
            next
          when /\ATA\s*\.\z/
            raise Canon::RdfPatchError,
                  "transaction abort is not supported (line #{line_number})"
          when /\AP[AD]\s/
            next if valid_prefix_line?(line)

            raise Canon::RdfPatchError,
                  "malformed RDF Patch prefix line #{line_number}: #{line}"
          when /\A([AD])\s+(.+)\z/
            operations << parse_patch_operation(Regexp.last_match(1),
                                                Regexp.last_match(2),
                                                line_number)
          else
            raise Canon::RdfPatchError,
                  "unsupported RDF Patch line #{line_number}: #{line}"
          end
        end
        operations
      end

      # -- helpers -----------------------------------------------------

      def sorted_operations(differences, action)
        differences.sort_by { |d| [d.graph, d.statement] }.map do |difference|
          Operation.new(action, parse_statement(difference.statement))
        end
      end

      def parse_statement(statement)
        parsed = NQuads.parse("#{statement}\n")
        if parsed.quads.length != 1
          raise Canon::RdfPatchError,
                "expected one quad in diff statement: #{statement.inspect}"
        end
        parsed.quads.first
      rescue Canon::NQuadsParseError => e
        raise Canon::RdfPatchError,
              "cannot parse diff statement #{statement.inspect}: #{e.message}"
      end

      def parse_patch_operation(marker, rest, line_number)
        parsed = NQuads.parse("#{rest}\n")
        if parsed.quads.length != 1
          raise Canon::RdfPatchError,
                "expected one quad on RDF Patch line #{line_number}"
        end
        Operation.new(marker == "A" ? :add : :delete, parsed.quads.first)
      rescue Canon::NQuadsParseError => e
        raise Canon::RdfPatchError,
              "malformed RDF Patch quad on line #{line_number}: #{e.message}"
      end

      def valid_prefix_line?(line)
        line.match?(
          /\AP[AD]\s+"(?:[^"\\]|\\.)*"\s+"(?:[^"\\]|\\.)*"\s*\.\z/,
        )
      end

      def validate_blank_nodes!(value)
        return if %i[mark allow refuse].include?(value)

        raise Canon::RdfPatchError,
              "blank_nodes must be :mark, :allow or :refuse, got " \
              "#{value.inspect}"
      end

      def validate_prefixes!(value, label)
        unless value.is_a?(Hash)
          raise Canon::RdfPatchError,
                "#{label} must be a Hash, got #{value.class}"
        end
        value.each do |prefix, namespace|
          unless prefix.is_a?(String) || prefix.is_a?(Symbol)
            raise Canon::RdfPatchError,
                  "#{label} prefix must be a String or Symbol, " \
                  "got #{prefix.class}"
          end
          unless namespace.is_a?(String) && !namespace.empty?
            raise Canon::RdfPatchError,
                  "#{label} namespace must be a non-empty String"
          end
        end
      end

      def prefix_lines(prefixes, prefix_deletes)
        lines = prefix_lines_for("PA", prefixes)
        lines + prefix_lines_for("PD", prefix_deletes)
      end

      def prefix_lines_for(keyword, prefixes)
        prefixes.sort_by { |prefix, _| prefix.to_s }.map do |prefix, namespace|
          "#{keyword} #{quoted_string(prefix.to_s)} " \
            "#{quoted_string(namespace)} .\n"
        end
      end

      def quoted_string(value)
        NQuads.serialize_term(Literal.new(value, XSD_STRING))
      end

      def sparql_block(keyword, operations)
        groups = operations.group_by do |op|
          op.quad.graph ? NQuads.serialize_term(op.quad.graph) : ""
        end
        lines = ["#{keyword} DATA {"]
        groups.each do |graph, group|
          if graph.empty?
            group.each { |op| lines << "  #{triple_statement(op.quad)}" }
          else
            lines << "  GRAPH #{graph} {"
            group.each do |op|
              lines << "    #{triple_statement(op.quad)}"
            end
            lines << "  }"
          end
        end
        lines << "}"
        lines.join("\n")
      end

      def triple_statement(quad)
        NQuads.serialize_quad(
          Quad.new(quad.subject, quad.predicate, quad.object),
        ).chomp
      end

      def check_operation_limit!(operations, limit)
        validate_limit!(limit, "max_operations")
        return if operations.length <= limit

        raise Canon::SizeLimitExceededError.new(
          :rdf_patch_operations, operations.length, limit
        )
      end

      def check_byte_limit!(text, limit)
        validate_limit!(limit, "max_patch_bytes")
        return if text.bytesize <= limit

        raise Canon::SizeLimitExceededError.new(
          :rdf_patch_bytes, text.bytesize, limit
        )
      end

      def validate_limit!(limit, label)
        return if limit.is_a?(Integer) && limit.positive?

        raise Canon::RdfPatchError,
              "#{label} must be a positive Integer, got #{limit.inspect}"
      end
    end
  end
end
