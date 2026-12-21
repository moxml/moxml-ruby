# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Ractor safety" do
  def ractor_supported?
    defined?(Ractor) && Ractor.respond_to?(:new)
  end

  def run_ractor_script(script)
    IO.popen(
      [RbConfig.ruby, "-e", script],
      err: %i[child out],
      "RUBYOPT" => "-rbundler/setup",
      &:read
    )
  end

  before do
    skip "Ractor unavailable on this runtime" unless ractor_supported?
  end

  describe "Config and Entity class memos (#722)" do
    it "builds a per-Ractor Config seeded from the main config" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.with_config(:leptris, false, "UTF-8") do
          Moxml::Config.default
          Moxml::Config.default.default_indent = 6

          r = Ractor.new do
            config = Moxml::Config.default
            same = config.equal?(Moxml::Config.default)
            seeded = config.adapter_name == :leptris &&
              config.strict_parsing == false && config.default_indent == 6
            config.default_encoding = "ISO-8859-1"
            [:ok, same, seeded, config.default_encoding == "ISO-8859-1"].freeze
          end
          value = r.respond_to?(:value) ? r.value : r.take
          abort "bad worker result: #{value.inspect}" unless
            value == [:ok, true, true, true]
          abort "main config mutated" unless
            Moxml::Config.default.default_encoding == "UTF-8"
        end
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "resolves the entity probe per Ractor" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml::Entity.nonstandard_entity?("&foo;")
        r = Ractor.new do
          [Moxml::Entity.nonstandard_entity?("&foo;"),
           Moxml::Entity.nonstandard_entity?("&amp;")].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad entity probe result: #{value.inspect}" unless value == [true, false]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "parses and serializes in a non-main Ractor" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.with_config(:leptris, true, "UTF-8") do
          main_doc = Moxml.parse("<root><a>x &amp; y</a></root>")
          main_root = main_doc.root
          [main_root.name, main_root.element?, main_doc.to_xml]

          r = Ractor.new do
            doc = Moxml.parse("<root><a>x &amp; y</a></root>")
            xml = doc.to_xml
            [:ok, doc.root.name == "root", doc.root.element?,
             xml.include?("<a>x &amp; y</a>")].freeze
          rescue StandardError => e
            [:error, e.class.name.to_s].freeze
          end
          value = r.respond_to?(:value) ? r.value : r.take
          abort "bad parse result: #{value.inspect}" unless
            value == [:ok, true, true, true]
        end
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "parses in a non-main Ractor from a cold process" do
      skip "requires per-Ractor require support (Ruby >= 3.4)" if
        (RUBY_VERSION.split(".").map(&:to_i) <=> [3, 4]).negative?

      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        r = Ractor.new do
          doc = Moxml.parse("<root><a>x</a></root>")
          xml = doc.to_xml
          [doc.root.name == "root", xml.include?("<a>x</a>")].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad cold parse result: #{value.inspect}" unless value == [true, true]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end
  end

  describe "adapter attachment registries (#723)" do
    it "uses a separate attachment registry per Ractor" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.with_config(:leptris, true, "UTF-8") do
          Moxml.parse("<root/>")
          main_attachments = Moxml::Adapter::Leptris.attachments
          main_key = Object.new
          main_attachments.set(main_key, :shared_probe, :main_value)

          r = Ractor.new do
            attachments = Moxml::Adapter::Leptris.attachments
            key = Object.new
            attachments.set(key, :probe, :worker_value)
            [:ok, attachments.equal?(Moxml::Adapter::Leptris.attachments),
             attachments.get(key, :probe) == :worker_value,
             attachments.object_id].freeze
          rescue StandardError => e
            [:error, e.class.name.to_s].freeze
          end
          value = r.respond_to?(:value) ? r.value : r.take
          abort "bad registry result: #{value.inspect}" unless
            value[0] == :ok && value[1] && value[2] &&
              value[3] != main_attachments.object_id
          abort "main attachment lost" unless
            main_attachments.get(main_key, :shared_probe) == :main_value
        end
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "provides a worker-local attachment registry for another adapter" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.new(:rexml).parse("<root/>")
        r = Ractor.new do
          attachments = Moxml::Adapter::Rexml.attachments
          key = Object.new
          attachments.set(key, :probe, 1)
          [:ok, attachments.get(key, :probe),
           attachments.class.name == "Moxml::NativeAttachment"].freeze
        rescue StandardError => e
          [:error, e.class.name.to_s].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad rexml registry result: #{value.inspect}" unless
          value == [:ok, 1, true]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end
  end
end
