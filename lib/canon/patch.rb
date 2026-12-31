# frozen_string_literal: true

module Canon
  # Standard patch formats over canon's canonical forms (moxml/canon#410).
  #
  # The comparison pipeline answers "are these equivalent?" and "what
  # differs?"; the patch layer answers "how do I turn one into the other?".
  # It emits the IETF and W3C patch formats — not a proprietary format —
  # so the result is consumable by the wider ecosystem:
  #
  # * RFC 6902 JSON Patch (with RFC 6901 JSON Pointers) for JSON and YAML,
  #   generated from canon's canonical data model (the same sorted-key,
  #   canonical-scalar equality the formatters define: a value that
  #   canonicalizes identically is not patched).
  # * RFC 7396 JSON Merge Patch: apply + a diff generator.
  #
  # Every generated patch satisfies the round-trip property
  #   apply(a, generate(a, b)) == canonical_form(b)
  # and `generate(a, a) == []`.
  #
  # Example:
  #   ops = Canon::Patch.generate('{"a":1,"b":2}', '{"b":2,"a":3}') # => [{"op"=>"replace", "path"=>"/a", "value"=>3}]
  #   Canon::Patch.apply('{"a":1,"b":2}', ops)                        # => "{\n  \"a\": 3,\n  \"b\": 2\n}"
  module Patch
    autoload :Xml, "canon/patch/xml"

    # RFC 6902 operation names.
    OPERATIONS = %w[add remove replace move copy test].freeze

    # Formats whose data model is a JSON-style tree (objects, arrays,
    # canonical scalars). XML rides RFC 5261 through its own lane.
    TREE_FORMATS = %i[json yaml toml].freeze

    # The array-diff walk is O(n*m) in element comparisons for the
    # position-anchored alignment. Past this many cells the diff emits a
    # single whole-array `replace` instead of walking: a patch the size
    # of the array is honest, a quadratic walk is not.
    ARRAY_DIFF_CELL_BUDGET = 4_000_000

    module_function

    # Generate an RFC 6902 JSON Patch from `from` to `to`.
    #
    # @param from [String, Hash, Array] the source document
    # @param to [String, Hash, Array] the target document
    # @param format [Symbol] :json or :yaml
    # @return [Array<Hash>] the RFC 6902 operations, in application order
    def generate(from, to, format: :json)
      return Xml.generate(from, to) if format.to_sym == :xml

      fmt = tree_format!(format)
      ops = []
      diff_value(load(from, fmt), load(to, fmt), [], ops, fmt)
      ops
    end

    # Apply an RFC 6902 JSON Patch and return the canonical form of the
    # patched document.
    #
    # @param document [String, Hash, Array] the document
    # @param patch [Array<Hash>, String] the operations (or a JSON text)
    # @param format [Symbol] :json or :yaml
    # @return [String] the patched document in the format's canonical form
    def apply(document, patch, format: :json)
      return Xml.apply(document, patch) if format.to_sym == :xml

      fmt = tree_format!(format)
      render(apply_data(load(document, fmt), patch, format: fmt), fmt)
    end

    # Apply an RFC 6902 JSON Patch to a document in data form.
    #
    # The input document is not mutated; the patched copy is returned.
    # Raises {PatchError} naming the failing operation when a pointer
    # does not resolve, an index is out of range, or a `test` fails.
    #
    # @param data [Object] the parsed document
    # @param patch [Array<Hash>, String] the operations (or a JSON text)
    # @param format [Symbol] :json or :yaml
    # @return [Object] the patched data
    def apply_data(data, patch, format: :json)
      fmt = tree_format!(format)
      work = deep_copy(data)
      load_ops(patch).each_with_index do |raw, index|
        operation = normalize_op(raw, index)
        work = apply_op(work, operation, fmt)
      end
      work
    end

    # Apply an RFC 7396 JSON Merge Patch and return the canonical form of
    # the patched document.
    #
    # @param target [String, Hash, Array] the document
    # @param patch [String, Hash, Array] the merge patch
    # @param format [Symbol] :json or :yaml
    # @return [String] the patched document in the format's canonical form
    def merge_patch(target, patch, format: :json)
      fmt = tree_format!(format)
      render(merge_patch_data(load(target, fmt), load(patch, fmt)), fmt)
    end

    # Apply an RFC 7396 merge patch to a document in data form.
    #
    # @param target [Object] the parsed document
    # @param patch [Object] the parsed merge patch
    # @return [Object] the patched data
    def merge_patch_data(target, patch)
      return deep_copy(patch) unless patch.is_a?(Hash)

      result = target.is_a?(Hash) ? deep_copy(target) : {}
      patch.each do |key, value|
        if value.nil?
          result.delete(key)
        else
          result[key] = merge_patch_data(result[key], value)
        end
      end
      result
    end

    # Generate the RFC 7396 merge patch taking `from` to `to`.
    #
    # RFC 7396 cannot represent a member whose patch value is null (null
    # is the delete operator), so a target carrying a null-valued member
    # is unrepresentable as a merge patch: {PatchUnrepresentableError}.
    #
    # @param from [String, Hash, Array] the source document
    # @param to [String, Hash, Array] the target document
    # @param format [Symbol] :json or :yaml
    # @return [Hash, Array, Object] the merge patch data
    def merge_generate(from, to, format: :json)
      fmt = tree_format!(format)
      merge_diff(load(from, fmt), load(to, fmt), [])
    end

    # Serialize a patch document (an RFC 6902 operations array or an
    # RFC 7396 merge patch object) to its JSON text.
    #
    # @param ops [Array<Hash>, Hash] the patch document data
    # @param pretty [Boolean] pretty-print the JSON (default)
    # @return [String] the JSON Patch document
    def serialize(ops, pretty: true)
      if pretty
        Canon::JsonParsing.pretty_generate(ops)
      else
        Canon::JsonParsing.generate(ops)
      end
    end

    # Parse a patch document (JSON text or an operations array) into the
    # operations array.
    #
    # @param patch [Array<Hash>, String] the patch
    # @return [Array<Hash>] the operations
    def load_ops(patch)
      ops = patch.is_a?(String) ? Canon::JsonParsing.parse(patch) : patch
      unless ops.is_a?(Array)
        raise PatchError.new("a patch document must be an array of operations")
      end

      ops
    end

    # -- generation ---------------------------------------------------------

    def diff_value(source, target, tokens, ops, fmt)
      if source.is_a?(Hash) && target.is_a?(Hash)
        diff_object(source, target, tokens, ops, fmt)
      elsif source.is_a?(Array) && target.is_a?(Array)
        diff_array(source, target, tokens, ops, fmt)
      elsif canonical_key(source, fmt) != canonical_key(target, fmt)
        ensure_operation_value!(target, tokens, fmt)
        ops << op_hash("replace", tokens, "value" => deep_copy(target))
      end
    end

    # A TOML date-time cannot be carried inside an RFC 6902 operation
    # (operations serialize as JSON, where a date-time would degrade to
    # a plain string): refuse the patch instead of silently changing the
    # value's type.
    def ensure_operation_value!(value, tokens, fmt)
      return unless fmt == :toml

      datetime = find_toml_datetime(value)
      return if datetime.nil?

      raise PatchUnrepresentableError,
            "a TOML date-time value (#{datetime}) cannot be carried in a " \
            "JSON Patch operation (at #{pointer_encode(tokens)})"
    end

    def find_toml_datetime(value)
      case value
      when Canon::Toml::Datetime
        value
      when Hash
        value.each_value do |item|
          found = find_toml_datetime(item)
          return found unless found.nil?
        end
        nil
      when Array
        value.each do |item|
          found = find_toml_datetime(item)
          return found unless found.nil?
        end
        nil
      end
    end

    def diff_object(source, target, tokens, ops, fmt)
      ensure_addressable!(source, tokens, fmt)
      (source.keys - target.keys).each do |key|
        ops << op_hash("remove", tokens + [key_token(key)])
      end
      target.each do |key, value|
        child = tokens + [key_token(key)]
        if source.key?(key)
          diff_value(source[key], value, child, ops, fmt)
        else
          ensure_operation_value!(value, child, fmt)
          ops << op_hash("add", child, "value" => deep_copy(value))
        end
      end
    end

    # Position-anchored array alignment. The walk simulates RFC 6902's
    # sequential application on the working copy, so every op's index is
    # valid at the moment it is applied: an element the target wants
    # later is moved, an unwanted slot is replaced in place, a new
    # element is inserted, and the surplus tail is removed last.
    def diff_array(source, target, tokens, ops, fmt)
      return if source.empty? && target.empty?

      if source.length * target.length > ARRAY_DIFF_CELL_BUDGET
        ensure_operation_value!(target, tokens, fmt)
        ops << op_hash("replace", tokens, "value" => deep_copy(target))
        return
      end

      source_keys = source.map { |value| canonical_key(value, fmt) }
      target_keys = target.map { |value| canonical_key(value, fmt) }
      work_keys = source_keys.dup
      index = 0
      while index < target.length
        if index < work_keys.length && work_keys[index] == target_keys[index]
          index += 1
          next
        end
        emit_array_step(target, target_keys, work_keys, tokens, ops, index, fmt)
        index += 1
      end
      surplus = work_keys.length - 1
      while surplus >= target.length
        ops << op_hash("remove", tokens + [surplus])
        surplus -= 1
      end
    end

    def emit_array_step(target, target_keys, work_keys, tokens, ops, index, fmt)
      wanted = target_keys[index]
      found = ((index + 1)...work_keys.length).find do |candidate|
        work_keys[candidate] == wanted
      end
      if found
        ops << {
          "op" => "move",
          "from" => pointer_encode(tokens + [found]),
          "path" => pointer_encode(tokens + [index]),
        }
        work_keys.insert(index, work_keys.delete_at(found))
      elsif index < work_keys.length &&
          !target_keys[((index + 1)..)].include?(work_keys[index])
        ensure_operation_value!(target[index], tokens + [index], fmt)
        ops << op_hash("replace", tokens + [index], "value" => deep_copy(target[index]))
        work_keys[index] = wanted
      else
        ensure_operation_value!(target[index], tokens + [index], fmt)
        ops << op_hash("add", tokens + [index], "value" => deep_copy(target[index]))
        work_keys.insert(index, wanted)
      end
    end

    def merge_diff(source, target, tokens)
      if source.is_a?(Hash) && target.is_a?(Hash)
        ensure_addressable!(source, tokens, :json)
        patch = {}
        (source.keys - target.keys).each { |key| patch[key] = nil }
        target.each do |key, value|
          child = tokens + [key_token(key)]
          patch[key] = if source.key?(key)
                         merge_diff(source[key], value, child)
                       else
                         reject_nulls!(value, child)
                         deep_copy(value)
                       end
        end
        patch
      else
        reject_nulls!(target, tokens)
        deep_copy(target)
      end
    end

    def reject_nulls!(value, tokens)
      return unless contains_null?(value)

      raise PatchUnrepresentableError,
            "RFC 7396 cannot represent a null value (at #{pointer_encode(tokens)})"
    end

    def contains_null?(value)
      return true if value.nil?

      case value
      when Hash then value.any? { |_key, item| contains_null?(item) }
      when Array then value.any? { |item| contains_null?(item) }
      else false
      end
    end

    def op_hash(name, tokens, extra = {})
      { "op" => name, "path" => pointer_encode(tokens) }.merge(extra)
    end

    # -- application --------------------------------------------------------

    def apply_op(doc, operation, fmt)
      name = operation.fetch("op")
      tokens = pointer_decode(operation.fetch("path"))
      case name
      when "add"
        add_value(doc, tokens, operation, fmt)
      when "remove"
        remove_value(doc, tokens, operation, fmt)
      when "replace"
        replace_value(doc, tokens, operation, fmt)
      when "move"
        from = pointer_decode(operation.fetch("from"))
        value = fetch_value(doc, from, operation, fmt)
        remove_value(doc, from, operation, fmt)
        add_value(doc, tokens, operation.merge("value" => value), fmt)
      when "copy"
        from = pointer_decode(operation.fetch("from"))
        add_value(doc, tokens, operation.merge("value" => fetch_value(doc, from, operation, fmt)), fmt)
      when "test"
        existing = fetch_value(doc, tokens, operation, fmt)
        unless canonical_key(existing, fmt) == canonical_key(operation["value"], fmt)
          raise PatchError.new("test operation failed at #{operation['path']}",
                               operation: operation)
        end
        doc
      else
        raise PatchError.new("unknown patch operation #{name.inspect}", operation: operation)
      end
    end

    def add_value(doc, tokens, operation, fmt)
      return deep_copy(operation["value"]) if tokens.empty?

      parent, token = resolve_parent(doc, tokens, operation, fmt)
      if parent.is_a?(Hash)
        parent[hash_key(parent, token, fmt) || token] = deep_copy(operation["value"])
      elsif parent.is_a?(Array)
        if token == "-"
          parent.push(deep_copy(operation["value"]))
        else
          index = array_index(token)
          unless index && index <= parent.length
            raise PatchError.new("add index out of range at #{operation['path']}", operation: operation)
          end

          parent.insert(index, deep_copy(operation["value"]))
        end
      else
        raise PatchError.new("cannot add into a scalar at #{operation['path']}", operation: operation)
      end
      doc
    end

    def remove_value(doc, tokens, operation, fmt)
      if tokens.empty?
        raise PatchError.new("cannot remove the document root", operation: operation)
      end

      parent, token = resolve_parent(doc, tokens, operation, fmt)
      if parent.is_a?(Hash)
        key = hash_key(parent, token, fmt)
        raise PatchError.new("no member at #{operation['path']}", operation: operation) if key.nil?

        parent.delete(key)
      elsif parent.is_a?(Array)
        index = array_index(token)
        unless index && index < parent.length
          raise PatchError.new("remove index out of range at #{operation['path']}", operation: operation)
        end

        parent.delete_at(index)
      else
        raise PatchError.new("cannot remove from a scalar at #{operation['path']}", operation: operation)
      end
      doc
    end

    def replace_value(doc, tokens, operation, fmt)
      return deep_copy(operation["value"]) if tokens.empty?

      parent, token = resolve_parent(doc, tokens, operation, fmt)
      if parent.is_a?(Hash)
        key = hash_key(parent, token, fmt)
        raise PatchError.new("no member at #{operation['path']}", operation: operation) if key.nil?

        parent[key] = deep_copy(operation["value"])
      elsif parent.is_a?(Array)
        index = array_index(token)
        unless index && index < parent.length
          raise PatchError.new("replace index out of range at #{operation['path']}", operation: operation)
        end

        parent[index] = deep_copy(operation["value"])
      else
        raise PatchError.new("cannot replace inside a scalar at #{operation['path']}", operation: operation)
      end
      doc
    end

    def fetch_value(doc, tokens, operation, fmt)
      return doc if tokens.empty?

      parent, token = resolve_parent(doc, tokens, operation, fmt)
      if parent.is_a?(Hash)
        key = hash_key(parent, token, fmt)
        raise PatchError.new("no member at #{operation['path']}", operation: operation) if key.nil?

        parent[key]
      elsif parent.is_a?(Array)
        index = array_index(token)
        unless index && index < parent.length
          raise PatchError.new("index out of range at #{operation['path']}", operation: operation)
        end

        parent[index]
      else
        raise PatchError.new("cannot descend into a scalar at #{operation['path']}", operation: operation)
      end
    end

    def resolve_parent(doc, tokens, operation, fmt)
      parent = doc
      tokens[0...-1].each do |token|
        parent = if parent.is_a?(Hash)
                   key = hash_key(parent, token, fmt)
                   if key.nil?
                     raise PatchError.new(
                       "pointer does not resolve at #{operation['path']}", operation: operation
                     )
                   end
                   parent[key]
                 elsif parent.is_a?(Array)
                   index = array_index(token)
                   unless index && index < parent.length
                     raise PatchError.new(
                       "pointer does not resolve at #{operation['path']}", operation: operation
                     )
                   end
                   parent[index]
                 else
                   raise PatchError.new(
                     "pointer does not resolve at #{operation['path']}", operation: operation
                   )
                 end
      end
      [parent, tokens.last]
    end

    # RFC 6901 pointer parsing.
    def pointer_encode(tokens)
      return "" if tokens.empty?

      "/#{tokens.map { |token| escape_token(token) }.join('/')}"
    end

    def pointer_decode(pointer)
      unless pointer.is_a?(String)
        raise PatchError.new("a pointer must be a string, got #{pointer.inspect}")
      end
      return [] if pointer.empty?
      unless pointer.start_with?("/")
        raise PatchError.new("invalid pointer #{pointer.inspect} (must start with /)")
      end

      pointer[1..].split("/", -1).map { |token| unescape_token(token) }
    end

    def escape_token(token)
      token.to_s.gsub("~", "~0").gsub("/", "~1")
    end

    def unescape_token(token)
      token.gsub("~1", "/").gsub("~0", "~")
    end

    def array_index(token)
      return nil unless token.match?(/\A(?:0|[1-9]\d*)\z/)

      Integer(token, 10)
    end

    # Mapping keys are addressed by their pointer spelling. A string key
    # is addressed exactly; a non-string scalar key (YAML symbols,
    # integers, nil) by its `to_s` spelling whenever that is unambiguous.
    def hash_key(hash, token, fmt)
      return token if hash.key?(token)
      return nil unless fmt == :yaml

      found = hash.keys.find { |key| !key.is_a?(String) && key.to_s == token }
      found.nil? ? nil : found
    end

    def key_token(key)
      key.is_a?(String) ? key : key.to_s
    end

    def ensure_addressable!(hash, tokens, fmt)
      return unless fmt == :yaml

      collisions = hash.keys.group_by { |key| key_token(key) }
        .find { |_token, keys| keys.length > 1 }
      return if collisions.nil?

      raise PatchUnrepresentableError,
            "YAML mapping keys #{collisions[1].map(&:inspect).join(' / ')} " \
            "share the pointer spelling #{pointer_encode(tokens + [collisions[0]])}"
    end

    # -- document I/O -------------------------------------------------------

    def tree_format!(format)
      fmt = format.to_sym
      return fmt if TREE_FORMATS.include?(fmt)

      raise Canon::Error, "Unsupported patch format: #{format}"
    end

    def load(document, fmt)
      return document unless document.is_a?(String)

      if fmt == :json
        Canon::Formatters::JsonFormatter.parse(document)
      elsif fmt == :toml
        Canon::Toml.parse(document)
      else
        Canon::Formatters::YamlFormatter.parse(document)
      end
    end

    def render(data, fmt)
      if fmt == :json
        if data.is_a?(Hash) || data.is_a?(Array)
          Canon::Formatters::JsonFormatter.format(data)
        else
          # a scalar root: the formatter's validator accepts only text or
          # a container, so render through the same two steps format runs
          sorted = Canon::Formatters::JsonFormatter.sort_json_keys(data)
          Canon::JsonParsing.pretty_generate(sorted)
        end
      elsif fmt == :toml
        begin
          Canon::Toml.format(data)
        rescue Canon::TomlError => e
          raise PatchUnrepresentableError, e.message
        end
      elsif data.is_a?(Hash) || data.is_a?(Array)
        Canon::Formatters::YamlFormatter.format(data)
      else
        sorted = Canon::Formatters::YamlFormatter.sort_yaml_keys(data)
        Canon::YamlParsing.dump(sorted)
      end
    end

    # The value's canonical bytes in the format: the equality relation
    # the patch layer, the formatters and the digest all share.
    def canonical_key(value, fmt)
      if fmt == :json
        sorted = Canon::Formatters::JsonFormatter.sort_json_keys(value)
        Canon::JsonParsing.generate(sorted)
      elsif fmt == :toml
        Canon::Toml.value_text(value)
      else
        sorted = Canon::Formatters::YamlFormatter.sort_yaml_keys(value)
        Canon::YamlParsing.dump(sorted)
      end
    end

    def deep_copy(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, item), copy|
          copy[deep_copy(key)] = deep_copy(item)
        end
      when Array
        value.map { |item| deep_copy(item) }
      when String
        value.dup
      else
        value
      end
    end

    def normalize_op(raw, index)
      unless raw.is_a?(Hash)
        raise PatchError.new("operation #{index} is not an object")
      end

      op = raw.transform_keys(&:to_s)
      name = op["op"]
      unless OPERATIONS.include?(name)
        raise PatchError.new("operation #{index}: unknown op #{name.inspect}")
      end
      unless op.key?("path")
        raise PatchError.new("operation #{index}: missing path")
      end
      if %w[move copy].include?(name) && !op.key?("from")
        raise PatchError.new("operation #{index}: #{name} needs from")
      end
      if %w[add replace test].include?(name) && !op.key?("value")
        raise PatchError.new("operation #{index}: #{name} needs value")
      end

      op
    end
  end
end
