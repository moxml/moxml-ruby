# frozen_string_literal: true

require "spec_helper"

# #781: a Regexp object is a frozen per-ISeq singleton, and Ruby
# 3.3/3.4 corrupt the heap when two Ractors run one. This pass
# drives every API face that runs a shared Regexp in a worker and
# checks each answered object: a per-Ractor copy below 4.0, the
# shareable shared object on 4.0+.
ROUTED_SITE_SCRIPT = <<~'RUBY'
  require "moxml"
  require "moxml/css"
  require "moxml/signature"

  LOG_KEY = :__moxml_regexp_log__

  module Moxml
    module RactorLocal
      class << self
        alias_method :regexp_without_log, :regexp
        def regexp(pattern_or_regexp, options = 0)
          answer = regexp_without_log(pattern_or_regexp, options)
          if pattern_or_regexp.is_a?(::Regexp)
            (Thread.current[LOG_KEY] ||= []) << [pattern_or_regexp, answer]
          end
          answer
        end
      end
    end
  end

  STRICT_SCHEMA = (<<~XSD).freeze
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:x="urn:x">
      <xs:element name="r">
        <xs:complexType>
          <xs:sequence>
            <xs:any namespace="##other" processContents="strict"
                     notQName="x:foo"/>
            <xs:element name="n" type="xs:int" minOccurs="0"/>
          </xs:sequence>
        </xs:complexType>
      </xs:element>
    </xs:schema>
  XSD

  # One pass over every API face that runs a shared Regexp.
  def drive_routed_sites
    Moxml::Css.to_xpath(
      "a:nth-child(2) b:nth-child(odd):nth-child(even):not(c)[href^='x'][id]",
    )
    Moxml::XPath::Lexer.new("//a[1]/b-c/d_e").tokenize
    Moxml::VersionCompare.compare("1.2.3", "1.10.0")
    Moxml::Reference::Normalizer.expand_entities("&#65;&#x42;&lt;")

    context = Moxml.new(:leptris)
    doc = context.parse("<r xml:id='x'><a/><n>3</n></r>")
    doc.xpath("//a[1]").size
    doc.css("a:nth-child(1)").size
    resolver = Moxml::Signature::ReferenceResolver.new(
      context: context, document: doc,
    )
    resolver.resolve("#x")
    resolver.resolve("xpointer(/)")
    resolver.resolve("xpointer(id('x'))")
    context.xsd(STRICT_SCHEMA).validate("<r><p xmlns='urn:x'/><n>7</n></r>")
    nil
  end

  def regexp_log
    Thread.current[LOG_KEY] || []
  end

  # Pattern sources the pass must reach (substring matches): the
  # sites the follow-up routed (#781).
  ROUTED_SOURCES = [
    "nth-child",            # Css pseudo predicates
    '\Anot\(',
    '\A[\w:-]+',            # Css attribute predicate
    '\A[~^$*|]?=',
    "[a-zA-Z_]",            # XPath lexer name start
    '\A#',                  # Signature reference URIs
    "xpointer",
    '\A[0-9A-Fa-f]+\z',     # Reference numeric entities
    '\A\d+',                # VersionCompare
    '\A([^:]+):(.+)\z',     # XSD notQName
    '^\{(.*)\}',            # XSD qname namespace
    '\}(.*)$',              # XSD qname local part
  ].freeze

  # Main Ractor: the handed object comes back untouched.
  drive_routed_sites
  main_log = regexp_log
  abort "main Ractor had no routed calls" if main_log.empty?
  changed = main_log.reject { |pattern, answer| answer.equal?(pattern) }
  abort "main Ractor replaced #{changed.map { |p, _| p.source }.uniq.inspect}" unless changed.empty?
  main_sources = main_log.map { |pattern, _| pattern.source }.uniq

  r = Ractor.new do
    begin
      drive_routed_sites
      log = regexp_log
      # Every distinct pattern the pass runs, with the object it
      # got, whether that is the handed object, and whether the
      # answer is shareable (the Ruby 4.0+ contract).
      [
        log.size,
        log.map do |pattern, answer|
          [pattern.source, pattern.options, answer.equal?(pattern),
           Ractor.shareable?(answer)]
        end.uniq,
        log.reject do |pattern, answer|
          answer.source == pattern.source && answer.options == pattern.options
        end.size,
      ].freeze
    rescue StandardError => e
      [:error, e.class.name, e.message].freeze
    end
  end
  value = r.respond_to?(:value) ? r.value : r.take
  abort "worker raised: #{value.inspect}" if value.first == :error

  calls, worker_rows, mismatched = value
  copies = Moxml::RactorLocal::SHARED_REGEXP_UNSAFE
  abort "worker had no routed calls" unless calls.positive?
  abort "worker lost source/options on #{mismatched} calls" unless mismatched.zero?
  if copies
    reused = worker_rows.select { |_, _, same, _| same }
    abort "worker ran a main-Ractor Regexp at #{reused.size} sites" unless reused.empty?
  else
    unshared = worker_rows.reject { |_, _, same, _| same }
    abort "Ruby 4.0+ should share the object: #{unshared.inspect}" if unshared.any?
    frozen_out = worker_rows.reject { |_, _, _, shareable| shareable }
    abort "shared Regexp is not shareable: #{frozen_out.inspect}" if frozen_out.any?
  end
  worker_sources = worker_rows.map { |source, _, _| source }
  missing = ROUTED_SOURCES.reject do |expected|
    worker_sources.any? { |source| source.include?(expected) }
  end
  abort "worker never reached: #{missing.inspect}" unless missing.empty?
  absent = main_sources - worker_sources
  abort "worker skipped patterns main ran: #{absent.inspect}" unless absent.empty?
  puts "RACTOR_OK"
