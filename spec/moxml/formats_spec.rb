# frozen_string_literal: true

require "open3"
require "rbconfig"
require "spec_helper"

RSpec.describe "Moxml format faces (moxml#941, moxml#942)" do
  describe "Moxml::Formats.capabilities" do
    it "reports served faces true and blocked faces false" do
      caps = Moxml::Formats.capabilities

      expect(caps).to eq(
        yaml: true, json: true, toml: true, json_lines: false,
        cbor: true, jsonld: false, rdf: false
      )
      expect(caps.slice(:yaml, :json, :toml, :cbor).values)
        .to all(be(true))
      expect(caps.slice(:json_lines, :jsonld, :rdf).values)
        .to all(be(false))
    end

    it "is frozen and Ractor-shareable" do
      expect(Moxml::Formats.capabilities).to be_frozen
      skip "Ractor unavailable" unless defined?(Ractor) &&
        Ractor.respond_to?(:shareable?)

      expect(Ractor.shareable?(Moxml::Formats.capabilities)).to be(true)
    end
  end

  describe "top-level convenience methods" do
    it "delegates YAML, JSON and TOML operations to the format faces" do
      expect(Moxml.parse_yaml("a: 1\n")).to eq("a" => 1)
      expect(Moxml.parse_yaml_all("---\na: 1\n---\nb: 2\n"))
        .to eq([{ "a" => 1 }, { "b" => 2 }])
      expect(Moxml.serialize_yaml("a" => 1)).to include("a: 1")
      expect(Moxml.parse_json('{"a":1}')).to eq("a" => 1)
      expect(Moxml.serialize_json("a" => 1)).to eq('{"a":1}')
      expect(Moxml.parse_toml("a = 1\n")).to eq("a" => 1)
      expect(Moxml.serialize_toml("a" => 1)).to eq("a = 1\n")
    end
  end

  describe "error taxonomy" do
    it "keeps FormatParseError under ParseError and names the format" do
      error = Moxml::FormatParseError.new(
        "bad", format: :yaml, line: 2, column: 3
      )

      expect(error).to be_a(Moxml::ParseError)
      expect(error.format).to eq(:yaml)
      expect(error.line).to eq(2)
      expect(error.column).to eq(3)
      expect(error.reason).to be_nil
      expect(error.to_s).to include("Hint: Check YAML syntax")
      expect(Moxml::ParseError.new("bad").to_s)
        .to include("Hint: Check XML syntax")
    end

    it "carries the machine-readable failure reason when classified" do
      error = Moxml::FormatParseError.new(
        "bad key", format: :json, reason: :duplicate_key
      )

      expect(error.reason).to eq(:duplicate_key)
    end

    it "keeps FormatSerializationError under Moxml::Error" do
      error = Moxml::FormatSerializationError.new(
        "bad value", format: :toml, path: "$.port"
      )

      expect(error).to be_a(Moxml::Error)
      expect(error.format).to eq(:toml)
      expect(error.path).to eq("$.port")
      expect(error.to_s).to include("Format: TOML")
      expect(error.to_s).to include("Path: $.port")
    end
  end

  describe "engine isolation" do
    it "keeps Moxml::JSON distinct from the stdlib JSON constant" do
      expect(Moxml::JSON).not_to be(JSON)
      expect(Moxml::parse_json('{"a":1}')).to eq("a" => 1)
      expect(Moxml::Diagnostics.profile).not_to be_empty
    end
  end

  describe "lazy engine loading" do
    def fresh_process(script)
      lib = File.expand_path("../../lib", __dir__)
      Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
    end

    it "leaves yeptris and teptris unloaded at require time" do
      stdout, stderr, status = fresh_process(<<~RUBY)
        require "moxml"
        print [
          Object.const_defined?(:Yeptris),
          Object.const_defined?(:Teptris),
        ].inspect
      RUBY

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("[false, false]")
    end

    it "loads an engine only when its face is first called" do
      stdout, stderr, status = fresh_process(<<~RUBY)
        require "moxml"
        Moxml.parse_yaml("a: 1\\n")
        before = [Object.const_defined?(:Yeptris),
                  Object.const_defined?(:Teptris)]
        Moxml.parse_toml("a = 1\\n")
        after = [Object.const_defined?(:Yeptris),
                 Object.const_defined?(:Teptris)]
        print [before, after].inspect
      RUBY

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("[[true, false], [true, true]]")
    end

    it "keeps moxml usable when teptris is unavailable (JRuby shape)" do
      stdout, stderr, status = fresh_process(<<~RUBY)
        module Kernel
          alias_method :__moxml_require, :require
          def require(name)
            raise LoadError, "cannot load such file -- teptris" if name == "teptris"
            __moxml_require(name)
          end
        end
        require "moxml"
        print Moxml.parse("<a/>").root.name
        begin
          Moxml.parse_toml("a = 1\\n")
          print "NO ERROR"
        rescue Moxml::NotImplementedError => e
          print [:toml == e.feature, e.message.include?("teptris")].inspect
        end
      RUBY

      expect(status.success?).to be(true), stderr
      expect(stdout).to eq("a[true, true]")
    end
  end
end
