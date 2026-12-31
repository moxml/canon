# frozen_string_literal: true

# Minimal JSON Schema subset validator for specs: the constructs the
# canonical schemas shipped in docs/schemas/ use (type, required,
# properties, additionalProperties: false, items, enum, const, minimum,
# allOf, if/then/else and local $ref). No JSON Schema gem is present in
# the test bundle.
module JsonSchemaChecker
  TYPES = {
    "object" => [Hash],
    "array" => [Array],
    "string" => [String],
    "integer" => [Integer],
    "number" => [Numeric],
    "boolean" => [TrueClass, FalseClass],
    "null" => [NilClass],
  }.freeze

  module_function

  # Validate a document against a JSON Schema subset.
  #
  # @param document [Object] the parsed JSON document
  # @param schema [Hash] the parsed schema
  # @return [Array<String>] validation errors (empty when valid)
  def errors(document, schema)
    validate(document, schema, schema, "$")
  end

  def valid?(document, schema)
    errors(document, schema).empty?
  end

  def validate(document, schema, root, path)
    return [] if [true, {}].include?(schema)

    if (ref = schema["$ref"])
      return validate(document, resolve_ref(ref, root), root, path)
    end

    errors = []
    errors.concat(type_errors(document, schema, path))
    errors.concat(enum_errors(document, schema, path))
    errors.concat(const_errors(document, schema, path))
    errors.concat(minimum_errors(document, schema, path))
    errors.concat(required_errors(document, schema, path))
    errors.concat(property_errors(document, schema, root, path))
    errors.concat(item_errors(document, schema, root, path))
    errors.concat(conditional_errors(document, schema, root, path))
    schema.fetch("allOf", []).each do |sub|
      errors.concat(validate(document, sub, root, path))
    end
    errors
  end

  def resolve_ref(ref, root)
    pointer = ref.delete_prefix("#/")
    pointer.split("/").reduce(root) { |node, key| node.fetch(key) }
  end

  def type_errors(document, schema, path)
    return [] unless schema.key?("type")

    allowed = Array(schema["type"])
    return [] if allowed.any? { |type| type_match?(document, type) }

    ["#{path}: expected #{allowed.join(' or ')}, got #{document.class}"]
  end

  def type_match?(document, type)
    TYPES.fetch(type).any? { |klass| document.is_a?(klass) }
  end

  def enum_errors(document, schema, path)
    return [] unless schema.key?("enum")
    return [] if schema["enum"].any?(document)

    ["#{path}: #{document.inspect} is not one of #{schema['enum'].inspect}"]
  end

  def const_errors(document, schema, path)
    return [] unless schema.key?("const")
    return [] if document == schema["const"]

    ["#{path}: expected constant #{schema['const'].inspect}, got #{document.inspect}"]
  end

  def minimum_errors(document, schema, path)
    return [] unless schema.key?("minimum") && document.is_a?(Numeric)
    return [] if document >= schema["minimum"]

    ["#{path}: #{document} is below minimum #{schema['minimum']}"]
  end

  def required_errors(document, schema, path)
    return [] unless document.is_a?(Hash) && schema["required"]

    schema["required"].reject { |key| document.key?(key) }.map do |key|
      "#{path}: missing required property #{key.inspect}"
    end
  end

  def property_errors(document, schema, root, path)
    return [] unless document.is_a?(Hash) && schema["properties"]

    properties = schema["properties"]
    errors = properties.flat_map do |key, subschema|
      next [] unless document.key?(key)

      validate(document[key], subschema, root, "#{path}.#{key}")
    end
    if schema["additionalProperties"] == false
      unexpected = document.keys - properties.keys
      unexpected.each do |key|
        errors << "#{path}: unexpected property #{key.inspect}"
      end
    end
    errors
  end

  def item_errors(document, schema, root, path)
    return [] unless document.is_a?(Array) && schema["items"].is_a?(Hash)

    document.each_with_index.flat_map do |item, index|
      validate(item, schema["items"], root, "#{path}[#{index}]")
    end
  end

  def conditional_errors(document, schema, root, path)
    return [] unless schema.key?("if")

    if validate(document, schema["if"], root, path).empty?
      schema["then"] ? validate(document, schema["then"], root, path) : []
    elsif schema["else"]
      validate(document, schema["else"], root, path)
    else
      []
    end
  end
end
