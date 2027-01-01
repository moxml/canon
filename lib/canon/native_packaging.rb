# frozen_string_literal: true

require "rbconfig"
require "rubygems"

module Canon
  # Packaging helpers for precompiled platform gems carrying the
  # compiled canon_native extension (moxml/canon#539).
  #
  # A platform gem is the ordinary canon gem plus the built shared
  # library under lib/canon/native/ and a RubyGems platform tag
  # (arm64-darwin, x86_64-linux, x64-mingw-ucrt, ...). The pure-Ruby
  # `ruby`-platform gem stays the fallback and is unchanged.
  module NativePackaging
    # Platform tags emitted by the release matrix.
    SUPPORTED_PLATFORMS = %w[
      x86_64-linux
      aarch64-linux
      arm64-darwin
      x86_64-darwin
      x64-mingw-ucrt
    ].freeze

    NATIVE_DIR = "lib/canon/native"

    module_function

    # Normalizes a Gem::Platform to the RubyGems platform tag used for
    # the precompiled gem (the macOS OS version suffix is dropped:
    # arm64-darwin-23 => arm64-darwin).
    def platform_tag(platform = Gem::Platform.local,
                     ruby_platform: RUBY_PLATFORM)
      cpu = platform.cpu.to_s
      os = platform.os.to_s
      case os
      when "darwin" then "#{cpu}-darwin"
      when "linux"
        if ruby_platform.to_s.include?("musl")
          "#{cpu}-linux-musl"
        else
          "#{cpu}-linux"
        end
      when "mingw", "mswin"
        version = platform.version.to_s
        version.empty? ? "#{cpu}-mingw-ucrt" : "#{cpu}-mingw-#{version}"
      else
        platform.to_s
      end
    end

    # Platform tag of the current Ruby host.
    def local_platform
      platform_tag(Gem::Platform.local, ruby_platform: RUBY_PLATFORM)
    end

    # File name of the compiled extension for a Ruby DLEXT
    # (bundle on macOS, so on Linux, dll/so on Windows builds).
    def native_library_name(dlext = RbConfig::CONFIG["DLEXT"])
      "canon_native.#{dlext}"
    end

    # Gem-relative path of the compiled extension.
    def prebuilt_relative_path(dlext = RbConfig::CONFIG["DLEXT"])
      "#{NATIVE_DIR}/#{native_library_name(dlext)}"
    end

    # Validates CANON_NATIVE_PREBUILT and returns its normalized
    # gem-relative path. The prebuilt library must live under
    # lib/canon/native/ inside the source root.
    def validate_prebuilt!(path, root: Dir.pwd)
      text = path.to_s
      if text.empty?
        raise ArgumentError, "CANON_NATIVE_PREBUILT must name the built extension"
      end

      relative = text.delete_prefix("./")
      native_root = File.expand_path(NATIVE_DIR, root)
      full = File.expand_path(relative, root)
      prefix = "#{native_root}/"
      unless relative.start_with?("#{NATIVE_DIR}/") &&
          full.start_with?(prefix) && File.file?(full)
        raise ArgumentError,
              "CANON_NATIVE_PREBUILT must name an existing file under " \
              "#{NATIVE_DIR}/ (got #{path.inspect})"
      end
      relative
    end

    # Output path for a packaged platform gem.
    def package_output_path(version:, platform:, root: Dir.pwd)
      File.join(root, "pkg", "canon-#{version}-#{platform}.gem")
    end
  end
end
