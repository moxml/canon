# frozen_string_literal: true

module Canon
  module Commands
    # Command for reading DOCX tracked changes (moxml/canon#534):
    # `canon tracked FILE` lists `w:ins` / `w:del` / `w:moveFrom` /
    # `w:moveTo` revisions with stable paths, authors and dates;
    # `--json` emits the structured report.
    class TrackedCommand
      include Canon::Cli::Failure

      def initialize(options = {})
        @options = options
      end

      def run(file)
        error!("Specify FILE") if file.nil? || file.to_s.empty?

        entries = Canon::Package::Docx.tracked_entries(file)
        if @options[:json]
          report(file, entries)
        else
          emit_lines(entries)
        end
      rescue Errno::ENOENT, Errno::EACCES => e
        error!(e.message)
      rescue Canon::Error => e
        error!(e.message)
      end

      private

      def report(file, entries)
        payload = {
          path: file,
          entries: entries.map(&:to_h),
          summary: Canon::Package::Docx.tracked_change_summary(entries),
        }
        puts Canon::JsonParsing.pretty_generate(payload)
      end

      def emit_lines(entries)
        entries.each do |entry|
          fields = [entry.kind, entry.author, entry.date, entry.path,
                    entry.text]
          puts fields.map { |value| value.nil? ? "" : value.to_s }.join("\t")
        end
      end
    end
  end
end
