# frozen_string_literal: true

# Processing model §Engine selection, capability manifests and lane parity (normative): pinned here.

require "json"
require "spec_helper"
require "tmpdir"

RSpec.describe "Moxml::Engines registry and capability manifests (moxml#1005)" do
  def with_env(name, value)
    saved = ENV.fetch(name, nil)
    if value.nil?
      ENV.delete(name)
    else
      ENV[name] = value
    end
    yield
  ensure
    if saved.nil?
      ENV.delete(name)
    else
      ENV[name] = saved
    end
  end

  def with_manifest_dir
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "leptris.json"), JSON.generate(
                                                   "manifest_version" => 1,
                                                   "engine" => "leptris",
                                                   "implementation" => "c",
                                                   "spi_version" => 1,
                                                   "engine_version" => "9.9.9",
                                                   "formats" => {
                                                     "xml" => { "spec" => "1.0/1.1" },
                                                     "html" => { "spec" => "WHATWG HTML5" },
                                                   },
                                                   "features" => %w[xml html],
                                                   "limits" => {},
                                                 ))
      yield dir
    end
  end

  describe "the engine registry" do
    it "declares the engine family and per-format priority" do
      expect(Moxml::Engines::ENGINES)
        .to eq(%w[leptris yeptris teptris reptirs])
      expect(Moxml::Engines::SPI_VERSION).to eq(1)
      expect(Moxml::Engines::PRIORITY).to include(
        xml: %w[leptris], html: %w[leptris], json: %w[yeptris],
        yaml: %w[yeptris], cbor: %w[yeptris], toml: %w[teptris],
        rdf: %w[reptirs], jsonld: %w[reptirs],
        shacl: %w[reptirs], shex: %w[reptirs]
      )
    end

    it "synthesizes probe manifests for the installed engines" do
      leptris = Moxml::Engines.manifest("leptris")
      expect(leptris).to include(
        "engine" => "leptris",
        "implementation" => "c",
        "spi_version" => 1,
        "available" => true,
        "source" => "probe",
      )
      expect(leptris["formats"].keys).to eq(%w[xml html])
      expect(leptris["features"]).to include("xml", "html", "xpath", "xsd")

      yeptris = Moxml::Engines.manifest("yeptris")
      expect(yeptris["formats"].keys).to eq(%w[json yaml cbor])
      expect(yeptris["features"])
        .to include("json", "yaml", "cbor", "json_schema")

      teptris = Moxml::Engines.manifest("teptris")
      expect(teptris["formats"].keys).to eq(["toml"])
      expect(teptris["features"]).to include("toml", "json_schema")
    end

    it "answers an absent manifest for an uninstalled engine" do
      reptirs = Moxml::Engines.manifest("reptirs")

      expect(reptirs).to include(
        "engine" => "reptirs",
        "implementation" => "rust",
        "available" => false,
        "source" => "absent",
      )
      expect(reptirs["formats"]).to eq({})
    end

    it "rejects an unknown engine name" do
      expect { Moxml::Engines.manifest("nope") }
        .to raise_error(Moxml::EngineError) { |error|
          expect(error.reason).to eq(:unknown_engine)
          expect(error.engine).to eq("nope")
        }
    end
  end

  describe ".select" do
    it "selects the backend per format by priority" do
      expect(Moxml::Engines.select(:xml)).to eq(:leptris)
      expect(Moxml::Engines.select(:html)).to eq(:leptris)
      expect(Moxml::Engines.select(:json)).to eq(:yeptris)
      expect(Moxml::Engines.select(:yaml)).to eq(:yeptris)
      expect(Moxml::Engines.select(:cbor)).to eq(:yeptris)
      expect(Moxml::Engines.select(:toml)).to eq(:teptris)
    end

    it "answers nil for a format with no installed engine" do
      expect(Moxml::Engines.select(:rdf)).to be_nil
      expect(Moxml::Engines.select(:jsonld)).to be_nil
      expect(Moxml::Engines.select(:shacl)).to be_nil
    end

    it "raises EngineSelectionError from select! when no engine is installed" do
      expect { Moxml::Engines.select!(:rdf) }
        .to raise_error(Moxml::EngineSelectionError) { |error|
          expect(error.reason).to eq(:no_engine)
          expect(error).to be_a(Moxml::EngineError)
        }
    end

    it "verifies required features against the manifest" do
      expect(
        Moxml::Engines.select(:json, require_features: ["json_schema"]),
      ).to eq(:yeptris)
      expect do
        Moxml::Engines.select(:json, require_features: ["telepathy"])
      end.to raise_error(Moxml::EngineSelectionError) { |error|
        expect(error.reason).to eq(:missing_feature)
        expect(error.message).to include("telepathy")
      }
    end

    it "rejects an unknown format" do
      expect { Moxml::Engines.select(:bogus) }
        .to raise_error(ArgumentError, /unknown format/)
    end
  end

  describe "environment override" do
    it "pins the backend for a format" do
      with_env("MOXML_ENGINE_TOML", "teptris") do
        expect(Moxml::Engines.select(:toml)).to eq(:teptris)
      end
      with_env("MOXML_ENGINE_XML", "leptris") do
        expect(Moxml::Engines.select(:xml)).to eq(:leptris)
      end
    end

    it "refuses an override that is not a candidate for the format" do
      with_env("MOXML_ENGINE_JSON", "teptris") do
        expect { Moxml::Engines.select(:json) }
          .to raise_error(Moxml::EngineSelectionError) { |error|
            expect(error.reason).to eq(:override_not_a_candidate)
            expect(error.message).to include("MOXML_ENGINE_JSON=teptris")
          }
      end
    end

    it "refuses an override naming an unavailable engine" do
      with_env("MOXML_ENGINE_RDF", "reptirs") do
        expect { Moxml::Engines.select(:rdf) }
          .to raise_error(Moxml::EngineSelectionError) { |error|
            expect(error.reason).to eq(:unavailable)
          }
      end
    end
  end

  describe "shipped manifest consumption" do
    it "reads a manifest from MOXML_ENGINE_MANIFEST_DIR" do
      with_manifest_dir do |dir|
        with_env(Moxml::Engines::MANIFEST_DIR_ENV, dir) do
          manifest = Moxml::Engines.manifest("leptris")

          expect(manifest).to include(
            "engine" => "leptris",
            "source" => "manifest-dir",
            "available" => true,
            "spi_version" => 1,
          )
          expect(manifest["formats"].keys).to eq(%w[xml html])
          expect(Moxml::Engines.select(:xml)).to eq(:leptris)
        end
      end
    end

    it "raises EngineCompatibilityError on an unsupported SPI version" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "leptris.json"), JSON.generate(
                                                     "manifest_version" => 1,
                                                     "engine" => "leptris",
                                                     "spi_version" => 2,
                                                     "formats" => { "xml" => {} },
                                                     "features" => %w[xml],
                                                   ))
        with_env(Moxml::Engines::MANIFEST_DIR_ENV, dir) do
          expect { Moxml::Engines.select(:xml) }
            .to raise_error(Moxml::EngineCompatibilityError) { |error|
              expect(error.reason).to eq(:spi_version)
              expect(error.engine).to eq("leptris")
              expect(error.message).to include("SPI version 2")
            }
        end
      end
    end

    it "rejects unreadable or malformed manifest files" do
      Dir.mktmpdir do |dir|
        bad_json = File.join(dir, "bad.json")
        File.write(bad_json, "{not json")
        expect { Moxml::Engines.read_manifest(bad_json) }
          .to raise_error(Moxml::EngineError) { |error|
            expect(error.reason).to eq(:invalid_manifest)
          }

        missing = File.join(dir, "missing.json")
        expect { Moxml::Engines.read_manifest(missing) }
          .to raise_error(Moxml::EngineError) { |error|
            expect(error.reason).to eq(:manifest_unreadable)
          }
      end
    end

    it "rejects manifests with missing keys, a wrong version or non-objects" do
      Dir.mktmpdir do |dir|
        incomplete = File.join(dir, "incomplete.json")
        File.write(incomplete, JSON.generate("engine" => "leptris"))
        expect { Moxml::Engines.read_manifest(incomplete) }
          .to raise_error(Moxml::EngineError) { |error|
            expect(error.reason).to eq(:invalid_manifest)
            expect(error.message).to include("missing")
          }

        wrong_version = File.join(dir, "v2.json")
        File.write(wrong_version, JSON.generate(
                                    "manifest_version" => 2, "engine" => "x",
                                    "spi_version" => 1, "formats" => {}
                                  ))
        expect { Moxml::Engines.read_manifest(wrong_version) }
          .to raise_error(Moxml::EngineError) { |error|
            expect(error.reason).to eq(:manifest_version)
          }

        not_object = File.join(dir, "array.json")
        File.write(not_object, "[1, 2]")
        expect { Moxml::Engines.read_manifest(not_object) }
          .to raise_error(Moxml::EngineError) { |error|
            expect(error.reason).to eq(:invalid_manifest)
          }
      end
    end
  end

  describe ".report (capability discovery)" do
    it "answers every engine manifest, the selected formats and the SPI version" do
      report = Moxml::Engines.report

      expect(report["spi_version"]).to eq(1)
      expect(report["manifests"].keys).to eq(Moxml::Engines::ENGINES)
      expect(report["formats"]).to eq(
        xml: :leptris, html: :leptris, json: :yeptris, yaml: :yeptris,
        cbor: :yeptris, toml: :teptris, rdf: nil, jsonld: nil,
        shacl: nil, shex: nil
      )
      expect(report).to be_frozen
      skip "Ractor unavailable" unless defined?(Ractor) &&
        Ractor.respond_to?(:shareable?)

      expect(Ractor.shareable?(report)).to be(true)
    end
  end

  describe ".lane" do
    it "reports the lane per engine" do
      begin
        require "teptris"
      rescue LoadError
        nil
      end
      expect(Moxml::Engines.lane("leptris"))
        .to eq(Moxml::Adapter::Leptris::NATIVE_READ_LAYER ? :native : :ffi)
      expect(Moxml::Engines.lane("teptris"))
        .to eq(defined?(TeptrisExt) ? :native : :absent)
      expect(Moxml::Engines.lane("reptirs")).to eq(:absent)
    end

    it "uses the lane name in the probe manifest" do
      manifest = Moxml::Engines.manifest("leptris")

      expect(manifest["lane"]).to eq(Moxml::Engines.lane("leptris").to_s)
    end
  end

  describe "typed error mapping" do
    it "maps the engine error classes to the model taxonomy" do
      expect(Moxml::Engines::ERROR_MAP)
        .to include("Yeptris::ParseError" => "Moxml::FormatParseError")
      expect(Moxml::Engines::ERROR_MAP)
        .to include("Yeptris::JSON::ParseError" => "Moxml::FormatParseError")
      expect(Moxml::Engines::ERROR_MAP).to include(
        "Teptris::Error" => "Moxml::FormatSerializationError",
      )
      expect(Moxml::Engines::ERROR_MAP).to include(
        "Teptris::ParseError" => "Moxml::FormatParseError",
      )
    end

    it "translates real engine parse errors with the format and position" do
      require "yeptris"
      error = begin
        Yeptris::JSON.load("{bad")
      rescue StandardError => e
        e
      end
      translated = Moxml::Engines.translate_error(error, format: :json)

      expect(translated).to be_a(Moxml::FormatParseError)
      expect(translated.format).to eq(:json)
      expect(translated.to_s).to include("not strict JSON at byte 1")

      # teptris is an optional runtime dependency (the TOML face loads
      # it lazily); bundles without the native gem still run this spec.
      begin
        require "teptris"
      rescue LoadError
        nil
      end
      if defined?(Teptris::TOML)
        toml_error = begin
          Teptris::TOML.load("a = \n")
        rescue StandardError => e
          e
        end
        translated_toml = Moxml::Engines.translate_error(toml_error,
                                                         format: :toml)
        expect(translated_toml).to be_a(Moxml::FormatParseError)
        expect(translated_toml.format).to eq(:toml)
        expect(translated_toml.line).to eq(1)
        expect(translated_toml.column).to eq(5)
        expect(translated_toml.offset).to eq(4)
      end
    end

    it "translates a real CBOR encode refusal" do
      require "yeptris"
      skip "the CBOR codec is unavailable in this engine build" unless Yeptris::CBOR.available?

      error = begin
        Yeptris::CBOR.dump(Object.new)
      rescue StandardError => e
        e
      end
      translated = Moxml::Engines.translate_error(error, format: :cbor)

      expect(translated).to be_a(Moxml::FormatSerializationError)
      expect(translated.format).to eq(:cbor)
    end

    it "returns an unmapped error unchanged" do
      error = RuntimeError.new("plain")

      expect(Moxml::Engines.mapped_error_class(error)).to be_nil
      expect(Moxml::Engines.translate_error(error)).to equal(error)
    end
  end
end
