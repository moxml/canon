# frozen_string_literal: true

require_relative "lib/canon/version"
require_relative "lib/canon/native_packaging"

Gem::Specification.new do |spec|
  spec.name = "canon"
  spec.version = Canon::VERSION
  spec.authors = ["Ribose Inc."]
  spec.email = ["open.source@ribose.com"]

  spec.summary       = "Canonicalization, formatting and comparison library for serialization formats (XML, HTML, JSON, YAML)"
  spec.description   = "Canon provides canonicalization and pretty-printing for various serialization
formats (XML, HTML, JSON, YAML), producing standardized forms suitable for
comparison, testing, digital signatures, and human-readable output."
  spec.homepage      = "https://github.com/moxml/canon"
  spec.license       = "BSD-2-Clause"

  gemspec = File.basename(__FILE__)
  files = IO.popen(%w[git ls-files -z], chdir: __dir__,
                                        err: IO::NULL) do |ls|
    ls.readlines("\x0", chomp: true).reject do |f|
      (f == gemspec) ||
        f.start_with?(*%w[bin/ test/ spec/ features/ .git .github
                          Gemfile])
    end
  end
  prebuilt = ENV.fetch("CANON_NATIVE_PREBUILT", nil)
  platform_tag = ENV.fetch("CANON_GEM_PLATFORM", nil)
  platform = nil
  if prebuilt && !prebuilt.empty?
    relative = Canon::NativePackaging.validate_prebuilt!(prebuilt, root: __dir__)
    files = (files | [relative]).sort
    if platform_tag && !platform_tag.empty?
      unless Canon::NativePackaging::SUPPORTED_PLATFORMS.include?(platform_tag)
        raise "CANON_GEM_PLATFORM #{platform_tag.inspect} is not a supported " \
              "precompiled platform (#{Canon::NativePackaging::SUPPORTED_PLATFORMS.join(', ')})"
      end
      platform = Gem::Platform.new(platform_tag)
    elsif !relative.empty?
      platform = Gem::Platform.new(Canon::NativePackaging.local_platform)
    end
  elsif platform_tag && !platform_tag.empty?
    raise "CANON_GEM_PLATFORM requires CANON_NATIVE_PREBUILT to name the " \
          "built native extension"
  end
  spec.files = files
  spec.platform = platform if platform

  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]
  spec.required_ruby_version = ">= 2.7.0"

  spec.add_dependency "diff-lcs"
  # The format engines are owned by moxml: canon talks to moxml's XML/HTML,
  # JSON, YAML, TOML and CBOR faces (moxml/canon#556). moxml depends on
  # yeptris (JSON/YAML/CBOR), so canon declares no yeptris dependency; the
  # optional teptris TOML engine is loaded lazily through the moxml TOML
  # face and its absence surfaces as Canon::TomlUnavailableError.
  # leptris stays the declared XML engine: moxml's default adapter prefers
  # leptris when it is installed (its gemspec does not declare it yet), so
  # without this dependency a gem install would fall back to nokogiri,
  # which canon deliberately does not depend on. Drop it once moxml owns
  # the engine gem dependency.
  # Nokogiri is deliberately NOT a runtime dependency: canon's XML engine
  # runs on moxml's resolved adapter (leptris when installed, which ships
  # native gems for every platform; nokogiri otherwise), and Nokogiri is
  # loaded lazily by Canon::NokogiriLoader, only for HTML support and the
  # CANON_XML_BACKEND=nokogiri engine.
  # moxml 0.6.0 removed the legacy cross-language surface
  # (lutaml/moxml#516, phase 4); canon runs on the leptris adapter.
  # Owner call: forward-pin the 0.6 series alongside lutaml
  # (lutaml/lutaml#1062).
  spec.add_dependency "leptris", "~> 1.10.1"
  # 0.7 aligns canon 0.4.x to the moxml engine 0.7 line; it carries
  # the Ruby < 3.4 preload_for_ractors! engine warm (0.6.102) and the
  # JSON face's non_finite: :engine fast path (0.6.104). Minor-level
  # range per owner directive (moxml ~> 0.7, target 0.7.1).
  spec.add_dependency "moxml", "~> 0.7"
  spec.add_dependency "paint"
  spec.add_dependency "rainbow"
  spec.add_dependency "table_tennis"
  spec.add_dependency "thor", "~> 1.4"
  spec.add_dependency "unicode-name"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = spec.homepage
  spec.metadata["rubygems_mfa_required"] = "true"
end
