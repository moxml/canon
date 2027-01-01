# frozen_string_literal: true

module Canon
  module Schema
    module Compatibility
      # Unified text renderer for schema compatibility results.
      module TextView
        module_function

        # @param result [Canon::Schema::Compatibility::Result]
        # @return [String]
        def render(result)
          lines = []
          lines << "Compatibility: #{result.verdict(:backward)}"
          lines << "Backward (old instances -> new schema): " \
                   "#{result.backward_verdict}"
          lines << "Forward (new instances -> old schema): " \
                   "#{result.forward_verdict}"
          lines << "Equivalent: #{result.equivalent?}"
          if result.changes.empty?
            lines << "Changes: none"
          else
            lines << "Changes: #{result.changes.length}"
            result.changes.each do |change|
              lines << format_change(change)
            end
          end
          lines.join("\n")
        end

        def format_change(change)
          location = change.path.to_s
          location = "/" if location.empty?
          details = []
          details << "schema_path=#{change.schema_path}" if change.schema_path
          details << "keyword=#{change.keyword}" if change.keyword
          if !change.before.nil? || !change.after.nil?
            details << "#{change.before.inspect} -> #{change.after.inspect}"
          end
          text = "  [#{change.impact}] #{change.kind} #{location}"
          text += " (#{details.join(', ')})" unless details.empty?
          if change.message
            text += ": #{change.message}"
          end
          text
        end
      end
    end
  end
end
