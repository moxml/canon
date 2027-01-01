# frozen_string_literal: true

module Canon
  module Package
    module Docx
      # WordprocessingML main namespace (transitional OOXML).
      W_NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

      # The main document part path.
      DOCUMENT_PART = "word/document.xml"

      # Deterministic defaults for revision metadata.
      DEFAULT_AUTHOR = "Canon"
      DEFAULT_DATE = "2000-01-01T00:00:00Z"

      # One body paragraph reduced to its text and paragraph style.
      class Paragraph
        attr_reader :text, :style

        def initialize(text:, style: nil)
          @text = text.to_s
          @style = style
          freeze
        end

        def to_h
          { text: @text, style: @style }
        end

        def ==(other)
          other.is_a?(Paragraph) && other.text == @text &&
            other.style == @style
        end
        alias eql? ==

        def hash
          [self.class, @text, @style].hash
        end
      end

      # One tracked revision read from a WordprocessingML document:
      # an inserted/deleted/moved run or a paragraph-mark revision.
      class TrackedChange
        KINDS = %i[insert delete move_from move_to].freeze
        SCOPES = %i[run paragraph_mark].freeze

        attr_reader :path, :kind, :text, :author, :date, :revision_id,
                    :paragraph_index, :scope, :name

        # rubocop:disable-next Metrics/ParameterLists
        def initialize(path:, kind:, text: nil, author: nil, date: nil,
                       revision_id: nil, paragraph_index: nil,
                       scope: :run, name: nil)
          unless KINDS.include?(kind)
            raise ArgumentError, "Unknown tracked change kind: #{kind.inspect}"
          end
          unless SCOPES.include?(scope)
            raise ArgumentError,
                  "Unknown tracked change scope: #{scope.inspect}"
          end

          @path = path.to_s
          @kind = kind
          @text = text
          @author = author
          @date = date
          @revision_id = revision_id
          @paragraph_index = paragraph_index
          @scope = scope
          @name = name
          freeze
        end

        def insert?
          @kind == :insert
        end

        def delete?
          @kind == :delete
        end

        def move_from?
          @kind == :move_from
        end

        def move_to?
          @kind == :move_to
        end

        def moved?
          move_from? || move_to?
        end

        def paragraph_mark?
          @scope == :paragraph_mark
        end

        def to_h
          {
            path: @path,
            kind: @kind,
            text: @text,
            author: @author,
            date: @date,
            revision_id: @revision_id,
            paragraph_index: @paragraph_index,
            scope: @scope,
            name: @name,
          }
        end

        def ==(other)
          other.is_a?(TrackedChange) && other.to_h == to_h
        end
        alias eql? ==

        def hash
          [self.class, @path, @kind, @text, @author, @date, @revision_id,
           @paragraph_index, @scope, @name].hash
        end
      end

      # Parses `w:ins` / `w:del` / `w:moveFrom` / `w:moveTo` revision
      # elements from a WordprocessingML document part into ordered
      # {TrackedChange} entries with stable paths.
      module TrackedParser
        REVISIONS = {
          "ins" => :insert,
          "del" => :delete,
          "moveFrom" => :move_from,
          "moveTo" => :move_to,
        }.freeze
        DELETED_KINDS = %i[delete move_from].freeze
        BASE_PATH = "/w:document/w:body/w:p[%d]"

        module_function

        def parse(xml)
          body = Nodes.root_document_body(xml)
          entries = []
          Nodes.children(body, "p").each_with_index do |paragraph, index|
            collect_paragraph(paragraph, index + 1, entries)
          end
          entries
        end

        def collect_paragraph(paragraph, index, entries)
          counts = Hash.new(0)
          mark_revisions(paragraph, index, entries, counts)
          collect_children(paragraph, index, entries, counts)
        end

        def mark_revisions(paragraph, index, entries, counts)
          props = Nodes.first_child(paragraph, "pPr")
          run_props = Nodes.first_child(props, "rPr")
          base = format(BASE_PATH, index)
          Nodes.children(run_props).each do |child|
            next unless namespace?(child)

            name = Canon::XmlParsing.name(child)
            kind = REVISIONS[name]
            next unless kind

            occurrence = next_count(counts, "mark/#{name}")
            path = format("%<base>s/w:pPr/w:rPr/w:%<name>s[%<occ>d]",
                          base: base, name: name, occ: occurrence)
            entries << build_entry(child, kind, index, :paragraph_mark,
                                   path, false)
          end
        end

        def collect_children(node, index, entries, counts)
          base = format(BASE_PATH, index)
          Nodes.children(node).each do |child|
            next unless namespace?(child)

            name = Canon::XmlParsing.name(child)
            next if name == "pPr"

            kind = REVISIONS[name]
            if kind
              occurrence = next_count(counts, "run/#{name}")
              path = format("%<base>s/w:%<name>s[%<occ>d]",
                            base: base, name: name, occ: occurrence)
              include_deleted = DELETED_KINDS.include?(kind)
              entries << build_entry(child, kind, index, :run, path,
                                     include_deleted)
            else
              collect_children(child, index, entries, counts)
            end
          end
        end

        def namespace?(node)
          Canon::XmlParsing.namespace_uri(node).to_s == W_NS
        end

        def next_count(counts, key)
          counts[key] += 1
        end

        def build_entry(element, kind, paragraph_index, scope, path,
                        include_deleted)
          text = if scope == :run
                   Nodes.extract_text(element,
                                      include_deleted: include_deleted)
                 end
          TrackedChange.new(
            path: path,
            kind: kind,
            text: text,
            author: Nodes.attr(element, "author"),
            date: Nodes.attr(element, "date"),
            revision_id: parse_revision_id(Nodes.attr(element, "id")),
            paragraph_index: paragraph_index,
            scope: scope,
            name: Nodes.attr(element, "name"),
          )
        end

        def parse_revision_id(value)
          return nil if value.nil?
          return value.to_i if value.match?(/\A\d+\z/)

          value
        end
      end

      # Shared WordprocessingML XML helpers over Canon's parsed tree.
      module Nodes
        module_function

        def element?(node, name = nil)
          return false unless Canon::XmlParsing.element?(node)
          return true if name.nil?

          Canon::XmlParsing.name(node) == name &&
            Canon::XmlParsing.namespace_uri(node).to_s == W_NS
        end

        def children(node, name = nil)
          Canon::XmlParsing.children(node).select do |child|
            element?(child, name)
          end
        end

        def first_child(node, name)
          children(node, name).first
        end

        def attr(node, name)
          return nil if node.nil?

          Canon::XmlParsing.attributes(node).each do |attribute|
            return attribute.value.to_s if attribute.name == name
          end
          nil
        end

        def text_content(node)
          Canon::XmlParsing.text_content(node).to_s
        end

        # Text of a paragraph/run subtree: `w:t` text plus tabs and breaks.
        # Deleted text (`w:delText`) is ignored unless +include_deleted+.
        def extract_text(node, include_deleted: false)
          out = +""
          Canon::XmlParsing.children(node).each do |child|
            next unless Canon::XmlParsing.element?(child)

            name = Canon::XmlParsing.name(child)
            namespace = Canon::XmlParsing.namespace_uri(child).to_s
            if namespace == W_NS
              case name
              when "t"
                out << text_content(child)
              when "delText"
                out << text_content(child) if include_deleted
              when "tab"
                out << "\t"
              when "br", "cr"
                out << "\n"
              when "pPr"
                next
              else
                out << extract_text(child, include_deleted: include_deleted)
              end
            else
              out << extract_text(child, include_deleted: include_deleted)
            end
          end
          out
        end

        def paragraph_style(paragraph)
          props = first_child(paragraph, "pPr")
          style = first_child(props, "pStyle")
          attr(style, "val")
        end

        def root_document_body(xml)
          tree = Canon::XmlParsing.parse(xml)
          root = tree.root
          unless element?(root, "document")
            raise InvalidDocxError,
                  "Not a WordprocessingML document " \
                  "(root #{Canon::XmlParsing.name(root).inspect})"
          end

          body = first_child(root, "body")
          raise InvalidDocxError, "WordprocessingML document has no body" if body.nil?

          body
        rescue PartParseError, InvalidDocxError
          raise
        rescue StandardError => e
          raise PartParseError,
                "cannot parse WordprocessingML document: " \
                "#{e.class}: #{e.message}"
        end
      end

      # A parsed WordprocessingML main document part: its body
      # paragraphs in document order.
      class Document
        attr_reader :paragraphs

        def self.parse(xml)
          body = Nodes.root_document_body(xml)
          paragraphs = Nodes.children(body, "p").map do |paragraph|
            Paragraph.new(
              text: Nodes.extract_text(paragraph),
              style: Nodes.paragraph_style(paragraph),
            )
          end
          new(paragraphs)
        end

        def initialize(paragraphs)
          @paragraphs = paragraphs.freeze
        end

        def to_xml
          Docx.wrap_document_xml(@paragraphs.map do |paragraph|
            Renderer.clean_paragraph(paragraph.style, paragraph.text)
          end)
        end
      end

      # XML rendering for tracked and clean WordprocessingML documents.
      module Renderer
        module_function

        def escape_text(value)
          value.to_s
            .gsub("&", "&amp;")
            .gsub("<", "&lt;")
            .gsub(">", "&gt;")
        end

        def escape_attr(value)
          escape_text(value).gsub('"', "&quot;")
        end

        def revision_attrs(id, author, date)
          %(w:id="#{id}" w:author="#{escape_attr(author)}" ) +
            %(w:date="#{escape_attr(date)}")
        end

        def paragraph_props(style, mark_revision)
          return "" if style.nil? && mark_revision.nil?

          out = +"<w:pPr>"
          if style
            out << %(<w:pStyle w:val="#{escape_attr(style)}"/>)
          end
          if mark_revision
            tag, id, author, date = mark_revision
            out << "<w:rPr><w:#{tag} " <<
              revision_attrs(id, author, date) << "/></w:rPr>"
          end
          out << "</w:pPr>"
          out
        end

        def paragraph(style:, content: "", mark_revision: nil)
          props = paragraph_props(style, mark_revision)
          return props.empty? ? "<w:p/>" : "<w:p>#{props}</w:p>" if content.empty?

          "<w:p>#{props}#{content}</w:p>"
        end

        def run(text)
          %(<w:r><w:t xml:space="preserve">#{escape_text(text)}</w:t></w:r>)
        end

        def clean_paragraph(style, text)
          paragraph(style: style, content: text.empty? ? "" : run(text))
        end

        def inserted_run(text, id, author, date)
          %(<w:ins #{revision_attrs(id, author, date)}>#{run(text)}</w:ins>)
        end

        def deleted_run(text, id, author, date)
          attrs = revision_attrs(id, author, date)
          %(<w:del #{attrs}><w:r><w:delText xml:space="preserve">) +
            "#{escape_text(text)}</w:delText></w:r></w:del>"
        end
      end

      # Resolves `w:ins` / `w:del` tracked changes in a WordprocessingML
      # document part into the accepted or rejected clean document.
      module Resolver
        module_function

        MODES = %i[accept reject].freeze

        def resolve(xml, mode:)
          mode = mode.to_sym
          unless MODES.include?(mode)
            raise ArgumentError,
                  "mode must be :accept or :reject, got #{mode.inspect}"
          end

          body = Nodes.root_document_body(xml)
          paragraphs = Nodes.children(body, "p").filter_map do |paragraph|
            resolve_paragraph(paragraph, mode)
          end
          Docx.wrap_document_xml(paragraphs)
        end

        def resolve_paragraph(paragraph, mode)
          style = Nodes.paragraph_style(paragraph)
          mark_revision = paragraph_mark_revision(paragraph)
          events = []
          Nodes.children(paragraph).each do |child|
            name = Canon::XmlParsing.name(child)
            next unless Canon::XmlParsing.namespace_uri(child).to_s == W_NS

            case name
            when "r"
              events << [:normal, Nodes.extract_text(child)]
            when "ins"
              events << [:inserted, Nodes.extract_text(child)]
            when "del"
              events << [:deleted,
                         Nodes.extract_text(child, include_deleted: true)]
            end
          end
          resolve_clean_paragraph(style, mark_revision, events, mode)
        end

        def paragraph_mark_revision(paragraph)
          props = Nodes.first_child(paragraph, "pPr")
          run_props = Nodes.first_child(props, "rPr")
          return nil if run_props.nil?

          Nodes.children(run_props).each do |child|
            name = Canon::XmlParsing.name(child)
            return :ins if name == "ins"
            return :del if name == "del"
          end
          nil
        end

        def resolve_clean_paragraph(style, mark, events, mode)
          allowed = mode == :accept ? %i[normal inserted] : %i[normal deleted]
          text = events.filter_map do |type, content|
            content if allowed.include?(type)
          end.join
          if mode == :accept
            return nil if mark == :del && text.empty?
          elsif mark == :ins && text.empty?
            return nil
          end

          Renderer.clean_paragraph(style, text)
        end
      end

      # The tracked-changes rendering of a before/after document pair:
      # the tracked `word/document.xml`, its accepted and rejected
      # resolutions, summary counts, and DOCX package builders.
      class TrackedChanges
        attr_reader :author, :date

        def initialize(before_document_xml:, after_document_xml:,
                       base_parts: nil, author: DEFAULT_AUTHOR,
                       date: DEFAULT_DATE)
          @before_document = Document.parse(before_document_xml)
          @after_document = Document.parse(after_document_xml)
          @base_parts = base_parts
          @author = author.to_s
          @date = date.to_s
          @revision_id = 0
          @summary = nil
          @document_xml = nil
          @accepted_document_xml = nil
          @rejected_document_xml = nil
        end

        def before_paragraphs
          @before_document.paragraphs
        end

        def after_paragraphs
          @after_document.paragraphs
        end

        def document_xml
          @document_xml ||= build_document_xml
        end

        def accepted_document_xml
          @accepted_document_xml ||=
            Docx.resolve_tracked_xml(document_xml, mode: :accept)
        end

        def rejected_document_xml
          @rejected_document_xml ||=
            Docx.resolve_tracked_xml(document_xml, mode: :reject)
        end

        def summary
          document_xml
          @summary
        end

        def to_h
          { author: @author, date: @date, summary: summary }
        end

        def to_docx
          Docx.build_docx(base_parts, document_xml)
        end

        def accept
          Docx.build_docx(base_parts, accepted_document_xml)
        end

        def reject
          Docx.build_docx(base_parts, rejected_document_xml)
        end

        def ==(other)
          other.is_a?(TrackedChanges) && other.document_xml == document_xml &&
            other.author == @author && other.date == @date
        end
        alias eql? ==

        def hash
          [self.class, document_xml, @author, @date].hash
        end

        private

        def base_parts
          if @base_parts.nil?
            raise InvalidDocxError,
                  "TrackedChanges has no base package parts; create it " \
                  "through Canon::Package::Docx.tracked_changes"
          end

          @base_parts
        end

        def next_revision_id
          @revision_id += 1
        end

        def build_document_xml
          @summary = {
            paragraphs_before: before_paragraphs.length,
            paragraphs_after: after_paragraphs.length,
            inserted_paragraphs: 0,
            deleted_paragraphs: 0,
            changed_paragraphs: 0,
            insertions: 0,
            deletions: 0,
          }
          ops = Canon::Redline::SequenceDiff.edit_ops(
            before_paragraphs, after_paragraphs
          )
          out = build_ops(ops)
          Docx.wrap_document_xml(out)
        end

        def build_ops(ops)
          paragraphs = []
          index = 0
          while index < ops.length
            operation, item = ops[index]
            if operation == :equal
              paragraphs << Renderer.clean_paragraph(item.style, item.text)
              index += 1
            else
              index = build_change_block(ops, index, paragraphs)
            end
          end
          paragraphs
        end

        def build_change_block(ops, start, paragraphs)
          deletes = []
          inserts = []
          index = start
          while index < ops.length && ops[index][0] != :equal
            if ops[index][0] == :delete
              deletes << ops[index][1]
            else
              inserts << ops[index][1]
            end
            index += 1
          end
          paired = [deletes.length, inserts.length].min
          paired.times do |offset|
            paragraphs << changed_paragraph(deletes[offset],
                                            inserts[offset])
          end
          deletes[paired..].to_a.each do |paragraph|
            paragraphs << deleted_paragraph(paragraph)
          end
          inserts[paired..].to_a.each do |paragraph|
            paragraphs << inserted_paragraph(paragraph)
          end
          index
        end

        def changed_paragraph(before, after)
          content = +""
          Canon::Redline.word_diff(before.text, after.text).each do |segment|
            if segment.equal?
              content << Renderer.run(segment.text)
            elsif segment.insert?
              content << Renderer.inserted_run(
                segment.text, next_revision_id, author, date
              )
              @summary[:insertions] += 1
            else
              content << Renderer.deleted_run(
                segment.text, next_revision_id, author, date
              )
              @summary[:deletions] += 1
            end
          end
          @summary[:changed_paragraphs] += 1
          Renderer.paragraph(style: after.style, content: content)
        end

        def inserted_paragraph(paragraph)
          mark_id = next_revision_id
          @summary[:insertions] += 1
          content = if paragraph.text.empty?
                      ""
                    else
                      id = next_revision_id
                      @summary[:insertions] += 1
                      Renderer.inserted_run(paragraph.text, id, author, date)
                    end
          @summary[:inserted_paragraphs] += 1
          Renderer.paragraph(
            style: paragraph.style, content: content,
            mark_revision: [:ins, mark_id, author, date]
          )
        end

        def deleted_paragraph(paragraph)
          mark_id = next_revision_id
          @summary[:deletions] += 1
          content = if paragraph.text.empty?
                      ""
                    else
                      id = next_revision_id
                      @summary[:deletions] += 1
                      Renderer.deleted_run(paragraph.text, id, author, date)
                    end
          @summary[:deleted_paragraphs] += 1
          Renderer.paragraph(
            style: paragraph.style, content: content,
            mark_revision: [:del, mark_id, author, date]
          )
        end
      end

      module_function

      # Builds a tracked-changes DOCX comparison of two DOCX packages.
      #
      # @param before [String, Pathname, StringIO, IO] the before DOCX
      # @param after [String, Pathname, StringIO, IO] the after DOCX
      # @param author [String] revision author attribute
      # @param date [String] revision date attribute (ISO 8601)
      # @return [TrackedChanges]
      def tracked_changes(before, after, author: DEFAULT_AUTHOR,
                          date: DEFAULT_DATE, **limits)
        before_archive = Package.open(before, **limits)
        after_archive = Package.open(after, **limits)
        validate_archive!(before_archive)
        validate_archive!(after_archive)
        base_parts = archive_parts(after_archive)
        TrackedChanges.new(
          before_document_xml: document_xml_from(before_archive),
          after_document_xml: document_xml_from(after_archive),
          base_parts: base_parts,
          author: author,
          date: date,
        )
      end

      alias docx_tracked_changes tracked_changes

      module_function :docx_tracked_changes

      # Resolves a DOCX package containing tracked changes, accepting all
      # revisions.
      def accept(input, **limits)
        resolve_package(input, :accept, **limits)
      end

      # Resolves a DOCX package containing tracked changes, rejecting all
      # revisions.
      def reject(input, **limits)
        resolve_package(input, :reject, **limits)
      end

      # Resolves `w:ins` / `w:del` markup in a document part XML string.
      def resolve_tracked_xml(xml, mode:)
        Resolver.resolve(xml, mode: mode)
      end

      # Extracts the main document part XML from a DOCX package.
      def document_xml(input, **limits)
        archive = Package.open(input, **limits)
        validate_archive!(archive)
        document_xml_from(archive)
      end

      # Parses the body paragraphs of a DOCX package or document XML.
      def paragraphs(input, **limits)
        xml = if input.is_a?(String) && input.lstrip.start_with?("<")
                input
              else
                document_xml(input, **limits)
              end
        Document.parse(xml).paragraphs
      end

      # Reads the tracked changes (`w:ins`, `w:del`, `w:moveFrom`,
      # `w:moveTo`) from a DOCX package as ordered {TrackedChange}
      # entries with stable paths.
      def tracked_entries(input, **limits)
        TrackedParser.parse(document_xml(input, **limits))
      end

      # Deterministic counts over a list of {TrackedChange} entries.
      def tracked_change_summary(entries)
        list = Array(entries)
        counts = Hash.new(0)
        list.each { |entry| counts[entry.kind] += 1 }
        {
          total: list.length,
          insertions: counts[:insert],
          deletions: counts[:delete],
          moves_from: counts[:move_from],
          moves_to: counts[:move_to],
          paragraph_marks: list.count(&:paragraph_mark?),
        }
      end

      # Wraps body content in a WordprocessingML document part with the
      # deterministic XML declaration and root namespace.
      def wrap_document_xml(paragraphs)
        body = Array(paragraphs).join
        declaration = %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n)
        open_tag = %(<w:document xmlns:w="#{W_NS}"><w:body>#{body})
        %(#{declaration}#{open_tag}</w:body></w:document>\n)
      end

      # Writes a DOCX package from part pairs, replacing the main
      # document part with +document_xml+, using the deterministic ZIP
      # writer.
      def build_docx(base_parts, document_xml)
        entries = base_parts.map do |name, content|
          if name == DOCUMENT_PART
            [name, document_xml.b]
          else
            [name, content.b]
          end
        end
        ZipWriter.build(entries)
      end

      def resolve_package(input, mode, **limits)
        archive = Package.open(input, **limits)
        validate_archive!(archive)
        xml = document_xml_from(archive)
        resolved = resolve_tracked_xml(xml, mode: mode)
        build_docx(archive_parts(archive), resolved)
      end

      def validate_archive!(archive)
        unless archive.format == :ooxml && archive.subtype == :docx
          raise InvalidDocxError,
                "Expected a DOCX package (format #{archive.format.inspect}, " \
                "subtype #{archive.subtype.inspect})"
        end
        unless archive.include?(DOCUMENT_PART)
          raise InvalidDocxError,
                "DOCX package has no #{DOCUMENT_PART} part"
        end
      end

      def archive_parts(archive)
        archive.entries.map do |entry|
          [entry.name, archive.content(entry.name).b]
        end
      end

      def document_xml_from(archive)
        Parts.decode_text(archive.content(DOCUMENT_PART), DOCUMENT_PART)
      end
    end
  end
end
