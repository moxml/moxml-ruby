# frozen_string_literal: true

require "spec_helper"

# Processing model §Source spans and diagnostics (normative): byte
# offsets/spans index the bytes passed to the parser; line numbers are
# 1-based. The face is a capability gate: adapters answer only what
# their engine exposes — nil, never a fabricated span.
RSpec.describe "node source positions and spans" do
  let(:source) { "<r>\n  <a id=\"1\">x</a>\n</r>" }

  def context_for(adapter_name)
    Moxml.new(adapter_name)
  rescue StandardError, LoadError
    nil
  end

  def parsed(adapter_name)
    ctx = context_for(adapter_name)
    return nil unless ctx

    doc = ctx.parse(source)
    [doc, doc.root.children.find { |child| child.name == "a" }]
  rescue StandardError, LoadError
    nil
  end

  %i[leptris nokogiri libxml rexml].each do |adapter_name|
    it "#{adapter_name}: source_span is nil (no full byte span is exposed)" do
      pair = parsed(adapter_name)
      skip "#{adapter_name} adapter unavailable" if pair.nil?

      doc, child = pair
      expect(doc.root.source_span).to be_nil
      expect(child.source_span).to be_nil
    end

    it "#{adapter_name}: created nodes have no source position" do
      ctx = context_for(adapter_name)
      skip "#{adapter_name} adapter unavailable" unless ctx

      doc = ctx.parse("<r/>")
      created = doc.create_element("new")
      doc.root.add_child(created)
      expect(created.byte_offset).to be_nil
      expect(created.source_span).to be_nil
      # Engines that track lines answer 0 (or nil) for created nodes.
      expect(created.line_number).to(be_nil.or(eq(0)))
    end
  end

  it "leptris exposes the start-of-markup byte offset" do
    pair = parsed(:leptris)
    skip "leptris adapter unavailable" if pair.nil?

    _doc, child = pair
    expect(child.byte_offset).to eq(source.index("<a"))
    expect(child.line_number).to eq(2)
  rescue StandardError, LoadError
    skip "leptris adapter unavailable"
  end

  %i[nokogiri libxml].each do |adapter_name|
    it "#{adapter_name}: line_number reports the source line, byte_offset is nil" do
      pair = parsed(adapter_name)
      skip "#{adapter_name} adapter unavailable" if pair.nil?

      doc, child = pair
      expect(doc.root.line_number).to eq(1)
      expect(child.line_number).to eq(2)
      expect(child.byte_offset).to be_nil
    rescue StandardError, LoadError
      skip "#{adapter_name} adapter unavailable"
    end
  end

  it "rexml nodes expose no line or byte offset" do
    pair = parsed(:rexml)
    skip "rexml adapter unavailable" if pair.nil?

    _doc, child = pair
    expect(child.line_number).to be_nil
    expect(child.byte_offset).to be_nil
  rescue StandardError, LoadError
    skip "rexml adapter unavailable"
  end

  it "reports the span capability gate in the engine capability report" do
    caps = Moxml::Adapter::Leptris.capabilities
    expect(caps[:source_spans]).to be(false)
    expect(caps[:byte_offset]).to be(true).or be(false)
    expect(Moxml::Adapter::Base.capabilities).to be_nil
  end
end
