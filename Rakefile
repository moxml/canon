# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

require "rubocop"
require "rubocop/rake_task"
require "yaml"

# The shared config is inherited live from riboseinc/oss-guides, and a
# transient failure of that fetch fails the lint gate before a single
# file is inspected (#403, class 2): rubocop's CLI reports the fetch
# error and returns nonzero. Warm that cache with a bounded retry before
# the run; a fresh cache makes rubocop's own fetch a no-op, and a lint
# failure is never retried.
SHARED_CONFIG_URLS = Array(
  YAML.load_file(".rubocop.yml")["inherit_from"],
).grep(%r{\Ahttps?://})

RuboCop::RakeTask.new("rubocop:run")

desc "Run RuboCop, retrying a transient shared-config fetch"
task :rubocop do
  SHARED_CONFIG_URLS.each do |url|
    attempts = 0
    begin
      attempts += 1
      RuboCop::RemoteConfig.new(url, RuboCop::ConfigLoader.cache_root).file
    rescue StandardError => e
      raise unless e.message.include?("while downloading remote config file")
      raise if attempts >= 3

      warn "rubocop: shared config fetch failed (#{e.class}); retry #{attempts}/2"
      retry
    end
  end
  Rake::Task["rubocop:run"].invoke
end

Dir.glob("lib/tasks/**/*.rake").each { |r| load r }

task default: %i[spec rubocop]
