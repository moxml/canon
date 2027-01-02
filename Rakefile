# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

# The parity contract specs read the generated parity matrix
# (docs/_references/parity-matrix.json), fetched from moxml/conformance at
# the pinned ref (moxml/conformance#3) before the spec run.
desc "Run the RSpec suite (fetches the generated parity matrix first)"
task spec: "parity:fetch"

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

namespace :native do
  desc "Build the magnus 0.9.5 Rust extension and install the shared object"
  task :build do
    require "fileutils"
    require "rbconfig"

    ext_dir = File.expand_path("ext/canon_native", __dir__)
    # rustc < 1.98's debuginfo strip leaves a misaligned LINKEDIT string
    # pool on macOS 27 that dyld rejects (rust-lang/rust#157750); build
    # with stripping disabled unless the caller sets the variable.
    build_env = {
      "CARGO_PROFILE_RELEASE_STRIP" =>
        ENV.fetch("CARGO_PROFILE_RELEASE_STRIP", "none"),
    }
    Dir.chdir(ext_dir) do
      sh build_env, "cargo", "build", "--release", "--locked"
    end

    cargo_target = ENV["CARGO_BUILD_TARGET"].to_s
    profile_dir =
      if cargo_target.empty?
        File.join(ext_dir, "target", "release")
      else
        File.join(ext_dir, "target", cargo_target, "release")
      end
    candidates = %w[dylib so dll].map do |ext|
      File.join(profile_dir, "libcanon_native.#{ext}")
    end
    candidates << File.join(profile_dir, "canon_native.dll")
    source = candidates.find { |path| File.file?(path) }
    abort "native:build: built library not found under #{profile_dir}" unless source

    dest_dir = File.expand_path("lib/canon/native", __dir__)
    FileUtils.mkdir_p(dest_dir)
    dest = File.join(dest_dir, "canon_native.#{RbConfig::CONFIG['DLEXT']}")
    FileUtils.cp(source, dest)
    puts "native:build: installed #{dest}"
  end

  desc "Run the native extension specs (builds first unless CANON_NATIVE_SKIP_BUILD=1)"
  task :spec do
    Rake::Task["native:build"].invoke unless ENV["CANON_NATIVE_SKIP_BUILD"] == "1"
    sh "bundle exec rspec spec/canon/native_spec.rb spec/canon/native_differential_spec.rb"
  end

  desc "Print the precompiled platform tags the release matrix builds"
  task :platforms do
    require File.expand_path("lib/canon/native_packaging", __dir__)
    puts Canon::NativePackaging::SUPPORTED_PLATFORMS
  end

  desc "Build and package a precompiled platform gem " \
       "(CANON_NATIVE_PLATFORM overrides the detected platform)"
  task :package do
    require "bundler"
    require "fileutils"
    require "rbconfig"
    require File.expand_path("lib/canon/version", __dir__)
    require File.expand_path("lib/canon/native_packaging", __dir__)

    platform = ENV.fetch("CANON_NATIVE_PLATFORM", nil)
    platform = Canon::NativePackaging.local_platform if
      platform.nil? || platform.empty?
    unless Canon::NativePackaging::SUPPORTED_PLATFORMS.include?(platform)
      abort "native:package: unsupported CANON_NATIVE_PLATFORM " \
            "#{platform.inspect} " \
            "(expected #{Canon::NativePackaging::SUPPORTED_PLATFORMS.join(', ')})"
    end

    Rake::Task["native:build"].invoke unless ENV["CANON_NATIVE_SKIP_BUILD"] == "1"
    relative = Canon::NativePackaging.prebuilt_relative_path(
      RbConfig::CONFIG["DLEXT"],
    )
    unless File.file?(File.expand_path(relative, __dir__))
      abort "native:package: missing #{relative}; run `rake native:build` first"
    end

    FileUtils.mkdir_p(File.join(__dir__, "pkg"))
    output = Canon::NativePackaging.package_output_path(
      version: Canon::VERSION, platform: platform, root: __dir__,
    )
    env = {
      "CANON_GEM_PLATFORM" => platform,
      "CANON_NATIVE_PREBUILT" => relative,
    }
    Dir.chdir(__dir__) do
      Bundler.with_unbundled_env do
        sh env, "gem", "build", "canon.gemspec", "--output", output
      end
    end
    puts "native:package: #{output}"
  end

  desc "Verify a packaged platform gem loads the precompiled native extension"
  task :verify, [:gem] do |_task, args|
    require "rbconfig"
    gem_path = args[:gem]
    if gem_path.nil? || gem_path.empty?
      candidates = Dir[File.join(__dir__, "pkg", "canon-*-*.gem")]
      abort "native:verify: no packaged gem under pkg/; run `rake native:package`" if
        candidates.empty?
      gem_path = candidates.max
    end
    unless File.file?(gem_path)
      abort "native:verify: gem not found: #{gem_path}"
    end

    sh RbConfig.ruby,
       File.expand_path("scripts/verify_native_gem.rb", __dir__),
       gem_path
  end
end

task default: %i[spec rubocop]
