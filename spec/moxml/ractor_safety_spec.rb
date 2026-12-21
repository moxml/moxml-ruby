# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Ractor safety" do
  def ractor_value(ractor)
    ractor.respond_to?(:value) ? ractor.value : ractor.take
  end

  def ractor_supported?
    defined?(Ractor) && Ractor.respond_to?(:new)
  end

  before do
    skip "Ractor unavailable on this runtime" unless ractor_supported?
  end

  describe "Config and Entity class memos (#722)" do
    it "builds a per-Ractor Config seeded from the main config" do
      Moxml.with_config(:leptris, false, "UTF-8") do
        Moxml::Config.default
        Moxml::Config.default.default_indent = 6

        result = ractor_value(Ractor.new do
          config = Moxml::Config.default
          same = config.equal?(Moxml::Config.default)
          seeded = [config.adapter_name, config.strict_parsing,
                    config.default_indent].freeze
          config.default_encoding = "ISO-8859-1"
          [:ok, same, seeded, config.default_encoding].freeze
        rescue StandardError => e
          [:error, e.class.name.to_s.dup.freeze, e.message.to_s.dup.freeze].freeze
        end)

        expect(result[0]).to eq(:ok)
        expect(result[1]).to be(true)
        expect(result[2]).to eq([:leptris, false, 6])
        expect(result[3]).to eq("ISO-8859-1")
        expect(Moxml::Config.default.default_encoding).to eq("UTF-8")
      end
    end

    it "resolves the entity probe per Ractor" do
      Moxml::Entity.nonstandard_entity?("&foo;")

      result = ractor_value(Ractor.new do
        [:ok, Moxml::Entity.nonstandard_entity?("&foo;"),
         Moxml::Entity.nonstandard_entity?("&amp;")].freeze
      rescue StandardError => e
        [:error, e.class.name.to_s.dup.freeze, e.message.to_s.dup.freeze].freeze
      end)

      expect(result).to eq([:ok, true, false])
    end

    it "parses and serializes in a non-main Ractor" do
      Moxml.with_config(:leptris, true, "UTF-8") do
        # Load the lazy adapter/wrapper/emitter files on the main
        # Ractor: Ruby < 3.4 rejects autoload requires from workers.
        main_doc = Moxml.parse("<root><a>x &amp; y</a></root>")
        main_root = main_doc.root
        [main_root.name, main_root.element?, main_doc.to_xml]

        result = ractor_value(Ractor.new do
          doc = Moxml.parse("<root><a>x &amp; y</a></root>")
          xml = doc.to_xml
          [:ok, doc.root.name.freeze, doc.root.element?,
           xml.dup.freeze].freeze
        rescue StandardError => e
          [:error, e.class.name.to_s.dup.freeze, e.message.to_s.dup.freeze].freeze
        end)

        expect(result[0..2]).to eq([:ok, "root", true])
        expect(result[3]).to include("<a>x &amp; y</a>")
      end
    end

    it "parses in a non-main Ractor from a cold process" do
      skip "requires per-Ractor require support (Ruby >= 3.4)" if
        (RUBY_VERSION.split(".").map(&:to_i) <=> [3, 4]).negative?

      script = <<~RUBY
        require "moxml"
        r = Ractor.new do
          doc = Moxml.parse("<root><a>x</a></root>")
          xml = doc.to_xml
          [doc.root.name.freeze, xml.dup.freeze].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        unless value[0] == "root" && value[1].include?("<a>x</a>")
          abort "FAIL"
        end
        puts "OK"
      RUBY

      out = IO.popen(
        [RbConfig.ruby, "-e", script],
        err: ["/dev/null", "w"],
        "RUBYOPT" => "-rbundler/setup",
        &:read
      )

      expect(out.strip).to eq("OK")
    end
  end

  describe "adapter attachment registries (#723)" do
    it "uses a separate attachment registry per Ractor" do
      Moxml.with_config(:leptris, true, "UTF-8") do
        Moxml.parse("<root/>")
        main_attachments = Moxml::Adapter::Leptris.attachments
        main_key = Object.new
        main_attachments.set(main_key, :shared_probe, :main_value)

        result = ractor_value(Ractor.new do
          attachments = Moxml::Adapter::Leptris.attachments
          key = Object.new
          attachments.set(key, :probe, :worker_value)
          [:ok, attachments.equal?(Moxml::Adapter::Leptris.attachments),
           attachments.get(key, :probe), attachments.object_id].freeze
        rescue StandardError => e
          [:error, e.class.name.to_s.dup.freeze, e.message.to_s.dup.freeze].freeze
        end)

        expect(result[0]).to eq(:ok)
        expect(result[1]).to be(true)
        expect(result[2]).to eq(:worker_value)
        expect(result[3]).not_to eq(main_attachments.object_id)
        expect(main_attachments.get(main_key, :shared_probe)).to eq(:main_value)
      end
    end

    it "provides a worker-local attachment registry for another adapter" do
      Moxml.new(:rexml).parse("<root/>")

      result = ractor_value(Ractor.new do
        attachments = Moxml::Adapter::Rexml.attachments
        key = Object.new
        attachments.set(key, :probe, 1)
        [:ok, attachments.get(key, :probe), attachments.class.name.freeze].freeze
      rescue StandardError => e
        [:error, e.class.name.to_s.dup.freeze, e.message.to_s.dup.freeze].freeze
      end)

      expect(result).to eq([:ok, 1, "Moxml::NativeAttachment"])
      expect(Moxml::Adapter::Rexml.attachments)
        .not_to be(Moxml::Adapter::Leptris.attachments)
    end
  end
end
