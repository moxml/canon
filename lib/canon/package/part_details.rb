# frozen_string_literal: true

require "openssl"

module Canon
  module Package
    # One leaf-level structured difference inside a part: a relationship
    # entry or field, a content-types entry or field, or a raw media /
    # font / embedded part, with a stable report path and content or
    # value digests.
    class PartDetail
      KINDS = %i[added removed changed].freeze

      attr_reader :path, :kind, :field, :before, :after, :digest_a, :digest_b

      # rubocop:disable-next Metrics/ParameterLists
      def initialize(path:, kind:, field: nil, before: nil, after: nil,
                     digest_a: nil, digest_b: nil)
        unless KINDS.include?(kind)
          raise ArgumentError, "Unknown part detail kind: #{kind.inspect}"
        end

        @path = path.to_s
        @kind = kind
        @field = field
        @before = before
        @after = after
        @digest_a = digest_a
        @digest_b = digest_b
        freeze
      end

      def to_h
        {
          path: @path,
          kind: @kind,
          field: @field,
          before: @before,
          after: @after,
          digest_a: @digest_a,
          digest_b: @digest_b,
        }
      end

      def ==(other)
        other.is_a?(PartDetail) && other.to_h == to_h
      end
      alias eql? ==

      def hash
        [self.class, @path, @kind, @field, @before, @after, @digest_a,
         @digest_b].hash
      end
    end

    # Builds leaf-level {PartDetail} diffs for package part families
    # (moxml/canon#536): `.rels` relationships and
    # `[Content_Types].xml` entries/fields are parsed and compared
    # structurally; media, fonts and embedded parts report stable paths
    # with content digests and sizes.
    module PartDetails
      RELATIONSHIPS_NS =
        "http://schemas.openxmlformats.org/package/2006/relationships"
      CONTENT_TYPES_NS =
        "http://schemas.openxmlformats.org/package/2006/content-types"
      RELATIONSHIP_FIELDS = %i[type target target_mode].freeze

      module_function

      # @param archive_a [Archive, nil] first package (nil for added)
      # @param archive_b [Archive, nil] second package (nil for removed)
      # @param part_a [Part, nil] first part record
      # @param part_b [Part, nil] second part record
      # @param kind [Symbol] `:added`, `:removed` or `:changed`
      # @param algorithm [String] OpenSSL digest name
      # @return [Array<PartDetail>]
      def details_for(archive_a:, archive_b:, part_a:, part_b:, kind:,
                      algorithm:)
        part = part_b || part_a
        family = PartFamilies.family_for(part.path, part.content_type)
        case family
        when :relationships
          relationship_details(part.path, content(archive_a, part_a),
                               content(archive_b, part_b), algorithm)
        when :content_types
          content_types_details(part.path, content(archive_a, part_a),
                                content(archive_b, part_b), algorithm)
        when :media, :font, :embedded
          raw_details(part_a, part_b, kind)
        else
          []
        end
      end

      def content(archive, part)
        return nil if archive.nil? || part.nil?

        archive.content(part.path)
      end

      def relationship_details(path, content_a, content_b, algorithm)
        entries_a = parse_relationships(content_a, path)
        entries_b = parse_relationships(content_b, path)
        details = []
        (entries_a.keys | entries_b.keys).sort.each do |id|
          before = entries_a[id]
          after = entries_b[id]
          base = "#{path}#/Relationship[@Id='#{escape_id(id)}']"
          if before.nil?
            details << added_detail(base, after, algorithm)
          elsif after.nil?
            details << removed_detail(base, before, algorithm)
          else
            RELATIONSHIP_FIELDS.each do |field|
              next if before[field] == after[field]

              details << changed_detail(
                "#{base}/#{field}", field, before[field], after[field],
                algorithm
              )
            end
          end
        end
        details.sort_by { |detail| [detail.path, detail.kind.to_s] }
      end

      def content_types_details(path, content_a, content_b, algorithm)
        defaults_a, overrides_a = parse_content_types(content_a, path)
        defaults_b, overrides_b = parse_content_types(content_b, path)
        details = []
        details.concat(default_details(path, defaults_a, defaults_b, algorithm))
        details.concat(override_details(path, overrides_a, overrides_b, algorithm))
        details.sort_by { |detail| [detail.path, detail.kind.to_s] }
      end

      def default_details(path, entries_a, entries_b, algorithm)
        (entries_a.keys | entries_b.keys).sort.filter_map do |key|
          before = entries_a[key]
          after = entries_b[key]
          base = "#{path}#/Default[@Extension='#{escape_id(key)}']"
          if before.nil?
            added_detail(base, after, algorithm)
          elsif after.nil?
            removed_detail(base, before, algorithm)
          else
            changed_detail_for_entry(base, before, after, algorithm,
                                     :content_type)
          end
        end
      end

      def override_details(path, entries_a, entries_b, algorithm)
        (entries_a.keys | entries_b.keys).sort.filter_map do |key|
          before = entries_a[key]
          after = entries_b[key]
          part_name = (after || before)[:part_name]
          base = "#{path}#/Override[@PartName='#{escape_id(part_name)}']"
          if before.nil?
            added_detail(base, after, algorithm)
          elsif after.nil?
            removed_detail(base, before, algorithm)
          else
            changed_detail_for_entry(base, before, after, algorithm,
                                     :content_type)
          end
        end
      end

      def changed_detail_for_entry(base, before, after, algorithm, field)
        return nil if before[field] == after[field]

        changed_detail("#{base}/#{field}", field, before[field],
                       after[field], algorithm)
      end

      def added_detail(path, entry, algorithm)
        PartDetail.new(path: path, kind: :added, before: nil, after: entry,
                       digest_a: nil, digest_b: digest_value(algorithm, entry))
      end

      def removed_detail(path, entry, algorithm)
        PartDetail.new(path: path, kind: :removed, before: entry, after: nil,
                       digest_a: digest_value(algorithm, entry),
                       digest_b: nil)
      end

      def changed_detail(path, field, before, after, algorithm)
        PartDetail.new(
          path: path, kind: :changed, field: field,
          before: before, after: after,
          digest_a: digest_value(algorithm, before),
          digest_b: digest_value(algorithm, after)
        )
      end

      def raw_details(part_a, part_b, kind)
        if kind == :added || part_a.nil?
          return [raw_leaf(part_b.path, :added, nil, snapshot(part_b),
                           part_b.digest)]
        end
        if kind == :removed || part_b.nil?
          return [raw_leaf(part_a.path, :removed, snapshot(part_a), nil,
                           part_a.digest)]
        end

        [PartDetail.new(
          path: part_b.path, kind: :changed,
          before: snapshot(part_a), after: snapshot(part_b),
          digest_a: part_a.digest, digest_b: part_b.digest
        )]
      end

      def raw_leaf(path, kind, before, after, digest)
        PartDetail.new(
          path: path, kind: kind, before: before, after: after,
          digest_a: kind == :removed ? digest : nil,
          digest_b: kind == :added ? digest : nil
        )
      end

      def snapshot(part)
        { size: part.size, digest: part.digest }
      end

      def parse_relationships(content, path)
        return {} if content.nil?

        root = parse_root(content, path, "Relationships", RELATIONSHIPS_NS)
        entries = {}
        each_element(root) do |element|
          next unless element_name?(element, "Relationship",
                                    RELATIONSHIPS_NS)

          id = attribute(element, "Id")
          if id.nil? || id.empty?
            raise PartParseError,
                  "relationship without Id in #{path.inspect}"
          end
          if entries.key?(id)
            raise PartParseError,
                  "duplicate relationship Id #{id.inspect} in #{path.inspect}"
          end

          entries[id] = {
            id: id,
            type: attribute(element, "Type"),
            target: attribute(element, "Target"),
            target_mode: attribute(element, "TargetMode"),
          }
        end
        entries
      end

      def parse_content_types(content, path)
        return [{}, {}] if content.nil?

        root = parse_root(content, path, "Types", CONTENT_TYPES_NS)
        defaults = {}
        overrides = {}
        each_element(root) do |element|
          if element_name?(element, "Default", CONTENT_TYPES_NS)
            parse_default(element, defaults, path)
          elsif element_name?(element, "Override", CONTENT_TYPES_NS)
            parse_override(element, overrides, path)
          end
        end
        [defaults, overrides]
      end

      def parse_default(element, entries, path)
        extension = attribute(element, "Extension")
        content_type = attribute(element, "ContentType")
        if extension.nil? || extension.empty? ||
            content_type.nil? || content_type.empty?
          raise PartParseError,
                "malformed content-type Default in #{path.inspect}"
        end

        key = extension.downcase
        if entries.key?(key)
          raise PartParseError,
                "duplicate content-type Default #{extension.inspect} " \
                "in #{path.inspect}"
        end
        entries[key] = { extension: extension, content_type: content_type }
      end

      def parse_override(element, entries, path)
        part_name = attribute(element, "PartName")
        content_type = attribute(element, "ContentType")
        if part_name.nil? || part_name.empty? ||
            content_type.nil? || content_type.empty?
          raise PartParseError,
                "malformed content-type Override in #{path.inspect}"
        end

        key = part_name.downcase
        if entries.key?(key)
          raise PartParseError,
                "duplicate content-type Override #{part_name.inspect} " \
                "in #{path.inspect}"
        end
        entries[key] = {
          part_name: part_name,
          content_type: content_type,
        }
      end

      def parse_root(content, path, root_name, namespace)
        text = Parts.decode_text(content.b, path)
        document = Canon::XmlParsing.parse(text)
        root = document.root
        unless root && element_name?(root, root_name, namespace)
          raise PartParseError,
                "unexpected root element in package part #{path.inspect}"
        end

        root
      rescue PackageError
        raise
      rescue StandardError => e
        raise PartParseError,
              "cannot parse package part #{path.inspect}: " \
              "#{e.class}: #{e.message}"
      end

      def each_element(node, &block)
        return unless Canon::XmlParsing.element?(node)

        yield node
        Canon::XmlParsing.children(node).each do |child|
          each_element(child, &block)
        end
      end

      def element_name?(node, name, namespace)
        Canon::XmlParsing.element?(node) &&
          Canon::XmlParsing.name(node) == name &&
          Canon::XmlParsing.namespace_uri(node).to_s == namespace
      end

      def attribute(element, name)
        Canon::XmlParsing.attributes(element).each do |attr|
          return attr.value.to_s if attr.name == name
        end
        nil
      end

      def escape_id(value)
        value.to_s.gsub("'", "&apos;")
      end

      def digest_value(algorithm, value)
        canonical = json_value(value)
        OpenSSL::Digest.new(algorithm)
          .hexdigest(Canon::Json::JCS.serialize(canonical))
      end

      def json_value(value)
        case value
        when Hash
          value.each_with_object({}) do |(key, child), result|
            result[key.to_s] = json_value(child)
          end
        when Array
          value.map { |child| json_value(child) }
        else
          value
        end
      end
    end
  end
end
