# frozen_string_literal: true

module Canon
  module Commands
    # Command for the standard patch formats (moxml/canon#410):
    # `canon patch FILE1 FILE2` emits the RFC 6902 JSON Patch over JSON
    # and YAML data (or, with --merge, the RFC 7396 merge patch), or the
    # RFC 5261 XML diff document over XML; `canon apply FILE PATCH`
    # applies it and prints the canonical form of the result.
    class PatchCommand
      def initialize(options = {})
        @options = options
      end

      def generate(source_file, target_file)
        format = detect_format(source_file)
        result = if @options[:merge]
                   merge_document(source_file, target_file, format)
                 else
                   generate_patch(source_file, target_file, format)
                 end
        write(result)
      rescue Errno::ENOENT => e
        abort "Error: #{e.message}"
      rescue Canon::Error => e
        abort "Error: #{e.message}"
      end

      def apply(document_file, patch_file)
        format = detect_format(document_file)
        document = read(document_file)
        patch = read(patch_file)
        result = if @options[:merge]
                   Canon::Patch.merge_patch(document, patch, format: format)
                 else
                   Canon::Patch.apply(document, patch, format: format)
                 end
        write(result)
      rescue Errno::ENOENT => e
        abort "Error: #{e.message}"
      rescue Canon::Error => e
        abort "Error: #{e.message}"
      end

      private

      def generate_patch(source_file, target_file, format)
        patch = Canon::Patch.generate(
          read(source_file), read(target_file), format: format
        )
        format == :xml ? patch : Canon::Patch.serialize(patch)
      end

      def merge_document(source_file, target_file, format)
        patch = Canon::Patch.merge_generate(
          read(source_file), read(target_file), format: format
        )
        Canon::Patch.serialize(patch)
      end

      def read(path)
        File.read(path, encoding: "utf-8")
      end

      def write(result)
        if @options[:output]
          File.write(@options[:output], result)
        else
          puts result
        end
      end

      def detect_format(filename)
        return @options[:format].to_sym if @options[:format]

        ext = File.extname(filename).downcase
        case ext
        when ".json"
          :json
        when ".yaml", ".yml"
          :yaml
        when ".xml"
          :xml
        else
          abort "Error: Cannot detect format from extension '#{ext}'. " \
                "Please specify --format (json, yaml or xml)"
        end
      end
    end
  end
end
