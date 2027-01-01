# frozen_string_literal: true

require "json"

module Moxml
  # The engine registry and capability-manifest layer (moxml#1005).
  #
  # The engine family — leptris (XML/HTML), yeptris (JSON/YAML/CBOR),
  # teptris (TOML) and the future reptirs (RDF/JSON-LD/SHACL) — is
  # selected per format by capability and priority over versioned
  # capability manifests (leptris/leptris#2687). A gem that ships a
  # manifest serves it as `capability-manifest.json` at the gem root,
  # under `data/`, or under `lib/<engine>/`; a deployment may point
  # `MOXML_ENGINE_MANIFEST_DIR` at a directory of `<engine>.json` or
  # `<engine>/capability-manifest.json` manifests. Until an engine gem
  # ships its manifest file the registry synthesizes the same manifest
  # shape from the binding's runtime capability probe and marks
  # `source` "probe".
  #
  #     Moxml::Engines.select(:toml)    # => :teptris
  #     Moxml::Engines.select(:rdf)     # => nil (no engine installed)
  #     MOXML_ENGINE_TOML=teptris       # pin the backend for a format
  #     Moxml::Engines.report           # capability discovery
  #
  # Manifest schema (manifest_version 1): `engine`, `implementation`
  # ("c" | "rust"), `spi_version` (checked against {SPI_VERSION}),
  # `engine_version` / `binding_version`, `formats` (format name =>
  # spec metadata), `features` (capability names), `limits` and
  # `corpus`; the registry adds `available`, `source` and `lane`.
  #
  # Lanes: the FFI-only lane is exercised by `LEPTRIS_NO_NATIVE=1` (the
  # binding's override, honoured by the adapter as well) and
  # `YEPTRIS_NODE_ROUTE=ffi`; {.lane} reports the lane an engine is
  # running on.
  module Engines
    SPI_VERSION = 1
    MANIFEST_VERSION = 1
    MANIFEST_DIR_ENV = "MOXML_ENGINE_MANIFEST_DIR"

    # The engine family, in priority order per format. Engines without
    # a shipped binding (reptirs) are listed so discovery answers them
    # as unavailable rather than unknown.
    PRIORITY = Moxml::RactorLocal.shareable({
      xml: %w[leptris],
      html: %w[leptris],
      json: %w[yeptris],
      yaml: %w[yeptris],
      cbor: %w[yeptris],
      toml: %w[teptris],
      rdf: %w[reptirs],
      jsonld: %w[reptirs],
      shacl: %w[reptirs],
      shex: %w[reptirs],
    }.freeze)

    ENGINES = %w[leptris yeptris teptris reptirs].freeze

    REQUIRED_MANIFEST_KEYS = %w[
      manifest_version engine spi_version formats
    ].freeze

    # The single engine-error → model-error mapping table (moxml#1005):
    # every binding error class resolves to the model's typed error.
    # {.translate_error} applies it; faces that need engine detail keep
    # their format-specific error builders.
    ERROR_MAP = {
      "Yeptris::ParseError" => "Moxml::FormatParseError",
      "Yeptris::JSON::ParseError" => "Moxml::FormatParseError",
      "Yeptris::JSON::DumpError" => "Moxml::FormatSerializationError",
      "Yeptris::JSON::EncodingError" => "Moxml::FormatSerializationError",
      "Yeptris::CBOR::UnencodableError" => "Moxml::FormatSerializationError",
      "Yeptris::EncodingError" => "Moxml::FormatSerializationError",
      "Teptris::ParseError" => "Moxml::FormatParseError",
      "Teptris::Error" => "Moxml::FormatSerializationError",
      "Yeptris::Validation::Error" => "Moxml::ValidationError",
    }.freeze

    module_function

    # Reads and validates a capability manifest JSON file. Raises
    # Moxml::EngineError on an unreadable, malformed or unsupported
    # manifest.
    def read_manifest(path)
      text = File.read(path)
      manifest = ::JSON.parse(text)
      validate_manifest!(manifest, path)
    rescue Errno::ENOENT, Errno::EACCES => e
      raise Moxml::EngineError.new(
        "cannot read capability manifest #{path}: #{e.message}",
        reason: :manifest_unreadable,
      )
    rescue ::JSON::ParserError => e
      raise Moxml::EngineError.new(
        "capability manifest #{path} is not JSON: #{e.message}",
        reason: :invalid_manifest,
      )
    end

    # Validates the manifest envelope: required keys, the manifest
    # version and the formats map.
    def validate_manifest!(manifest, origin = nil)
      note = origin ? " (#{origin})" : ""
      unless manifest.is_a?(Hash)
        raise Moxml::EngineError.new(
          "capability manifest#{note} must be a JSON object",
          reason: :invalid_manifest,
        )
      end
      missing = REQUIRED_MANIFEST_KEYS.reject { |key| manifest.key?(key) }
      unless missing.empty?
        raise Moxml::EngineError.new(
          "capability manifest#{note} is missing #{missing.join(', ')}",
          engine: manifest["engine"], reason: :invalid_manifest,
        )
      end
      unless manifest["manifest_version"] == MANIFEST_VERSION
        raise Moxml::EngineError.new(
          "capability manifest#{note} has manifest_version " \
          "#{manifest['manifest_version'].inspect}; moxml reads " \
          "manifest_version #{MANIFEST_VERSION}",
          engine: manifest["engine"], reason: :manifest_version,
        )
      end
      unless manifest["formats"].is_a?(Hash)
        raise Moxml::EngineError.new(
          "capability manifest#{note} formats must be an object",
          engine: manifest["engine"], reason: :invalid_manifest,
        )
      end
      manifest
    end

    # The capability manifest for +name+: a shipped manifest (gem
    # directory or MOXML_ENGINE_MANIFEST_DIR), else a probe-synthesized
    # manifest, else an unavailable descriptor. Raises
    # Moxml::EngineError for an unknown engine or an invalid shipped
    # manifest.
    def manifest(name)
      name = name.to_s
      unless ENGINES.include?(name)
        raise Moxml::EngineError.new(
          "unknown engine #{name.inspect} (known: #{ENGINES.join(', ')})",
          engine: name, reason: :unknown_engine,
        )
      end
      shipped = shipped_manifest(name)
      return shipped if shipped

      probe_manifest(name)
    end

    # The capability discovery report: every known engine's manifest,
    # the selected backend per format, and the SPI version. Frozen and
    # Ractor-shareable. An invalid env override raises
    # Moxml::EngineError (loud, never a silent fallback).
    def report
      manifests = ENGINES.to_h { |name| [name, manifest(name)] }
      formats = PRIORITY.keys.to_h { |format| [format, select(format)] }
      Moxml::RactorLocal.shareable({
        "spi_version" => SPI_VERSION,
        "manifests" => manifests,
        "formats" => formats,
      }.freeze)
    end

    # Every known engine's manifest keyed by engine name.
    def manifests
      ENGINES.to_h { |name| [name, manifest(name)] }
    end

    # Selects the backend engine for +format+ by capability and
    # priority. +require_features+ lists manifest features the engine
    # must serve. The env override `MOXML_ENGINE_<FORMAT>` (e.g.
    # `MOXML_ENGINE_TOML=teptris`) pins the backend and is verified
    # against the candidate list, availability, SPI version and
    # features. Returns the engine name as a Symbol, or nil when no
    # candidate engine is installed at all; an installed but ineligible
    # engine raises Moxml::EngineSelectionError /
    # Moxml::EngineCompatibilityError.
    def select(format, require_features: [])
      format = format.to_sym
      candidates = candidates_for(format)
      override = env_override(format)
      return select_override(format, candidates, override, require_features) if override

      mismatched = nil
      feature_failure = nil
      available = false
      candidates.each do |name|
        engine = manifest(name)
        next unless engine["available"]

        available = true
        begin
          check_compatibility!(engine)
          check_features!(engine, format, require_features)
          return name.to_sym
        rescue Moxml::EngineCompatibilityError => e
          mismatched ||= e
        rescue Moxml::EngineSelectionError => e
          feature_failure ||= e
        end
      end
      raise mismatched if mismatched
      raise feature_failure if feature_failure
      return nil unless available

      nil
    end

    # {.select} that raises Moxml::EngineSelectionError when no engine
    # is installed for the format.
    def select!(format, require_features: [])
      selected = select(format, require_features: require_features)
      return selected unless selected.nil?

      raise Moxml::EngineSelectionError.new(
        "no engine installed serves #{format}",
        reason: :no_engine,
      )
    end

    # The candidates for a format in priority order.
    def candidates_for(format)
      PRIORITY.fetch(format) do
        raise ArgumentError,
              "unknown format #{format.inspect} " \
              "(known: #{PRIORITY.keys.join(', ')})"
      end
    end

    # The env override for a format (`MOXML_ENGINE_<FORMAT>`), or nil.
    def env_override(format)
      value = ENV.fetch("MOXML_ENGINE_#{format.to_s.upcase}", nil)
      value.nil? || value.empty? ? nil : value
    end

    def select_override(format, candidates, override, require_features)
      name = override.to_s
      env_name = "MOXML_ENGINE_#{format.to_s.upcase}"
      unless candidates.include?(name)
        raise Moxml::EngineSelectionError.new(
          "#{env_name}=#{override} does not name a backend for #{format} " \
          "(known: #{candidates.join(', ')})",
          engine: name, reason: :override_not_a_candidate,
        )
      end
      engine = manifest(name)
      unless engine["available"]
        raise Moxml::EngineSelectionError.new(
          "#{env_name}=#{override}: engine #{name} is not available",
          engine: name, reason: :unavailable,
        )
      end
      check_compatibility!(engine)
      check_features!(engine, format, require_features)
      name.to_sym
    end

    # Verifies the engine manifest's SPI version against
    # {SPI_VERSION}.
    def check_compatibility!(engine)
      version = engine["spi_version"]
      return engine if version == SPI_VERSION

      raise Moxml::EngineCompatibilityError.new(
        "engine #{engine['engine']} speaks SPI version " \
        "#{version.inspect}; moxml speaks SPI version #{SPI_VERSION}",
        engine: engine["engine"], reason: :spi_version,
      )
    end

    # Verifies that the manifest serves the format and every required
    # feature.
    def check_features!(engine, format, require_features)
      served = Array(engine["features"]).map(&:to_s)
      formats = engine["formats"].is_a?(Hash) ? engine["formats"].keys : []
      missing = []
      missing << format.to_s unless formats.include?(format.to_s) ||
        served.include?(format.to_s)
      missing.concat(Array(require_features).map(&:to_s).reject do |feature|
        served.include?(feature)
      end)
      return engine if missing.empty?

      raise Moxml::EngineSelectionError.new(
        "engine #{engine['engine']} does not serve #{format} with " \
        "features #{missing.join(', ')}",
        engine: engine["engine"], reason: :missing_feature,
      )
    end

    # The lane an engine is running on: :native, :ffi or :absent.
    # LEPTRIS_NO_NATIVE=1 forces the leptris FFI lane; yeptris's
    # YEPTRIS_NODE_ROUTE=ffi selects its FFI node route; teptris and
    # reptirs ship native extensions as their binding.
    def lane(name)
      case name.to_s
      when "leptris" then leptris_lane
      when "yeptris" then yeptris_lane
      when "teptris" then defined?(::TeptrisExt) ? :native : :absent
      when "reptirs" then defined?(::Reptirs) ? :native : :absent
      else :absent
      end
    end

    def leptris_lane
      return :ffi if ENV["LEPTRIS_NO_NATIVE"] == "1"
      return :native if defined?(::Leptris::XML::NativeNode)
      return :ffi if defined?(::Leptris::VERSION)

      :absent
    end

    def yeptris_lane
      return :ffi if ENV["YEPTRIS_NODE_ROUTE"] == "ffi"
      return :native if defined?(::Yeptris::Native)
      return :ffi if defined?(::Yeptris::VERSION)

      :absent
    end

    # The model error class for an engine exception (walking its
    # superclass chain through {ERROR_MAP}), or nil when unmapped.
    def mapped_error_class(error)
      klass = error.class
      while klass
        mapped = ERROR_MAP[klass.name]
        return Object.const_get(mapped) if mapped

        klass = klass.superclass
      end
      nil
    end

    # Translates an engine exception into the model's typed error
    # (FormatParseError / FormatSerializationError / ValidationError
    # per {ERROR_MAP}). Returns the original error when unmapped.
    def translate_error(error, format: nil)
      target = mapped_error_class(error)
      return error unless target

      build_translated_error(target, error, format)
    end

    def build_translated_error(target, error, format)
      if target <= Moxml::FormatParseError
        kwargs = parse_error_position(error)
        kwargs[:format] = format if format
        target.new(error.message, **kwargs)
      elsif target <= Moxml::FormatSerializationError
        target.new(error.message, format: format)
      else
        target.new(error.message)
      end
    end

    def parse_error_position(error)
      kwargs = {}
      if error.respond_to?(:line) && error.line.to_i.positive?
        kwargs[:line] = error.line
      end
      if error.respond_to?(:column) && error.column.to_i.positive?
        kwargs[:column] = error.column
      end
      if error.respond_to?(:span) && error.span.is_a?(Array) &&
          error.span.first.to_i.positive?
        kwargs[:offset] = error.span.first
      end
      kwargs
    end

    # ---- manifest discovery ------------------------------------------

    # The shipped manifest for +name+ (manifest directory override,
    # then the gem's own files), or nil.
    def shipped_manifest(name)
      manifest_dir_manifest(name) || gem_manifest(name)
    end

    def manifest_dir_manifest(name)
      dir = ENV.fetch(MANIFEST_DIR_ENV, nil)
      return nil if dir.nil? || dir.empty?

      candidates = [
        File.join(dir, "#{name}.json"),
        File.join(dir, name, "capability-manifest.json"),
        File.join(dir, name, "manifest.json"),
      ]
      path = candidates.find { |candidate| File.file?(candidate) }
      return nil unless path

      decorate(read_manifest(path), name, source: "manifest-dir")
    end

    def gem_manifest(name)
      spec = gem_spec(name)
      return nil unless spec

      candidates = [
        File.join(spec.gem_dir, "capability-manifest.json"),
        File.join(spec.gem_dir, "data", "capability-manifest.json"),
        File.join(spec.gem_dir, "lib", name, "capability-manifest.json"),
      ]
      path = candidates.find { |candidate| File.file?(candidate) }
      return nil unless path

      decorate(read_manifest(path), name, source: "gem")
    end

    def gem_spec(name)
      return nil unless defined?(Gem::Specification)

      Gem::Specification.find_by_name(name)
    rescue LoadError, StandardError
      nil
    end

    # Adds the registry's derived fields to a shipped manifest
    # (available, source, lane) without mutating the parsed document.
    def decorate(engine, name, source:)
      engine.merge(
        "available" => true,
        "source" => source,
        "lane" => lane(name).to_s,
      )
    end

    # ---- probe-synthesized manifests --------------------------------

    def probe_manifest(name)
      case name
      when "leptris" then leptris_manifest
      when "yeptris" then yeptris_manifest
      when "teptris" then teptris_manifest
      when "reptirs" then reptirs_manifest
      end
    end

    def absent_manifest(name, implementation:)
      {
        "manifest_version" => MANIFEST_VERSION,
        "engine" => name,
        "implementation" => implementation,
        "spi_version" => SPI_VERSION,
        "formats" => {},
        "features" => [],
        "available" => false,
        "source" => "absent",
        "lane" => lane(name).to_s,
      }
    end

    def leptris_manifest
      require "leptris"
      caps = begin
        Moxml::Adapter.load(:leptris).capabilities
      rescue StandardError
        nil
      end
      features = %w[xml html xpath c14n]
      %i[xsd relaxng xslt digest].each do |face|
        features << face.to_s if caps && caps[face]
      end
      engine_version = caps && caps[:engine_version]
      if engine_version.nil? &&
          defined?(::Leptris::XML::FFI) &&
          ::Leptris::XML::FFI.respond_to?(:leptris_version)
        engine_version = ::Leptris::XML::FFI.leptris_version
      end
      manifest = {
        "manifest_version" => MANIFEST_VERSION,
        "engine" => "leptris",
        "implementation" => "c",
        "spi_version" => SPI_VERSION,
        "engine_version" => engine_version,
        "binding" => "leptris",
        "binding_version" => ::Leptris::VERSION,
        "formats" => {
          "xml" => { "spec" => "1.0/1.1" },
          "html" => { "spec" => "WHATWG HTML5" },
        },
        "features" => features,
        "limits" => {},
      }.compact
      decorate(manifest, "leptris", source: "probe")
    rescue LoadError
      absent_manifest("leptris", implementation: "c")
    end

    def yeptris_manifest
      require "yeptris"
      features = %w[json yaml]
      formats = {
        "json" => { "spec" => "RFC 8259" },
        "yaml" => { "spec" => "1.2" },
      }
      if ::Yeptris::CBOR.available?
        features << "cbor"
        formats["cbor"] = { "spec" => "RFC 8949" }
      end
      begin
        require "yeptris/validation"
        features << "json_schema"
      rescue LoadError
        nil
      end
      manifest = {
        "manifest_version" => MANIFEST_VERSION,
        "engine" => "yeptris",
        "implementation" => "c",
        "spi_version" => SPI_VERSION,
        "engine_version" => ::Yeptris::VERSION,
        "binding" => "yeptris",
        "binding_version" => ::Yeptris::VERSION,
        "formats" => formats,
        "features" => features,
        "limits" => { "cbor_max_depth" => 1000 },
      }
      decorate(manifest, "yeptris", source: "probe")
    rescue LoadError
      absent_manifest("yeptris", implementation: "c")
    end

    def teptris_manifest
      require "teptris"
      manifest = {
        "manifest_version" => MANIFEST_VERSION,
        "engine" => "teptris",
        "implementation" => "c",
        "spi_version" => SPI_VERSION,
        "engine_version" => ::Teptris::VERSION,
        "binding" => "teptris",
        "binding_version" => ::Teptris::VERSION,
        "formats" => { "toml" => { "spec" => "1.0/1.1" } },
        "features" => %w[toml json_schema],
        "limits" => {},
      }
      decorate(manifest, "teptris", source: "probe")
    rescue LoadError
      absent_manifest("teptris", implementation: "c")
    end

    def reptirs_manifest
      require "reptirs"
      version = defined?(::Reptirs::VERSION) ? ::Reptirs::VERSION : nil
      manifest = {
        "manifest_version" => MANIFEST_VERSION,
        "engine" => "reptirs",
        "implementation" => "rust",
        "spi_version" => SPI_VERSION,
        "binding_version" => version,
        "formats" => %w[rdf jsonld shacl shex].to_h { |f| [f, {}] },
        "features" => %w[rdf jsonld shacl shex],
      }.compact
      decorate(manifest, "reptirs", source: "probe")
    rescue LoadError
      absent_manifest("reptirs", implementation: "rust")
    end
  end
end