RUBY

RSpec.describe "Ractor safety" do
  include RactorScriptHelper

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

  describe "worker operations" do
    it "serializes elements without NATIVE_FAST in a non-main Ractor (#745)" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        require "leptris"
        Leptris::XML.module_eval do
          remove_const(:NATIVE_FAST) if const_defined?(:NATIVE_FAST, false)
        end
        Moxml.parse("<warm/>")
        r = Ractor.new do
          begin
            doc = Moxml.parse("<r><a>x</a><b/><!-- <c/> --></r>")
            root_xml = doc.root.to_xml(expand_empty: false)
            doc_xml = doc.to_xml(expand_empty: false)
            expanded = doc.to_xml
            unit = doc.to_xml(indent: 1, indent_text: "\t")
            ok = root_xml.include?("<a>x</a>") &&
              doc_xml.include?("<a>x</a>") &&
              expanded.include?("<b></b>") &&
              expanded.include?("<!-- <c/> -->") &&
              unit.include?("\t<b></b>")
            ok ? [:ok].freeze : [:bad, root_xml, doc_xml, expanded, unit].freeze
          rescue StandardError => e
            [:error, e.class.name, e.message].freeze
          end
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad fallback serialization: #{value.inspect}" unless
          value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "serializes expanded documents in a non-main Ractor" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.parse("<warm><a/></warm>").to_xml
        r = Ractor.new do
          begin
            doc = Moxml.parse(
              %(<root><a/><b><c/></b><!-- <d/> --><e><![CDATA[<f/>]]></e><?pi <g/>?></root>)
            )
            default = doc.to_xml
            indented = doc.to_xml(indent: 2, indent_text: "  ")
            plain = doc.to_xml(expand_empty: false)
            ok = default.include?("<a></a>") &&
              default.include?("<c></c>") &&
              default.include?("<!-- <d/> -->") &&
              default.include?("<![CDATA[<f/>]]>") &&
              default.include?("<?pi <g/>?>") &&
              indented.include?("    <a></a>") &&
              plain.include?("<a/>")
            ok ? [:ok].freeze : [:bad, default, indented, plain].freeze
          rescue StandardError => e
            [:error, e.class.name, e.message].freeze
          end
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad ractor document serialize: #{value.inspect}" unless
          value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "handles node, XPath, CSS, encoding, and C14n work in a non-main Ractor" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        warm = Moxml.parse(%q(<s xmlns="urn:x"><p><q/></p></s>))
        warm.xpath("//x:p", "x" => "urn:x")
        warm.css("p")
        Moxml::C14n.canonicalize(warm)
        Moxml.fragment(:leptris) { |xml| xml.warm }

        r = Ractor.new do
          checks = {}
          doc = Moxml.parse(%q(<s xmlns="urn:x"><p id="1"><q/></p></s>))
          checks[:xpath_local] = doc.xpath("//*[local-name()='p']").size == 1
          checks[:xpath_namespaced] =
            doc.xpath("//x:p", "x" => "urn:x").size == 1
          checks[:at] = doc.at("//*[local-name()='q']")&.name == "q"
          p_el = doc.root.elements.first
          q_el = p_el.elements.first
          p_el.namespace = nil
          checks[:namespace_clear] =
            p_el.namespace.nil? && q_el.namespace&.uri == "urn:x"
          swap_doc = Moxml.parse("<r><a/><b/></r>")
          a = swap_doc.at("//a")
          swapped = a.swap("<x/>")
          checks[:swap] = swapped.equal?(a) &&
            swap_doc.root.elements.map(&:name) == %w[x b]
          after_doc = Moxml.parse("<r><a/></r>")
          an = after_doc.at("//a")
          checks[:after] = an.after("<b/>").equal?(an) &&
            after_doc.root.elements.map(&:name) == %w[a b]
          mn = Moxml.parse(%q(<r xml:lang="en"/>))
          checks[:attribute_with_ns] = mn.root.attribute_with_ns(
            "lang", "http://www.w3.org/XML/1998/namespace"
          )&.value == "en"
          raw = Moxml.parse("<r><a>x</a></r>")
          checks[:c14n] =
            Moxml::C14n.canonicalize(raw) == "<r><a>x</a></r>"
          checks[:c14n_exclusive] =
            Moxml::C14n.canonicalize_exclusive(raw) == "<r><a>x</a></r>"
          subset = Moxml::C14n.canonicalize_subset(
            Moxml.parse("<r><a>x</a><b>y</b></r>"),
            "//*[local-name()='a']",
          )
          checks[:c14n_subset] = subset.include?("<a>x</a>")
          checks[:css] =
            Moxml.parse(%q(<root><p class="x">t</p></root>)).css("p.x").size == 1
          bad = checks.reject { |_, ok| ok }.keys
          bad.empty? ? [:ok].freeze : [:bad, bad].freeze
        rescue StandardError => e
          [:error, e.class.name, e.message].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad worker result: #{value.inspect}" unless value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "builds via the Builder DSL in a non-main Ractor" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.fragment(:leptris) { |xml| xml.warm { |n| n << "x" } }
        Moxml.new(:leptris).build(&:warm)

        r = Ractor.new do
          checks = {}
          builder = Moxml.fragment(:leptris)
          builder.build do |xml|
            xml.root do
              xml.doctype(abbreviation: "x") { |n| n << "y" }
              xml.item { |n| n << "t" }
            end
          end
          frag = builder.to_xml
          checks[:doctype_tag] =
            frag.include?(%q(<doctype abbreviation="x">y</doctype>)) &&
            frag.include?("<item>t</item>")
          klass = Class.new do
            def helper(builder) = builder.tag("from-helper")
            def run(ctx)
              Moxml::Builder.new(ctx).build do |xml|
                xml.ext { helper(xml) }
              end
            end
          end
          doc = klass.new.run(Moxml.new(:leptris))
          checks[:sticky_arity] =
            doc.root.element_children.map(&:name) == ["tag"]
          sym_doc = Moxml.new(:leptris).build(&:wrapper)
          checks[:symbol_proc] = sym_doc.root.name == "wrapper"
          ns_doc = Moxml.new(:leptris).build do |xml|
            xml.root(xmlns: "urn:d") { xml.child("v") }
          end
          checks[:namespaces] = ns_doc.root.namespace_uri == "urn:d"
          bad = checks.reject { |_, ok| ok }.keys
          bad.empty? ? [:ok].freeze : [:bad, bad].freeze
        rescue StandardError => e
          [:error, e.class.name, e.message].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad builder result: #{value.inspect}" unless value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "serializes UTF-8 to ASCII and ISO-8859-1 in a worker and gates others" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.parse("<warm/>")
        r = Ractor.new do
          checks = {}
          enc = Moxml.parse("<r>é</r>").root.to_xml(encoding: "US-ASCII")
          checks[:encoding] =
            enc == "<r>&#233;</r>" && enc.encoding == Encoding::US_ASCII
          latin = Moxml.parse("<r>é</r>").root.to_xml(encoding: "ISO-8859-1")
          checks[:latin1] = latin.encoding == Encoding::ISO_8859_1 &&
            latin.b == "<r>\xE9</r>".b
          begin
            Moxml.parse("<r>é</r>").root.to_xml(encoding: "Windows-1252")
            checks[:gated_encoding] = false
          rescue Moxml::Error
            checks[:gated_encoding] = true
          end
          bad = checks.reject { |_, ok| ok }.keys
          bad.empty? ? [:ok].freeze : [:bad, bad].freeze
        rescue StandardError => e
          [:error, e.class.name, e.message].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad worker encoding result: #{value.inspect}" unless value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "runs HTML, SAX, Reader, and Plan work in a worker" do
      # The binding's SAX record parent read converts a pointer through a
      # 32-bit long on Windows: RangeError (bignum too big to convert
      # into 'long') on the Windows legs, #843.
      skip "the leptris SAX record depth is unavailable on Windows" if
        Gem.win_platform?

      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        def warm_streaming_apis
          warm = Moxml.new(:leptris)
          warm.parse_html_fragment("<p>x</p>").to_html
          warm.parse_html("<!DOCTYPE html><html><body><p>x</p></body></html>").to_html
          warm.sax_parse("<r><a>t</a></r>", Moxml::SAX::ElementHandler.new)
          reader = Moxml::Reader.new("<catalog><book/></catalog>", :leptris)
          reader.read
          plan = Moxml::Plan.new { on("record") { |attrs, _t, kids| [attrs, kids] } }
          plan.parse("<r><record><field>v</field></record></r>", warm)
        end
        warm_streaming_apis

        r = Ractor.new do
          checks = {}
          ctx = Moxml.new(:leptris)
          checks[:html_fragment] =
            ctx.parse_html_fragment("<p>a</p>tail").to_html == "<p>a</p>tail"
          html = ctx.parse_html("<!DOCTYPE html><html><body><br><p>x</p></body></html>")
          checks[:html] = html.to_html.include?("<br>")
          handler = Class.new(Moxml::SAX::Handler) do
            attr_reader :seen
            def initialize
              @seen = []
            end
            def on_start_element(name, _attrs, _namespaces)
              @seen << name
            end
          end.new
          ctx.sax_parse("<r><a>t</a></r>", handler)
          checks[:sax] = handler.seen == %w[r a]
          reader = Moxml::Reader.new("<catalog><book/></catalog>", :leptris)
          visits = []
          while reader.read
            visits << [reader.node_type, reader.name]
          end
          checks[:reader] = visits.include?(
            [Moxml::Reader::TYPE_ELEMENT, "book"],
          )
          plan = Moxml::Plan.new do
            on("record") { |attrs, _text, kids| [attrs["id"], kids] }
            on("field") { |_attrs, text, _| text }
          end
          rows = plan.parse(
            %q(<catalog><record id="r1"><field>v</field></record></catalog>),
            ctx,
          )
          checks[:plan] = rows == [["r1", ["v"]]]
          bad = checks.reject { |_, ok| ok }.keys
          bad.empty? ? [:ok].freeze : [:bad, bad].freeze
        rescue StandardError => e
          [:error, e.class.name, e.message].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad streaming API result: #{value.inspect}" unless value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "runs schema validation, XSLT, and REXML work in a worker" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        warm = Moxml.new(:leptris)
        if Moxml::XSD.supported?(warm)
          warm.xsd(%q(<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"><xs:element name="note" type="xs:string"/></xs:schema>))
        end
        if Moxml::RelaxNG.supported?(warm)
          warm.relaxng(%q(<element name="r" xmlns="http://relaxng.org/ns/structure/1.0"><attribute name="a"><text/></attribute></element>))
        end
        if Moxml::XSLT.supported?(warm)
          warm.xslt(%q(<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0"><xsl:template match="/"><out><xsl:value-of select="count(//i)"/></out></xsl:template></xsl:stylesheet>))
        end
        Moxml.new(:rexml).parse("<r/>")

        r = Ractor.new do
          checks = {}
          ctx = Moxml.new(:leptris)
          if Moxml::XSD.supported?(ctx)
            schema = ctx.xsd(%q(<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"><xs:element name="note" type="xs:string"/></xs:schema>))
            checks[:xsd] = schema.valid?("<note>x</note>") &&
              !schema.valid?("<wrong/>")
          end
          if Moxml::RelaxNG.supported?(ctx)
            schema = ctx.relaxng(%q(<element name="r" xmlns="http://relaxng.org/ns/structure/1.0"><attribute name="a"><text/></attribute></element>))
            checks[:relaxng] = schema.valid?(ctx.parse(%q(<r a="x"/>))) &&
              !schema.valid?(ctx.parse("<r/>"))
          end
          if Moxml::XSLT.supported?(ctx)
            sheet = ctx.xslt(%q(<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0"><xsl:template match="/"><out><xsl:value-of select="count(//i)"/></out></xsl:template></xsl:stylesheet>))
            checks[:xslt] =
              sheet.apply_to_string(ctx.parse("<r><i/><i/></r>")).include?(">2<")
          end
          checks[:rexml] = Moxml.new(:rexml).parse("<r/>").root.name == "r"
          bad = checks.reject { |_, ok| ok }.keys
          bad.empty? ? [:ok].freeze : [:bad, bad].freeze
        rescue StandardError => e
          [:error, e.class.name, e.message].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad schema/XSLT result: #{value.inspect}" unless value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "runs XML Signature round trips in a non-main Ractor" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        require "moxml/signature"
        require "openssl"
        warm_ctx = Moxml.new(:leptris)
        warm_doc = warm_ctx.parse("<doc><greeting>Hello</greeting></doc>")
        warm_sig = Moxml::Signature.sign(
          document: warm_doc, key: "s", context: warm_ctx,
          signature_method: "http://www.w3.org/2001/04/xmldsig-more#hmac-sha256",
          canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
          digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
          reference_uri: "",
          transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
        )
        Moxml::Signature::Serializer.new(context: warm_ctx).serialize(warm_sig)

        r = Ractor.new do
          checks = {}
          sign_and_verify = lambda do |key, method_uri|
            ctx = Moxml.new(:leptris)
            doc = ctx.parse("<doc><greeting>Hello</greeting></doc>")
            sig = Moxml::Signature.sign(
              document: doc, key: key, context: ctx,
              signature_method: method_uri,
              canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
              digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
              reference_uri: "",
              transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
            )
            serialized = Moxml::Signature::Serializer.new(context: ctx).serialize(sig)
            doc.root.add_child(serialized.root)
            Moxml::Signature.verify(context: ctx, document: doc, key: key).valid?
          end
          checks[:hmac] = sign_and_verify.call(
            "shared-secret",
            "http://www.w3.org/2001/04/xmldsig-more#hmac-sha256",
          )
          rsa_key = OpenSSL::PKey::RSA.generate(2048)
          checks[:rsa] = sign_and_verify.call(
            rsa_key,
            "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256",
          )
          bad = checks.reject { |_, ok| ok }.keys
          bad.empty? ? [:ok].freeze : [:bad, bad].freeze
        rescue StandardError => e
          [:error, e.class.name, e.message].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad signature result: #{value.inspect}" unless value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "runs a cold worker across caches, Builder, and signature lookup" do
      skip "requires per-Ractor require support (Ruby >= 3.4)" if
        (RUBY_VERSION.split(".").map(&:to_i) <=> [3, 4]).negative?

      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        r = Ractor.new do
          begin
            doc = Moxml.parse(%q(<s xmlns="urn:x"><p><q/></p></s>))
            q_el = doc.root.elements.first.elements.first
            c14n = Moxml::C14n.canonicalize(doc)
            digest = Moxml::Signature::Algorithms.lookup(
              :digest, "http://www.w3.org/2001/04/xmlenc#sha256"
            )
            hmac = Moxml::Signature::Algorithms.lookup(
              :signature_method,
              "http://www.w3.org/2001/04/xmldsig-more#hmac-sha256",
            )
            builder = Moxml.fragment(:leptris)
            builder.build { |xml| xml.r { xml.item("x") } }
            ok = q_el.namespace&.uri == "urn:x" &&
              c14n.include?("<q></q>") &&
              digest.name.end_with?("SHA256") &&
              hmac.name.end_with?("HmacSha") &&
              builder.to_xml.include?("<item>x</item>")
            ok ? [:ok].freeze : [:bad].freeze
          rescue StandardError => e
            [:error, e.class.name, e.message].freeze
          end
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad cold worker result: #{value.inspect}" unless value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "keeps concurrent Ractors isolated across shared caches" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.parse("<warm/>")
        Moxml::C14n.canonicalize(Moxml.parse("<warm/>"))
        Moxml.fragment(:leptris).tap { |b| b.build { |xml| xml.warm } }

        workers = 8.times.map do |i|
          Ractor.new(i) do |index|
            doc = Moxml.parse(%Q(<r><a id="#{index}">té#{index}</a><b/></r>))
            found = doc.xpath(%Q(//a[@id="#{index}"]))
            c14n = Moxml::C14n.canonicalize(doc)
            enc = doc.root.to_xml(encoding: "US-ASCII")
            builder = Moxml.fragment(:leptris)
            builder.build { |xml| xml.r { xml.item(index.to_s) } }
            Moxml::Config.default.default_indent = index
            ok = found.size == 1 && found.first.text == "té#{index}" &&
              c14n.include?(%Q(id="#{index}")) &&
              enc.include?("t&#233;#{index}") &&
              builder.to_xml.include?("<item>#{index}</item>") &&
              Moxml::Config.default.default_indent == index
            [index, ok].freeze
          end
        end
        values = workers.map { |w| w.respond_to?(:value) ? w.value : w.take }
        bad = values.reject { |_, ok| ok }
        abort "bad concurrent results: #{bad.inspect}" unless bad.empty?
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end
  end

  describe "global content and per-Ractor state" do
    it "keeps autoloads lazy on Ruby 3.4+ and preloads legacy Rubies" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        major, minor = RUBY_VERSION.split(".").map(&:to_i)
        legacy = major < 3 || (major == 3 && minor < 4)
        lazy = Moxml.constants(false).select do |name|
          !%i[Native Adapter].include?(name) && Moxml.autoload?(name)
        end
        if legacy
          abort "expected Ruby < 3.4 preload, got #{lazy.inspect}" unless lazy.empty?
        else
          abort "expected lazy autoloads at require, got #{lazy.inspect}" if lazy.empty?
          Moxml.preload_for_ractors!
        end
        Moxml::Adapter.load(:leptris)
        unresolved = Moxml.constants(false).select { |name| Moxml.autoload?(name) }
        # Moxml::Native (the opt-in magnus engine) stays lazy by design:
        # lib/moxml.rb leaves its autoload unresolved so the native
        # extension loads only when the host opts in.
        unresolved -= [:Native]
        [
          Moxml::Adapter::Leptris,
          Moxml::Adapter::CustomizedLeptris,
          Leptris::XML,
        ].each do |namespace|
          unresolved.concat(
            namespace.constants(false).select { |name| namespace.autoload?(name) },
          )
        end
        abort "unresolved autoloads: #{unresolved.inspect}" unless unresolved.empty?
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "resolves the Precono autoloads on the Ractor that loads the diagnostics" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml::Diagnostics
        unresolved = Precono.constants(false).select { |name| Precono.autoload?(name) }
        abort "unresolved Precono autoloads: #{unresolved.inspect}" unless unresolved.empty?
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "keeps optional engines unloaded at require time" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        %i[Yeptris Leptris Nokogiri LibXML].each do |name|
          abort "#{name} loaded" if Object.const_defined?(name)
        end
        unless $LOADED_FEATURES.grep(/yeptris/).empty?
          abort "yeptris feature loaded"
        end
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    # #781: a Regexp object is a frozen per-ISeq singleton, and Ruby
    # 3.3/3.4 corrupt the heap when two Ractors run one. Every routed
    # site must hand a worker its own copy on those runtimes, and keep
    # the shared object on 4.0+ (where the defect does not reproduce).
    # #781: a Regexp object is a frozen per-ISeq singleton, and Ruby
    # 3.3/3.4 corrupt the heap when two Ractors run one. Every routed
    # site must hand a worker its own copy on those runtimes, and keep
    # the shared object on 4.0+ (where the defect does not reproduce).
    it "hands every routed site a worker its own Regexp (#781)" do
      out = run_ractor_script(ROUTED_SITE_SCRIPT)
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "keeps EntityRegistry data and defaults Ractor-safe" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.with_config(:leptris, true, "UTF-8") do
          Moxml.parse("<warm/>")
          Moxml::EntityRegistry.entity_data
          Moxml::EntityRegistry.default
        end

        r = Ractor.new do
          checks = {}
          checks[:data] = Moxml::EntityRegistry.entity_data.size.positive?
          checks[:default] = Moxml::EntityRegistry.default.declared?("nbsp")
          checks[:shareable] = Ractor.shareable?(Moxml::EntityRegistry.entity_data)
          Moxml::EntityRegistry.reset
          checks[:reset] = Moxml::EntityRegistry.entity_data.size.positive?
          checks[:conformance] = [
            Moxml::EntityRegistry::ENTITY_CONFORMANCE_CASES,
            Moxml::XSD::BuiltinLexical::CONFORMANCE_CASES,
            Moxml::XSD::SchemaRules::Wildcard::WILDCARD_CASES,
          ].all? { |rows| rows.size.positive? }
          bad = checks.select { |_, ok| ok != true }.keys
          bad.empty? ? [:ok].freeze : [:bad, bad].freeze
        rescue StandardError => e
          [:error, e.class.name, e.message].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad entity registry result: #{value.inspect}" unless value == [:ok]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "answers the Nokogiri lazy probe without touching its engine in a worker" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml::Adapter.load(:nokogiri)
        r = Ractor.new do
          [:ok, Moxml::Adapter::Nokogiri.native_c14n_byte_safe?].freeze
        rescue StandardError => e
          [:error, e.class.name, e.message].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad nokogiri probe result: #{value.inspect}" unless value == [:ok, false]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "refuses Ractor-unsafe adapters with a named error" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.with_config(:leptris, true, "UTF-8") do
          Moxml.parse("<warm/>")
          Moxml::Adapter.load(:nokogiri)
        end
        capable = %i[leptris rexml].map { |name| Moxml::Adapter.ractor_capable?(name) }
        r = Ractor.new do
          %i[nokogiri libxml].map do |name|
            begin
              Moxml.new(name).parse("<r/>")
              [name, :bad]
            rescue Moxml::AdapterError => e
              [name, e.message.include?("non-main Ractor") ? :ok : e.message]
            end
          end.freeze
        rescue StandardError => e
          [:error, e.class.name, e.message].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad capability flags: #{capable.inspect}" unless capable == [true, true]
        abort "bad unsafe-adapter results: #{value.inspect}" unless
          value.all? { |entry| entry.is_a?(Array) && entry[1] == :ok }
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "keeps attachment registries safe in non-main Ractors" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        attachments = Moxml::NativeAttachment.for(:ractor_probe)
        attachments.set(Object.new, :probe, true)
        r = Ractor.new do
          registry = Moxml::NativeAttachment.for(:ractor_probe)
          keys = 400.times.map do |i|
            key = Object.new
            registry.set(key, :probe, i)
            key
          end
          GC.start
          ok = keys.each_with_index.all? { |key, i| registry.get(key, :probe) == i }
          keys.each { |key| registry.delete(key, :probe) }
          ok &&= keys.all? { |key| registry.none_set?(key, [:probe]) }
          [:ok, ok].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad attachment result: #{value.inspect}" unless value == [:ok, true]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "drops unminted bulk XPath results in non-main Ractors" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.with_config(:leptris, true, "UTF-8") do
          Moxml.parse("<warm/>")
          r = Ractor.new do
            100.times do |i|
              doc = Moxml.parse(%Q(<r><a id="#{i}">x</a><b/></r>))
              doc.xpath("//a").size
            end
            GC.start
            [:ok].freeze
          rescue StandardError => e
            [:error, e.class.name, e.message].freeze
          end
          value = r.respond_to?(:value) ? r.value : r.take
          abort "bad bulk xpath result: #{value.inspect}" unless value == [:ok]
        end
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "raises a named error for an unshareable custom entity provider" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.with_config(:leptris, true, "UTF-8") do
          Moxml.parse("<warm/>")
          config = Moxml::Config.default
          config.entity_load_mode = :custom
          config.entity_provider = -> { { "x" => "y" } }
        end
        r = Ractor.new do
          config = Moxml::Config.default
          config.entity_load_mode = :custom
          context = Moxml::Context.new(config)
          begin
            context.entity_registry
            [:bad].freeze
          rescue Moxml::Error => e
            [:ok, e.message.include?("entity_provider")].freeze
          end
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad entity-provider result: #{value.inspect}" unless value == [:ok, true]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "refuses to freeze or make_shareable a document instead of bricking it" do
      out = run_ractor_script(<<~RUBY)
        require "moxml"
        doc = Moxml.parse("<r><a>x</a></r>")
        begin
          doc.freeze
          abort "freeze did not raise"
        rescue Moxml::Error
          nil
        end
        begin
          Ractor.make_shareable(doc)
          abort "make_shareable did not raise"
        rescue Moxml::Error
          nil
        rescue Ractor::Error => e
          # Ruby 4.1 wraps an exception raised by #freeze in Ractor::Error.
          cause = e.cause
          abort "make_shareable failed with " + cause.class.name unless
            cause.is_a?(Moxml::Error)
        end
        abort "document bricked" unless doc.root.name == "r" &&
          doc.to_xml.include?("<a>x</a>")
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    # Ruby 4.1 enforces shareability on every constant a worker reads:
    # a frozen table whose entries are mutable raises IsolationError.
    it "lets a worker read the binding fast-wrap table" do
      skip "requires the leptris native layer (the binding fast-wrap table)" unless
        Moxml::Adapter::Leptris::NATIVE_READ_LAYER

      out = run_ractor_script(<<~RUBY)
        require "moxml"
        Moxml.parse("<warm/>").xpath("//a")
        table = Moxml::Adapter::Leptris.singleton_class.const_get(:BINDING_FAST_WRAP)
        abort "table not shareable" unless Ractor.shareable?(table)

        r = Ractor.new do
          entries = Moxml::Adapter::Leptris.singleton_class.const_get(:BINDING_FAST_WRAP)
          [entries.size, Moxml.parse("<r><a>x</a></r>").xpath("//a").first.text]
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad worker result: " + value.inspect unless value == [5, "x"]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "publishes install-invariant leptris verdicts and node maps to workers" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.with_config(:leptris, true, "UTF-8") do
          Moxml.parse("<warm/>")
          Moxml::Adapter::Leptris.native_c14n_byte_safe?
          Moxml::Adapter::Leptris.native_xpath_index_fixed?
          Moxml::Adapter::Leptris.children_read_splice_safe?
          Moxml::Adapter::Leptris.xmlns_native?
          Moxml::Adapter::Leptris.capabilities
          Moxml::Adapter::Leptris.engine_descriptor
          Moxml::Node.node_type_map
          Moxml::Node.contract_modules
        end
        expected = [
          Moxml::Adapter::Leptris.native_c14n_byte_safe?,
          Moxml::Adapter::Leptris.native_xpath_index_fixed?,
          Moxml::Adapter::Leptris.children_read_splice_safe?,
          Moxml::Adapter::Leptris.xmlns_native?,
          Moxml::Adapter::Leptris.capabilities,
          Moxml::Adapter::Leptris.engine_descriptor,
          Moxml::Node.node_type_map,
          Moxml::Node.contract_modules,
        ].freeze
        %i[
          probe_native_c14n_byte_safe probe_native_xpath_index_fixed
          probe_children_read_splice_safe probe_xmlns_native build_capabilities
        ].each do |probe|
          Moxml::Adapter::Leptris.define_singleton_method(probe) do
            raise "worker re-ran #{probe}"
          end
        end
        r = Ractor.new do
          [
            Moxml::Adapter::Leptris.native_c14n_byte_safe?,
            Moxml::Adapter::Leptris.native_xpath_index_fixed?,
            Moxml::Adapter::Leptris.children_read_splice_safe?,
            Moxml::Adapter::Leptris.xmlns_native?,
            Moxml::Adapter::Leptris.capabilities,
            Moxml::Adapter::Leptris.engine_descriptor,
            Moxml::Node.node_type_map,
            Moxml::Node.contract_modules,
          ].freeze
        end
        value = r.respond_to?(:value) ? r.value : r.take
        abort "bad published verdicts: #{value.inspect}" unless value == expected
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end

    it "parses JSON and YAML format faces in worker Ractors after preload_for_ractors!" do
      out = run_ractor_script(<<~'RUBY')
        require "moxml"
        Moxml.preload_for_ractors!
        workers = [
          Ractor.new { Moxml::JSON.parse('{"a":1}')["a"] },
          Ractor.new { Moxml::YAML.parse("a: 1")["a"] },
        ]
        values = workers.map { |w| w.respond_to?(:value) ? w.value : w.take }
        abort "bad format worker results: #{values.inspect}" unless values == [1, 1]
        puts "RACTOR_OK"
      RUBY
      expect(out).to include("RACTOR_OK"), "subprocess output:\n#{out}"
    end
  end
end
