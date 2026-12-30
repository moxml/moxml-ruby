# frozen_string_literal: true

require "spec_helper"
require "moxml/c14n"

RSpec.describe "Moxml::C14n internal-DTD entity expansion" do
  def canonicalize_entity_xml(xml, adapter)
    Moxml.new(adapter).parse(xml).then { |doc| Moxml::C14n.canonicalize(doc) }
  end

  it "expands entity references in text and attribute values on every adapter" do
    xml = %(<!DOCTYPE d [<!ENTITY e "hello">]><d a="x&e;y">&e;</d>)
    expected = %(<d a="xhelloy">hello</d>)

    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      doc = Moxml.new(adapter).parse(xml)

      expect(Moxml::C14n.canonicalize(doc)).to eq(expected),
                                               "#{adapter}: default inclusive 1.0"
      expect(Moxml::C14n::Inclusive10.new.canonicalize(doc)).to eq(expected),
                                                                "#{adapter}: Ruby engine"
      expect(Moxml::C14n.canonicalize(doc, algorithm: :inclusive11)).to eq(expected),
                                                                        "#{adapter}: inclusive 1.1"
      expect(Moxml::C14n.canonicalize(doc, algorithm: :exclusive10)).to eq(expected),
                                                                        "#{adapter}: exclusive 1.0"
      expect(Moxml::C14n.canonicalize(doc.root)).to eq(expected),
                                                    "#{adapter}: element root"
    end
  end

  it "expands entity references for a source string input" do
    xml = %(<!DOCTYPE d [<!ENTITY e "hello">]><d>&e;</d>)
    expect(Moxml::C14n.canonicalize(xml)).to eq("<d>hello</d>")
  end

  it "declines the native inclusive10 lane for entity-bearing documents" do
    xml = %(<!DOCTYPE d [<!ENTITY e "hello">]><d>&e;</d>)
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      doc = Moxml.new(adapter).parse(xml)
      expect(Moxml::C14n.native_inclusive10(doc, :inclusive10, false, [])).to be_nil,
                                                                              "#{adapter}: native lane engaged for an entity document"
    end
  end

  it "expands nested and forward-declared entities" do
    xml = %(<!DOCTYPE d [<!ENTITY e "hello &f;"><!ENTITY f "&g;"><!ENTITY g "world">]><d>&e; &e;!</d>)
    expected = "<d>hello world hello world!</d>"

    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      expect(canonicalize_entity_xml(xml, adapter)).to eq(expected),
                                                       "#{adapter}: nested entities"
    end
  end

  it "escapes entity replacement text per C14N rules" do
    cases = {
      %(<!DOCTYPE d [<!ENTITY e "a&amp;b">]><d>&e;</d>) =>
        "<d>a&amp;b</d>",
      %(<!DOCTYPE d [<!ENTITY e "a&amp;b">]><d a="&e;"/>) =>
        %(<d a="a&amp;b"></d>),
      %(<!DOCTYPE d [<!ENTITY e "a&lt;b">]><d>&e;</d>) =>
        "<d>a&lt;b</d>",
      %(<!DOCTYPE d [<!ENTITY e "&quot;q&quot;">]><d>&e;</d>) =>
        %(<d>"q"</d>),
      %(<!DOCTYPE d [<!ENTITY e "&quot;q&quot;">]><d a="&e;"/>) =>
        %(<d a="&quot;q&quot;"></d>),
      %(<!DOCTYPE d [<!ENTITY e "<b>x</b>">]><d>&e;</d>) =>
        "<d>&lt;b&gt;x&lt;/b&gt;</d>",
    }

    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      cases.each do |xml, expected|
        expect(canonicalize_entity_xml(xml, adapter)).to eq(expected),
                                                         "#{adapter}: #{xml}"
      end
    end
  end

  it "does not re-expand escaped literal entity text" do
    xml = %(<!DOCTYPE d [<!ENTITY e "hello">]><d a="&amp;e;">&amp;e;</d>)
    expected = %(<d a="&amp;e;">&amp;e;</d>)

    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      expect(canonicalize_entity_xml(xml, adapter)).to eq(expected),
                                                       "#{adapter}: literal escaped entity text"
    end
  end

  it "expands entity references in namespace URIs" do
    xml = %(<!DOCTYPE doc [<!ENTITY e "-">]><doc><e xmlns="foo:x&e;y"/></doc>)
    expected = %(<doc><e xmlns="foo:x-y"></e></doc>)

    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      expect(canonicalize_entity_xml(xml, adapter)).to eq(expected),
                                                       "#{adapter}: namespace URI entity"
    end
  end

  it "expands entity references alongside character references in namespace URIs" do
    # The deprecated libxml adapter's namespace-attribute normalization
    # corrupts `&#38;` in xmlns values independently of entities (a
    # libxml-only quirk); the other adapters keep the corpus form.
    xml = %(<!DOCTYPE doc [<!ENTITY e "-">]><doc><e xmlns="foo:x&#38;x&amp;x&apos;x&e;x"/></doc>)
    expected = %(<doc><e xmlns="foo:x&amp;x&amp;x'x-x"></e></doc>)

    (Moxml::Adapter::AVAILABLE_ADAPTERS - %i[libxml]).each do |adapter|
      expect(canonicalize_entity_xml(xml, adapter)).to eq(expected),
                                                       "#{adapter}: namespace URI entity with character references"
    end
  end

  it "keeps the with_comments option" do
    xml = %(<!DOCTYPE d [<!ENTITY e "hello">]><d><!--c-->&e;</d>)

    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      doc = Moxml.new(adapter).parse(xml)
      expect(Moxml::C14n.canonicalize(doc)).to eq("<d>hello</d>"),
                                               "#{adapter}: comments dropped"
      expect(Moxml::C14n.canonicalize(doc, with_comments: true))
        .to eq("<d><!--c-->hello</d>"), "#{adapter}: comments kept"
    end
  end

  it "canonicalizes an entity document identically to its expanded form" do
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      context = Moxml.new(adapter)
      entity_doc = context.parse(%(<!DOCTYPE d [<!ENTITY e "hello">]><d>&e;</d>))
      expanded_doc = context.parse("<d>hello</d>")
      expect(Moxml::C14n.canonicalize(entity_doc))
        .to eq(Moxml::C14n.canonicalize(expanded_doc)),
            "#{adapter}: entity vs expanded canonical form"
    end
  end

  it "expands predefined entity reference nodes" do
    predefined = %w[amp lt gt quot apos]
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      context = Moxml.new(adapter)
      doc = context.create_document
      root = doc.create_element("d")
      doc.root = root
      predefined.each do |name|
        root.add_child(doc.create_entity_reference(name))
      end
      expect(Moxml::C14n.canonicalize(doc)).to eq(%(<d>&amp;&lt;&gt;"'</d>)),
                                               "#{adapter}: predefined entity references"
    end
  end

  it "expands entity references in subset canonicalization" do
    xml = %(<!DOCTYPE d [<!ENTITY e "hello">]><d><a>&e;</a></d>)
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      doc = Moxml.new(adapter).parse(xml)
      expect(Moxml::C14n.canonicalize_subset(doc, "//a")).to eq("<a>hello</a>"),
                                                             "#{adapter}: subset"
    end
  end

  it "raises on undefined entity references" do
    xml = %(<!DOCTYPE d [<!ENTITY e "hello">]><d>&missing;</d>)
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      # Recover parse: the strict lane rejects the undeclared reference
      # before a tree exists (#914).
      doc = Moxml.new(adapter).parse(xml, strict: false)
      expect { Moxml::C14n.canonicalize(doc) }
        .to raise_error(Moxml::Error, /undefined entity &missing;/),
            "#{adapter}: undefined entity"

      context = Moxml.new(adapter)
      built = context.create_document
      root = built.create_element("d")
      built.root = root
      root.add_child(built.create_entity_reference("missing"))
      expect { Moxml::C14n.canonicalize(built) }
        .to raise_error(Moxml::Error, /undefined entity &missing;/),
            "#{adapter}: built undefined entity"
    end
  end

  it "raises on external entity references" do
    xml = %(<!DOCTYPE d [<!ENTITY ext SYSTEM "x.dtd">]><d>&ext;</d>)
    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      doc = Moxml.new(adapter).parse(xml)
      expect { Moxml::C14n.canonicalize(doc) }
        .to raise_error(Moxml::Error, /external entity &ext;/),
            "#{adapter}: external entity"
    end
  end

  it "bounds recursive entity expansion" do
    self_ref = %(<!DOCTYPE d [<!ENTITY a "&a;">]><d>&a;</d>)
    laughs = <<~XML.strip
      <!DOCTYPE l [
      <!ENTITY a "aaaaaaaaaa">
      <!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;">
      <!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;">
      <!ENTITY d "&c;&c;&c;&c;&c;&c;&c;&c;&c;&c;">
      <!ENTITY e "&d;&d;&d;&d;&d;&d;&d;&d;&d;&d;">
      <!ENTITY f "&e;&e;&e;&e;&e;&e;&e;&e;&e;&e;">
      <!ENTITY g "&f;&f;&f;&f;&f;&f;&f;&f;&f;&f;">
      ]><l>&g;</l>
    XML

    Moxml::Adapter::AVAILABLE_ADAPTERS.each do |adapter|
      [self_ref, laughs].each do |xml|
        # Recover parse: the strict lane rejects recursive entities at
        # parse time (#914).
        doc = Moxml.new(adapter).parse(xml, strict: false)
        expect { Moxml::C14n.canonicalize(doc) }
          .to raise_error(Moxml::Error, /entity expansion limit exceeded/),
              "#{adapter}: #{xml[0, 40]}"
      end
    end
  end

  it "expands entity references kept as native nodes (leptris keep mode)" do
    skip "leptris adapter unavailable" unless Moxml::Adapter::AVAILABLE_ADAPTERS.include?(:leptris)

    config = Moxml::Config.new(:leptris, true, "UTF-8")
    config.entity_mode = :keep
    context = Moxml::Context.new(config)
    doc = context.parse(%(<!DOCTYPE d [<!ENTITY e "hello">]><d a="&e;">&e;</d>))

    expect(Moxml::C14n.canonicalize(doc)).to eq(%(<d a="hello">hello</d>))
    expect(Moxml::C14n::Inclusive10.new.canonicalize(doc))
      .to eq(%(<d a="hello">hello</d>))
    expect(Moxml::C14n.canonicalize(doc, algorithm: :exclusive10))
      .to eq(%(<d a="hello">hello</d>))
  end
end
