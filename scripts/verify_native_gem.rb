#!/usr/bin/env ruby
# frozen_string_literal: true

# Verifies a packaged precompiled platform gem (moxml/canon#539):
# extracts the gem into a temporary directory, loads canon from the
# extracted lib/ (ahead of the repository checkout) and asserts that
# the native extension loads from the package and serves a canonical
# form. Run through `bundle exec rake native:verify[GEM]` so the Ruby
# runtime dependencies are on the load path.

require "rubygems/package"
require "rbconfig"
require "tmpdir"

gem_path = ARGV[0]
if gem_path.nil? || gem_path.empty?
  warn "usage: verify_native_gem.rb GEM_FILE"
  exit 2
end
unless File.file?(gem_path)
  warn "verify_native_gem: gem not found: #{gem_path}"
  exit 2
end

Dir.mktmpdir("canon-native-verify") do |dir|
  Gem::Package.new(gem_path).extract_files(dir)
  lib_dir = File.join(dir, "lib")
  native_dir = File.join(lib_dir, "canon", "native")
  native_files = Dir[File.join(native_dir, "canon_native.{bundle,so,dll}")]
  if native_files.empty?
    warn "verify_native_gem: #{gem_path} has no compiled extension under " \
         "lib/canon/native/"
    exit 1
  end

  $LOAD_PATH.unshift(lib_dir)
  require "canon"
  unless Canon::Native.available?
    warn "verify_native_gem: packaged gem did not load its native extension " \
         "(candidates: #{Canon::Native.extension_candidates.inspect})"
    exit 1
  end

  packaged_root = File.realpath(lib_dir)
  loaded_from_package = $LOADED_FEATURES.any? do |feature|
    File.realpath(feature).start_with?("#{packaged_root}/")
  rescue StandardError
    false
  end
  unless loaded_from_package
    warn "verify_native_gem: canon was not loaded from the extracted gem " \
         "(#{lib_dir})"
    exit 1
  end

  canonical = Canon::Native.canonical_form(:json, '{"b":1,"a":2}')
  unless canonical == '{"a":2,"b":1}'
    warn "verify_native_gem: native canonical_form returned " \
         "#{canonical.inspect}"
    exit 1
  end

  puts "native gem verified: #{File.basename(gem_path)} " \
       "(native #{Canon::Native.version}, #{native_files.map { |path| File.basename(path) }.join(', ')})"
end
