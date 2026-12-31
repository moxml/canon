# frozen_string_literal: true

module Canon
  module Commands
    # Command for the version report (moxml/canon#453):
    # `canon version` — also `canon --version` and `canon -V` — prints
    # the canon gem version and the versions of the engines it runs on.
    class VersionCommand
      # Engines reported in order. Nokogiri is optional: it is listed
      # only when its gem is installed.
      ENGINES = %w[moxml leptris yeptris nokogiri].freeze

      def initialize(options = {})
        @options = options
      end

      def run
        if @options[:json]
          puts Canon::JsonParsing.pretty_generate(self.class.report)
        else
          puts self.class.lines
        end
      end

      # The version report as data.
      #
      # @return [Hash] { canon:, ruby:, engines: { name => version } }
      def self.report
        {
          canon: Canon::VERSION,
          ruby: RUBY_VERSION,
          engines: engine_versions,
        }
      end

      # Human-readable report lines: `canon <version>`, `ruby <version>`,
      # then one `<engine> <version>` line per available engine.
      #
      # @return [Array<String>] the report lines
      def self.lines
        ["canon #{Canon::VERSION}", "ruby #{RUBY_VERSION}"] +
          engine_versions.map { |name, version| "#{name} #{version}" }
      end

      # The installed version of every available engine.
      #
      # @return [Hash] engine name => version string
      def self.engine_versions
        ENGINES.each_with_object({}) do |name, versions|
          version = gem_version(name)
          versions[name] = version if version
        end
      end

      # The installed version of a gem, without loading it.
      #
      # @param name [String] the gem name
      # @return [String, nil] the version, or nil when not installed
      def self.gem_version(name)
        spec = Gem.loaded_specs[name] ||
          Gem::Specification.find_all_by_name(name).max
        spec&.version&.to_s
      rescue StandardError
        nil
      end
    end
  end
end
