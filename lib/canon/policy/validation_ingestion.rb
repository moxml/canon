# frozen_string_literal: true

module Canon
  class Policy
    # Validation-result ingestion for the policy layer: Schematron SVRL,
    # XSD result shapes and JSON Schema output, plus normalization of
    # custom ingester results.
    module ValidationIngestion
      # SVRL namespace.
      SVRL_NS = "http://purl.oclc.org/dsdl/svrl"

      # Element names that make an XML result SVRL.
      SVRL_ASSERT_ELEMENTS = %w[failed-assert successful-report].freeze

      module_function

      # Ingests a built-in validation result format.
      #
      # @param format [Symbol] :svrl, :schematron, :xsd or :json_schema
      # @return [Array<ValidationIssue>]
      def ingest(format, result, source:)
        case format
        when :svrl, :schematron
          ingest_schematron(result, source: source)
        when :xsd
          ingest_xsd(result, source: source)
        when :json_schema
          ingest_json_schema(result, source: source)
        when :shacl
          ingest_shacl(result, source: source)
        when :shex
          ingest_shex(result, source: source)
        else
          raise UnsupportedValidationFormatError,
                "Unsupported validation result format: #{format.inspect} " \
                "(expected :svrl, :xsd, :json_schema, :shacl or :shex)"
        end
      end

      # Normalizes a custom ingester result into ValidationIssue entries.
      def normalize_issues(value, source:)
        case value
        when nil, true then []
        when false
          [issue_from_message("validation returned false", source)]
        when ValidationIssue then [value]
        when Array
          value.flat_map do |item|
            normalize_issues(item, source: source)
          end
        when String then [issue_from_message(value, source)]
        when Hash then [issue_from_hash(value, source: source)]
        else
          raise InvalidValidationError,
                "Unsupported validation issue: #{value.class}"
        end
      end

      # -- Schematron SVRL ---------------------------------------------

      def ingest_schematron(result, source:)
        case result
        when ValidationIssue then [result]
        when String
          if result.strip.start_with?("<")
            ingest_svrl(result, source: source)
          else
            [issue_from_message(result, source)]
          end
        when Hash then ingest_schematron_hash(result, source)
        when Array
          result.flat_map do |item|
            ingest_schematron(item, source: source)
          end
        else
          raise InvalidValidationError,
                "Unsupported Schematron result: #{result.class}"
        end
      end

      def ingest_schematron_hash(hash, source)
        issues = []
        %i[failed_asserts failed_assertions].each do |key|
          list = hash_value(hash, key)
          next if list.nil?

          issues.concat(ingest_issue_list(list, source,
                                          default_severity: :error))
        end
        reports = hash_value(hash, :reports)
        unless reports.nil?
          issues.concat(ingest_issue_list(reports, source,
                                          default_severity: :info))
        end
        list = hash_value(hash, :issues, :errors)
        issues.concat(ingest_issue_list(list, source)) unless list.nil?
        return issues unless issues.empty?

        return [] if hash.empty? || hash_value(hash, :valid) == true
        if issue_hash?(hash)
          return [issue_from_hash(hash, source: source)]
        end

        raise InvalidValidationError,
              "Unsupported Schematron result hash keys: " \
              "#{hash.keys.map(&:to_s).sort.join(', ')}"
      end

      def ingest_svrl(xml, source:)
        tree = parse_svrl_tree(xml)
        root = first_element(tree)
        unless svrl_document?(root)
          raise InvalidValidationError,
                "Schematron result is not SVRL (expected a " \
                "schematron-output root)"
        end
        issues = []
        each_element(root) do |element|
          case element.name
          when "failed-assert"
            issues << svrl_issue(element, source, :failed)
          when "successful-report"
            issues << svrl_issue(element, source, :report)
          end
        end
        issues
      end

      def parse_svrl_tree(xml)
        tree = Canon::Xml::DataModel.from_xml(xml, preserve_whitespace: false)
        if tree.parse_errors.any?
          raise InvalidValidationError,
                "Invalid Schematron SVRL result: " \
                "#{tree.parse_errors.join('; ')}"
        end
        tree
      rescue InvalidValidationError
        raise
      rescue StandardError => e
        raise InvalidValidationError,
              "Invalid Schematron SVRL result: #{e.message}"
      end

      def svrl_document?(root)
        return false if root.nil?
        return true if root.name == "schematron-output" ||
          root.namespace_uri == SVRL_NS

        each_element(root).any? do |element|
          SVRL_ASSERT_ELEMENTS.include?(element.name)
        end
      end

      def svrl_issue(element, source, kind)
        role = attr(element, "role")
        default = kind == :failed ? :error : :info
        severity = if role.nil?
                     default
                   else
                     ValidationIssue.normalize_severity(role, default: default)
                   end
        ValidationIssue.new(
          source: source,
          severity: severity,
          message: svrl_message(element),
          location: attr(element, "location"),
          test: attr(element, "test"),
          code: attr(element, "id"),
        )
      end

      def svrl_message(element)
        text_element = each_element(element).find do |child|
          child.name == "text"
        end
        raw = text_element ? text_element.text_content.to_s : ""
        message = raw.gsub(/\s+/, " ").strip
        return message unless message.empty?

        attr(element, "test") ||
          attr(element, "location") || "(no message)"
      end

      def each_element(node, &block)
        return enum_for(:each_element, node) unless block

        if node.is_a?(Canon::Xml::Nodes::ElementNode)
          yield node
          node.children.each { |child| each_element(child, &block) }
        end
      end

      def first_element(node)
        return nil if node.nil?

        node.children.find do |child|
          child.is_a?(Canon::Xml::Nodes::ElementNode)
        end
      end

      def attr(node, name)
        return nil if node.nil?

        attribute = node.attribute_nodes.find do |candidate|
          candidate.name == name &&
            candidate.namespace_uri.to_s.empty?
        end
        return nil unless attribute

        value = attribute.value.to_s.strip
        value.empty? ? nil : value
      end

      def svrl_output?(text)
        trimmed = text.to_s.strip
        return false unless trimmed.start_with?("<")

        tree = Canon::Xml::DataModel.from_xml(trimmed,
                                              preserve_whitespace: false)
        svrl_document?(first_element(tree))
      rescue StandardError
        false
      end

      # -- XSD ---------------------------------------------------------

      def ingest_xsd(result, source: :xsd)
        case result
        when true then []
        when false, nil
          [issue_from_message("XSD validation failed", source)]
        when String then xsd_string(result, source: source)
        when Hash then xsd_hash(result, source: source)
        when Array
          result.flat_map do |item|
            issues_from_item(item, source: source)
          end
        else
          raise InvalidValidationError,
                "Unsupported XSD result: #{result.class}"
        end
      end

      def xsd_string(text, source: :xsd)
        text.to_s.split("\n").map(&:strip).reject(&:empty?).map do |line|
          line_number = xsd_line_number(line)
          ValidationIssue.new(source: source, severity: :error,
                              message: line, line: line_number)
        end
      end

      def xsd_line_number(line)
        match = line.match(/:(\d+):/)
        match ? match[1].to_i : nil
      end

      def xsd_hash(hash, source: :xsd)
        valid = hash_value(hash, :valid, :ok)
        errors = hash_value(hash, :errors, :issues, :messages)
        issues = errors.nil? ? [] : ingest_issue_list(errors, source)
        if valid == false && issues.empty?
          issues << issue_from_message("XSD validation failed", source)
        end
        if valid.nil? && errors.nil? && issue_hash?(hash)
          issues << issue_from_hash(hash, source: source)
        end
        return issues if valid == true || valid == false || !errors.nil? ||
          issue_hash?(hash) || hash.empty?

        raise InvalidValidationError,
              "Unsupported XSD result hash keys: " \
              "#{hash.keys.map(&:to_s).sort.join(', ')}"
      end

      # -- JSON Schema -------------------------------------------------

      def ingest_json_schema(result, source:)
        case result
        when true then []
        when false
          [issue_from_message("JSON Schema validation failed", source)]
        when String
          [issue_from_message(result, source)]
        when Hash then json_schema_hash(result, source: source)
        when Array
          result.flat_map do |item|
            json_schema_item(item, source: source)
          end
        else
          raise InvalidValidationError,
                "Unsupported JSON Schema result: #{result.class}"
        end
      end

      def json_schema_hash(hash, source:)
        valid = hash_value(hash, :valid)
        errors = hash_value(hash, :errors, :issues)
        unless errors.nil?
          issues = json_schema_issue_list(errors, source)
          if valid == false && issues.empty?
            issues << issue_from_message("JSON Schema validation failed",
                                         source)
          end
          return issues
        end
        return [] if valid == true

        if (valid == false) && !json_schema_issue?(hash) && !json_schema_issue?(hash)
          return [issue_from_message("JSON Schema validation failed",
                                     source)]
        end
        return [] if hash.empty? || hash_value(hash, :valid) == true
        if json_schema_issue?(hash)
          return [json_schema_issue_from_hash(hash, source: source)]
        end

        raise InvalidValidationError,
              "Unsupported JSON Schema result hash keys: " \
              "#{hash.keys.map(&:to_s).sort.join(', ')}"
      end

      def json_schema_issue_list(list, source)
        items = list.is_a?(Array) ? list : [list]
        items.flat_map { |item| json_schema_item(item, source: source) }
      end

      def json_schema_item(item, source:)
        case item
        when ValidationIssue then [item]
        when String then [issue_from_message(item, source)]
        when Hash
          [json_schema_issue_from_hash(item, source: source)]
        else
          raise InvalidValidationError,
                "Unsupported JSON Schema validation issue: #{item.class}"
        end
      end

      def json_schema_issue?(hash)
        !hash_value(hash, :message, :text, :error, :description, :detail,
                    :keywordLocation, :instanceLocation, :location, :path,
                    :pointer, :severity, :role, :line).nil?
      end

      def json_schema_issue_from_hash(hash, source:)
        severity = hash_value(hash, :severity, :role, :level) || :error
        location = hash_value(hash, :instanceLocation, :location, :path,
                              :pointer, :context, :xpath)
        test = hash_value(hash, :keywordLocation, :test, :keyword)
        message = hash_value(hash, :message, :text, :error, :description,
                             :detail)
        if message.nil? || message.to_s.strip.empty?
          message = test || location || "(no message)"
        end
        ValidationIssue.new(
          source: hash_value(hash, :source) || source,
          severity: severity,
          message: message.to_s,
          location: location,
          line: hash_value(hash, :line),
          column: hash_value(hash, :column),
          test: test,
          code: hash_value(hash, :code, :id, :rule),
        )
      end

      # -- SHACL -------------------------------------------------------

      SHACL_NS = "http://www.w3.org/ns/shacl#"
      SHACL_SEVERITIES = {
        "violation" => :error,
        "warning" => :warning,
        "info" => :info,
      }.freeze

      # Ingests an external SHACL validation report (JSON text or Hash):
      # `conforms` and `results` (focusNode, resultPath, value,
      # sourceShape, sourceConstraintComponent, resultMessage,
      # severity). Canon does not ship a SHACL reasoner; the report comes
      # from a caller-supplied validator.
      def ingest_shacl(result, source:)
        case result
        when true then []
        when false, nil
          [issue_from_message("SHACL validation failed (conforms is false)",
                              source)]
        when String
          parsed = parse_validation_json(result, source, "SHACL")
          ingest_shacl(parsed, source: source)
        when Hash
          shacl_hash(result, source: source)
        when Array
          result.flat_map { |item| ingest_shacl(item, source: source) }
        else
          raise InvalidValidationError,
                "Unsupported SHACL result: #{result.class}"
        end
      end

      def shacl_hash(hash, source:)
        conforms = hash_value(hash, :conforms, "sh:conforms", "@conforms")
        results = hash_value(hash, :results, "sh:result", "sh:results",
                             "@results")
        if conforms.nil? && results.nil? && issue_hash?(hash)
          return [issue_from_hash(hash, source: source)]
        end
        if conforms.nil? && results.nil? && !hash.empty?
          raise InvalidValidationError,
                "Unsupported SHACL result hash keys: " \
                "#{hash.keys.map(&:to_s).sort.join(', ')}"
        end

        conforms = normalize_boolean(conforms)
        list = if results.nil?
                 []
               else
                 (results.is_a?(Array) ? results : [results])
               end
        issues = list.map do |item|
          shacl_issue(item, source)
        end
        if conforms == false && issues.empty?
          issues << issue_from_message(
            "SHACL validation failed (conforms is false)", source
          )
        end
        issues
      end

      def shacl_issue(item, source)
        unless item.is_a?(Hash)
          return issue_from_hash({ message: item.to_s }, source: source)
        end

        severity = shacl_severity(
          hash_value(item, :severity, "sh:resultSeverity", "sh:severity") ||
            :error,
        )
        message = hash_value(item, :resultMessage, "sh:resultMessage",
                             :message, :text)
        message = Array(message).join("; ") if message.is_a?(Array)
        focus = hash_value(item, :focusNode, "sh:focusNode")
        path = hash_value(item, :resultPath, "sh:resultPath", :path)
        value = hash_value(item, :value, "sh:value")
        shape = hash_value(item, :sourceShape, "sh:sourceShape", :shape)
        component = hash_value(
          item, :sourceConstraintComponent, "sh:sourceConstraintComponent",
          :constraint, :code
        )
        if message.nil? || message.to_s.strip.empty?
          message = component || path || focus || "(SHACL violation)"
        end
        location = shacl_location(focus, path, value)
        ValidationIssue.new(
          source: source, severity: severity, message: message.to_s,
          location: location, test: path, code: component || shape
        )
      end

      def shacl_location(focus, path, value)
        parts = []
        parts << focus.to_s unless focus.nil?
        parts << path.to_s unless path.nil?
        location = parts.join(" ")
        location = nil if location.empty?
        value.nil? ? location : [location, "value=#{value}"].compact.join(" ")
      end

      def shacl_severity(value)
        text = value.to_s.split("#").last.to_s.split(":").last.to_s
        SHACL_SEVERITIES.fetch(text.downcase, ValidationIssue.normalize_severity(value))
      end

      # -- ShEx --------------------------------------------------------

      def ingest_shex(result, source:)
        case result
        when true then []
        when false, nil
          [issue_from_message("ShEx validation failed", source)]
        when String
          parsed = parse_validation_json(result, source, "ShEx")
          ingest_shex(parsed, source: source)
        when Hash
          shex_hash(result, source: source)
        when Array
          result.flat_map { |item| issue_from_hash({ message: item }, source: source) }
        else
          raise InvalidValidationError,
                "Unsupported ShEx result: #{result.class}"
        end
      end

      def shex_hash(hash, source:)
        valid = normalize_boolean(hash_value(hash, :valid, :conforms))
        errors = hash_value(hash, :errors, :results, :issues)
        if valid.nil? && errors.nil? && issue_hash?(hash)
          return [issue_from_hash(hash, source: source)]
        end
        if valid.nil? && errors.nil? && !hash.empty?
          raise InvalidValidationError,
                "Unsupported ShEx result hash keys: " \
                "#{hash.keys.map(&:to_s).sort.join(', ')}"
        end

        issues = shex_issues(errors, source)
        if valid == false && issues.empty?
          issues << issue_from_message("ShEx validation failed", source)
        end
        issues
      end

      def shex_issues(errors, source)
        list = case errors
               when nil then []
               when Array then errors
               else [errors]
               end
        list.map do |item|
          unless item.is_a?(Hash)
            next issue_from_hash({ message: item.to_s }, source: source)
          end

          shex_issue(item, source)
        end
      end

      def shex_issue(item, source)
        severity = if item.key?(:severity) || item.key?("severity")
                     item[:severity] || item["severity"]
                   else
                     :error
                   end
        message = hash_value(item, :message, :text, :reason, :detail)
        node = hash_value(item, :node, :focusNode, :focus)
        property = hash_value(item, :property, :path, :predicate)
        shape = hash_value(item, :shape, :constraint, :sourceShape)
        if message.nil? || message.to_s.strip.empty?
          message = [shape, property, node].compact.join(" ")
          message = "(ShEx violation)" if message.empty?
        end
        location = [node, property].compact.join(" ")
        ValidationIssue.new(
          source: source, severity: severity, message: message.to_s,
          location: location.empty? ? nil : location,
          test: property, code: shape || hash_value(item, :code)
        )
      end

      def parse_validation_json(text, _source, label)
        stripped = text.to_s.strip
        unless stripped.start_with?("{", "[") ||
            stripped == "true" || stripped == "false"
          raise InvalidValidationError,
                "Unsupported #{label} result: #{text.class}"
        end
        parsed = begin
          Canon::JsonParsing.parse(stripped)
        rescue StandardError => e
          raise InvalidValidationError,
                "Malformed #{label} validation JSON: #{e.message}"
        end
        if parsed == true || parsed == false || parsed.is_a?(Hash) ||
            parsed.is_a?(Array)
          parsed
        else
          raise InvalidValidationError,
                "Unsupported #{label} validation JSON: #{parsed.class}"
        end
      end

      def normalize_boolean(value)
        return value if [true, false].include?(value)
        return nil if value.nil?

        text = value.to_s.strip.downcase
        return true if %w[true yes 1].include?(text)
        return false if %w[false no 0].include?(text)

        value
      end

      # -- Shared helpers ----------------------------------------------

      def ingest_issue_list(list, source, default_severity: :error)
        items = list.is_a?(Array) ? list : [list]
        items.flat_map do |item|
          issues_from_item(item, source: source,
                                 default_severity: default_severity)
        end
      end

      def issues_from_item(item, source:, default_severity: :error)
        case item
        when ValidationIssue then [item]
        when String
          if item.strip.start_with?("<")
            ingest_svrl(item, source: source)
          else
            [issue_from_message(item, source, default_severity)]
          end
        when Hash
          [issue_from_hash(item, source: source,
                                 default_severity: default_severity)]
        else
          raise InvalidValidationError,
                "Unsupported validation issue: #{item.class}"
        end
      end

      def issue_from_message(message, source, severity = :error)
        ValidationIssue.new(source: source, severity: severity,
                            message: message)
      end

      def issue_from_hash(hash, source:, default_severity: :error)
        severity = hash_value(hash, :severity, :role, :level) ||
          default_severity
        location = hash_value(hash, :location, :path, :context, :xpath)
        test = hash_value(hash, :test)
        message = hash_value(hash, :message, :text, :description, :detail)
        if message.nil? || message.to_s.strip.empty?
          message = test || location || "(no message)"
        end
        ValidationIssue.new(
          source: hash_value(hash, :source) || source,
          severity: severity,
          message: message.to_s,
          location: location,
          line: hash_value(hash, :line),
          column: hash_value(hash, :column),
          test: test,
          code: hash_value(hash, :code, :id),
        )
      end

      def issue_hash?(hash)
        !hash_value(hash, :message, :text, :test, :severity, :role,
                    :location, :line, :column).nil?
      end

      def hash_value(hash, *keys)
        keys.each do |key|
          return hash[key] if hash.key?(key)

          string_key = key.to_s
          return hash[string_key] if hash.key?(string_key)
        end
        nil
      end
    end
  end
end
