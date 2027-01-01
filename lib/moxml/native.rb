# frozen_string_literal: true

require "rbconfig"

module Moxml
  # The magnus 0.9.5 native Rust engine (moxml-rs behind the Ruby API).
  #
  # Loading this file always succeeds: when the compiled extension is
  # present it is required and defines the real classes and module
  # functions; when it is absent every entry point raises NotBuiltError
  # with build instructions. The rest of moxml never requires this file
  # (it is autoloaded on first reference), so the gem remains loadable
  # without the extension.
  module Native
    # Raised when the native extension was not built or cannot be loaded.
    class NotBuiltError < StandardError; end

    BUILD_HINT = <<~TEXT.freeze
      The Moxml::Native Rust engine is not built or could not be loaded.
      Build it from the repository root with:

        bundle exec rake native:build

      (or: cd ext/moxml_native && cargo build --release, then copy the
      resulting shared library to lib/moxml/native/moxml_native.#{RbConfig::CONFIG['DLEXT']}).

      Alternatively point MOXML_NATIVE_LIB at a compiled extension file.
    TEXT

    # Candidate shared objects: an explicit MOXML_NATIVE_LIB override,
    # otherwise the installed path beside this file followed by the
    # development Cargo output (only when already named for Ruby's
    # require).
    def self.extension_candidates
      override = ENV.fetch("MOXML_NATIVE_LIB", nil)
      return [override] if override && !override.empty?

      dlext = RbConfig::CONFIG["DLEXT"]
      release = File.expand_path("../../ext/moxml_native/target/release", __dir__)
      [
        File.join(__dir__, "native", "moxml_native.#{dlext}"),
        File.join(__dir__, "native", "moxml_native.so"),
        File.join(__dir__, "native", "moxml_native.bundle"),
        File.join(release, "moxml_native.#{dlext}"),
        File.join(release, "moxml_native.bundle"),
      ].uniq
    end

    # Installed only when no compiled extension was loaded: the
    # absent-extension surface answers `available? == false` and raises
    # NotBuiltError with the build instructions on use.
    def self.install_not_built_fallbacks!
      class << self
        def available?
          false
        end

        def parse(_xml, *_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def parse_html(_html, *_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def parse_fragment(_xml, *_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def parse_html_fragment(_html, *_args, **_kwargs)
          raise NotBuiltError, BUILD_HINT
        end

        def capabilities
          raise NotBuiltError, BUILD_HINT
        end

        def engine_report
          raise NotBuiltError, BUILD_HINT
        end

        def xslt_capabilities
          raise NotBuiltError, BUILD_HINT
        end
      end
    end
  end
end

native_path = Moxml::Native.extension_candidates.find { |path| File.file?(path) }
loaded = false
if native_path
  begin
    require native_path
    loaded = true
  rescue LoadError => e
    raise Moxml::Native::NotBuiltError,
          "Moxml::Native failed to load #{native_path}: #{e.message}\n\n" \
          "#{Moxml::Native::BUILD_HINT}"
  end
end
Moxml::Native.install_not_built_fallbacks! unless loaded
