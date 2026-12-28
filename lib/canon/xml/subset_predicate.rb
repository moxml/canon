# frozen_string_literal: true

module Canon
  module Xml
    # The W3C Exc-C14N test suite selects its node sets with the C14N
    # selection idiom
    #
    #   (//. | //@* | //namespace::*)[ predicate ]
    #
    # where the predicate is an XPath 1.0 boolean expression over the
    # candidate node (element, text, comment, PI, attribute or
    # namespace node). The predicate grammar is the closed set the
    # suite uses (TODO.sota/05):
    #
    # - and / or / not(), parentheses
    # - self::text(), self::node(), self::pfx:Name
    # - parent::node(), parent::pfx:Name
    # - ancestor-or-self::node(), ancestor-or-self::pfx:Name
    #   namespaces axes: parent::node()/namespace::*, namespace::* | ...
    # - name(), namespace-uri(), string(), count(), mod, unions (|)
    # - = / != over node-set, string and number operands
    #
    # This is a per-node evaluator over the data model, not a general
    # XPath engine: the suite's expressions are the contract.
    module SubsetPredicate
      # One candidate node: attributes and namespace nodes carry the
      # element whose axis yielded them (a namespace node has no
      # intrinsic parent in the shared-scope data model).
      Ref = Struct.new(:node, :owner)

      XML_NS = "http://www.w3.org/XML/1998/namespace"

      module_function

      # Select the candidates the predicate accepts, in document order.
      # Installs per-element namespace-node copies first (the shared
      # scope arrays cannot carry per-node node-set marks).
      # +namespaces+ is the expression's static namespace context
      # (the suite's <XPath xmlns:...> wrapper declarations).
      def select(root_node, predicate_text, namespaces = {})
        ast = Parser.parse(predicate_text)
        candidates = candidates_for(root_node)
        matched = []
        candidates.each_with_index do |ref, index|
          value = Evaluator.evaluate(ast, ref, index + 1, namespaces)
          matched << ref if Evaluator.truthy?(value, index + 1)
        end
        matched
      end

      def candidates_for(root_node)
        refs = [Ref.new(root_node, nil)]
        walk = lambda do |node|
          case node.node_type
          when :element
            refs << Ref.new(node, nil)
            node.attribute_nodes.each { |a| refs << Ref.new(a, node) }
            NodeSetMarker.rekey_element_namespace_nodes(node).each do |ns|
              refs << Ref.new(ns, node)
            end
            node.children.each { |c| walk.call(c) }
          when :text, :comment, :processing_instruction
            refs << Ref.new(node, nil)
          end
        end
        root_node.children.each { |c| walk.call(c) }
        refs
      end

      # The data-model node the namespace prefix resolves through:
      # the element itself, the owner element of an attribute or
      # namespace node, or the parent element of a text-like node.
      def context_element(ref)
        node = ref.node
        return node if node.node_type == :element
        return ref.owner if ref.owner
        return nil if node.node_type == :root

        parent = node.parent
        parent if parent&.node_type == :element
      end

      def resolve_prefix(ref, prefix, namespaces = nil)
        return XML_NS if prefix == "xml"
        return nil if prefix.nil?
        return namespaces[prefix] if namespaces&.key?(prefix)

        element = context_element(ref)
        return nil unless element

        element.namespace_nodes.find { |ns| ns.prefix.to_s == prefix }&.uri
      end

      def string_value(ref)
        node = ref.node
        case node.node_type
        when :element, :root then node.text_content
        when :text, :comment, :attribute then node.value
        when :namespace then node.uri
        when :processing_instruction then node.data
        else ""
        end
      end

      # XPath name() of the context node: QName for elements and
      # attributes, the prefix for namespace nodes ("" for the default
      # namespace), the target for a PI, "" for text, comments and the
      # root node.
      def node_name(ref)
        node = ref.node
        case node.node_type
        when :element, :attribute then node.qname.to_s
        when :namespace then node.prefix.to_s
        when :processing_instruction then node.target.to_s
        else ""
        end
      end

      # XPath namespace-uri() of the context node.
      def node_namespace_uri(ref)
        node = ref.node
        case node.node_type
        when :element, :attribute then node.namespace_uri.to_s
        else ""
        end
      end

      # Recursive-descent parser for the closed predicate grammar.
      class Parser
        TOKEN = /
          \s+
          | (?<str>"[^"]*"|'[^']*')
          | (?<num>\d+(?:\.\d+)?)
          | (?<op><=|>=|!=|=|<|>|\+|\||\/|\(|\)|,)
          | (?<axis>::)
          | (?<name>[A-Za-z_][\w.-]*(?::(?!:)[A-Za-z_][\w.-]*)?)
          | (?<star>\*)
        /x

        AXES = %w[ancestor-or-self parent self namespace child
                  descendant-or-self attribute].freeze

        def self.parse(text)
          new(text).parse
        end

        def initialize(text)
          @tokens = tokenize(text)
          @pos = 0
        end

        def parse
          expr = parse_or
          raise ArgumentError, "trailing tokens in predicate: #{@tokens[@pos..].inspect}" unless @pos >= @tokens.length

          expr
        end

        private

        def tokenize(text)
          tokens = []
          scanner = StringScanner.new(text)
          until scanner.eos?
            break unless scanner.scan(TOKEN)

            name = scanner.matched
            next if name.strip.empty?

            tokens << if scanner[:str]
                        [:str, scanner[:str][1...-1]]
                      elsif scanner[:num]
                        [:num, scanner[:num].include?(".") ? scanner[:num].to_f : scanner[:num].to_i]
                      elsif scanner[:op]
                        [:op, scanner[:op]]
                      elsif scanner[:axis]
                        [:axis, "::"]
                      elsif scanner[:star]
                        [:star, "*"]
                      else
                        [:name, scanner[:name]]
                      end
          end
          tokens
        end

        def peek(offset = 0)
          @tokens[@pos + offset]
        end

        def take
          token = @tokens[@pos]
          @pos += 1
          token
        end

        def keyword?(word, offset = 0)
          token = peek(offset)
          token && token[0] == :name && token[1] == word
        end

        def expect_op(operator)
          token = take
          return if token && token[0] == :op && token[1] == operator

          raise ArgumentError, "expected #{operator.inspect}, got #{token.inspect}"
        end

        def parse_or
          left = parse_and
          while keyword?("or")
            take
            left = [:or, left, parse_and]
          end
          left
        end

        def parse_and
          left = parse_equality
          while keyword?("and")
            take
            left = [:and, left, parse_equality]
          end
          left
        end

        def parse_equality
          left = parse_additive
          return left unless peek && peek[0] == :op && %w[= !=].include?(peek[1])

          op = take[1]
          [:cmp, op, left, parse_additive]
        end

        def parse_additive
          left = parse_union
          while keyword?("mod")
            take
            left = [:arith, "mod", left, parse_union]
          end
          left
        end

        def parse_union
          parts = [parse_path]
          while peek && peek[0] == :op && peek[1] == "|"
            take
            parts << parse_path
          end
          parts.length == 1 ? parts[0] : [:union, parts]
        end

        def parse_path
          first = parse_step
          steps = [first]
          while peek && peek[0] == :op && peek[1] == "/"
            take
            steps << parse_step
          end
          steps.length == 1 ? first : [:path, first, steps[1..]]
        end

        def parse_step
          token = peek
          # not(...) is a boolean operator, not a function call
          if token && token[0] == :name && token[1] == "not" &&
              peek(1) && peek(1)[0] == :op && peek(1)[1] == "("
            take
            take
            inner = parse_or
            expect_op(")")
            return [:not, inner]
          end

          # axis specifier: name '::'
          if token && token[0] == :name && AXES.include?(token[1]) &&
              peek(1) && peek(1)[0] == :axis
            axis = take[1]
            take # ::
            return [:axis, axis, parse_node_test]
          end

          if token && token[0] == :name && peek(1) &&
              peek(1)[0] == :op && peek(1)[1] == "("
            return parse_function_call
          end

          parse_primary
        end

        def parse_node_test
          token = take
          case token[0]
          when :star
            [:star]
          when :name
            if peek && peek[0] == :op && peek[1] == "("
              take # consume '('
              expect_op(")")
              case token[1]
              when "text" then [:text]
              when "node" then [:node]
              when "comment" then [:comment]
              else [:pi, token[1] == "processing-instruction" ? nil : token[1]]
              end
            else
              [:name, token[1]]
            end
          else
            raise ArgumentError, "bad node test: #{token.inspect}"
          end
        end

        def parse_function_call
          name = take[1]
          expect_op("(")
          args = []
          unless peek && peek[0] == :op && peek[1] == ")"
            args << parse_or
            while peek && peek[0] == :op && peek[1] == ","
              take
              args << parse_or
            end
          end
          expect_op(")")
          [:func, name, args]
        end

        def parse_primary
          token = take
          raise ArgumentError, "unexpected end of predicate" if token.nil?

          case token[0]
          when :str then [:str, token[1]]
          when :num then [:num, token[1]]
          when :op
            if token[1] == "("
              expr = parse_or
              expect_op(")")
              [:group, expr]
            else
              raise ArgumentError, "unexpected operator: #{token.inspect}"
            end
          when :name
            [:name, token[1]]
          else
            raise ArgumentError, "unexpected token: #{token.inspect}"
          end
        end
      end

      # Evaluator over the closed grammar's AST.
      class Evaluator
        def self.evaluate(ast, ref, position, namespaces = {})
          new(ref, position, namespaces).evaluate_node(ast)
        end

        # XPath boolean conversion; a number is a positional predicate.
        def self.truthy?(value, position)
          case value
          when true, false then value
          when Array then !value.empty?
          when String then !value.empty?
          when Numeric then value == position
          else !value.nil?
          end
        end

        def initialize(ref, position, namespaces = {})
          @ref = ref
          @position = position
          @namespaces = namespaces
        end

        # rubocop:disable-next Metrics/CyclomaticComplexity, Metrics/MethodLength
        def evaluate_node(ast)
          case ast[0]
          when :or then self.class.truthy?(evaluate_node(ast[1]), @position) || self.class.truthy?(evaluate_node(ast[2]), @position)
          when :and then self.class.truthy?(evaluate_node(ast[1]), @position) && self.class.truthy?(evaluate_node(ast[2]), @position)
          when :not then !self.class.truthy?(evaluate_node(ast[1]), @position)
          when :cmp then compare(ast[1], evaluate_node(ast[2]), evaluate_node(ast[3]))
          when :arith then evaluate_node(ast[2]).to_f % evaluate_node(ast[3]).to_f
          when :group then evaluate_node(ast[1])
          when :str then ast[1]
          when :num then ast[1]
          when :union then ast[1].flat_map { |e| evaluate_node(e) }.uniq { |r| [r.node, r.owner] }
          when :path then eval_path(ast)
          when :axis then axis(ast[1], ast[2], [@ref])
          when :func then call(ast[1], ast[2])
          when :name then [:name, ast[1]]
          else ast
          end
        end

        private

        def eval_path(ast)
          current = evaluate_node(ast[1])
          ast[2].each do |step|
            current = step.is_a?(Array) && step[0] == :axis ? axis(step[1], step[2], current) : apply_filter(current, step)
            break if current.empty?
          end
          current
        end

        # A nested step that is not an axis (e.g. a name test)
        def apply_filter(nodes, step)
          nodes.select { |r| step_matches?(r, step) }
        end

        # rubocop:disable-next Metrics/CyclomaticComplexity
        def step_matches?(ref, step)
          return true unless step.is_a?(Array)

          case step[0]
          when :star then true
          when :name then name_matches?(ref, step[1])
          when :text then ref.node.node_type == :text
          when :comment then ref.node.node_type == :comment
          when :node then true
          else true
          end
        end

        # rubocop:disable-next Metrics/CyclomaticComplexity
        def axis(axis_name, test, refs)
          result = []
          refs.each do |ref|
            case axis_name
            when "self"
              result << ref if step_matches?(ref, test)
            when "parent"
              parent = parent_ref(ref)
              result << parent if parent && step_matches?(parent, test)
            when "ancestor-or-self"
              ancestor_refs(ref).each do |a|
                result << a if step_matches?(a, test)
              end
            when "namespace"
              next unless ref.node.node_type == :element

              ref.node.namespace_nodes.each do |ns|
                ns_ref = Ref.new(ns, ref.node)
                result << ns_ref if step_matches?(ns_ref, test)
              end
            when "child"
              ref.node.children.each do |c|
                child = Ref.new(c, nil)
                result << child if step_matches?(child, test)
              end
            end
          end
          result.uniq { |r| [r.node, r.owner] }
        end

        def parent_ref(ref)
          node = ref.node
          return nil if node.node_type == :root

          return Ref.new(ref.owner, nil) if ref.owner

          parent = node.parent
          parent ? Ref.new(parent, nil) : nil
        end

        def ancestor_refs(ref)
          chain = [ref]
          current = parent_ref(ref)
          while current
            chain << current
            current = parent_ref(current)
          end
          chain
        end

        # rubocop:disable-next Metrics/CyclomaticComplexity
        def name_matches?(ref, qname)
          node = ref.node
          prefix, local =
            if qname.include?(":")
              qname.split(":", 2)
            else
              [nil, qname]
            end
          # Principal node type of the element axes is the element;
          # attribute/namespace node tests match on their own type.
          case node.node_type
          when :element
            uri = SubsetPredicate.resolve_prefix(ref, prefix, @namespaces)
            if prefix
              !uri.nil? && node.namespace_uri == uri && node.name == local
            else
              (node.namespace_uri.nil? || node.namespace_uri.empty?) &&
                node.name == local
            end
          when :attribute
            uri = SubsetPredicate.resolve_prefix(ref, prefix, @namespaces)
            if prefix
              !uri.nil? && node.namespace_uri == uri && node.name == local
            else
              node.name == local && (node.namespace_uri.nil? || node.namespace_uri.empty?)
            end
          when :namespace
            prefix.nil? && node.prefix.to_s == qname
          else
            false
          end
        end

        # rubocop:disable-next Metrics/CyclomaticComplexity
        def call(name, args)
          case name
          when "name"
            ref = args.empty? ? @ref : first_ref(evaluate_node(args[0]))
            ref ? SubsetPredicate.node_name(ref) : ""
          when "namespace-uri"
            ref = args.empty? ? @ref : first_ref(evaluate_node(args[0]))
            ref ? SubsetPredicate.node_namespace_uri(ref) : ""
          when "string"
            value = args.empty? ? @ref : evaluate_node(args[0])
            to_string(value)
          when "count"
            value = evaluate_node(args[0])
            value.is_a?(Array) ? value.size : 0
          when "string-length"
            to_string(args.empty? ? @ref : evaluate_node(args[0])).length
          when "position" then @position
          else raise ArgumentError, "unsupported XPath function in predicate: #{name}()"
          end
        end

        def first_ref(value)
          value.is_a?(Array) ? value.first : nil
        end

        # rubocop:disable-next Metrics/CyclomaticComplexity
        def to_string(value)
          case value
          when String then value
          when Array
            ref = value.first
            ref ? SubsetPredicate.string_value(ref) : ""
          when Numeric
            value == value.to_i ? value.to_i.to_s : value.to_s
          when true, false then value.to_s
          else value.to_s
          end
        end

        # rubocop:disable-next Metrics/CyclomaticComplexity
        def compare(operator, left, right)
          if left.is_a?(Array) || right.is_a?(Array)
            # node-set comparison: exists a pair whose string-values
            # compare (XPath 1.0 §3.4); set vs scalar, set vs set
            string_compare(operator, left, right)
          elsif left.is_a?(Numeric) || right.is_a?(Numeric)
            lhs = numeric(left)
            rhs = numeric(right)
            operator == "=" ? lhs == rhs : lhs != rhs
          else
            lhs = to_string(left)
            rhs = to_string(right)
            operator == "=" ? lhs == rhs : lhs != rhs
          end
        end

        def numeric(value)
          case value
          when Numeric then value
          when Array then to_string(value).to_f
          when true then 1.0
          when false then 0.0
          else value.to_s.to_f
          end
        end

        # rubocop:disable-next Metrics/CyclomaticComplexity
        def string_compare(operator, left, right)
          left_set = left.is_a?(Array) ? left.map { |r| SubsetPredicate.string_value(r) } : [to_string(left)]
          right_set = right.is_a?(Array) ? right.map { |r| SubsetPredicate.string_value(r) } : [to_string(right)]
          if operator == "="
            left_set.any? { |l| right_set.any?(l) }
          else
            left_set.any? { |l| right_set.any? { |r| l != r } }
          end
        end
      end
    end
  end
end
