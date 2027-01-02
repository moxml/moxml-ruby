# frozen_string_literal: true

require "spec_helper"

# moxml#1057: attachment values that referenced their key native
# documents formed cycles through the strong object_id store, so the
# document finalizers never ran and whole native documents stayed
# pinned. These cover the address-token cache, the absorb reverse pin
# and the adoption pin on the weak-registry lane.
RSpec.describe "leptris native attachment retention (#1057)" do
  def live(klass)
    count = nil
    8.times do
      scrub_stack
      GC.start(full_mark: true, immediate_sweep: true)
      current = ObjectSpace.each_object(klass).count
      return current if count && current >= count

      count = current
    end
    count
  end

  def scrub_stack(depth = 256)
    return if depth.zero?

    scrub_stack(depth - 1)
  end

  def released(ctx)
    ctx.parse("<warm><a/></warm>")
    baseline = live(Leptris::XML::Document)
    Fiber.new do
      yield ctx
      nil
    end.resume
    expect(live(Leptris::XML::Document)).to be <= baseline
  end

  before do
    skip "requires a weak-registry engine (#648)" unless
      Moxml::Context::WEAK_WRAPPERS
  end

  it "releases a document whose address-token cache was populated" do
    ctx = Moxml.new(:leptris)
    body = "<r>#{'<x><y>v</y></x>' * 40}</r>"

    released(ctx) do |target|
      doc = target.parse(body)
      doc.root.add_child("<z/>")
      attachments = target.config.adapter.attachments
      expect(attachments.get(doc.native, :address_natives)).not_to be_nil
      expect(attachments.get(doc.native, :document_ref)).to be_a(
        Moxml::Adapter::Leptris::DocumentRef,
      )
    end
  end

  it "releases an absorbed source/destination pair after a cross-document move" do
    ctx = Moxml.new(:leptris)

    released(ctx) do |target|
      doc = target.parse("<r/>")
      other = target.parse("<other><new/></other>")
      doc.root.add_child(other.root.children.first)
      attachments = target.config.adapter.attachments
      if Moxml::Adapter::Leptris::NATIVE_DOC_ABSORB
        sources = attachments.get(doc.native, :absorbed_sources)
        expect(sources).to all(be_a(Moxml::Adapter::Leptris::DocumentRef))
        expect(attachments.get(other.native, :absorbed_by)).not_to be_nil
        expect(attachments.get(doc.native, :adopted_docs)).to be_nil
      end
    end
  end

  it "releases pinned documents after a non-absorbed cross-document attach" do
    ctx = Moxml.new(:leptris)

    released(ctx) do |target|
      doc = target.parse("<r/>")
      other = target.parse("<other/>")
      pi = other.create_processing_instruction(
        "xml-stylesheet", 'href="s.xsl"'
      )
      other.root.add_child(pi)
      doc.root.add_child(pi)
      expect(doc.root.to_xml).to include("<?xml-stylesheet")
    end
  end
end
