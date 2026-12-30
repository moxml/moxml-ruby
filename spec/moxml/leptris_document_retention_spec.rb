# frozen_string_literal: true

require "spec_helper"

# lutaml#1352: the leptris adapter recorded every parsed
# document's root in a class-level registry and memoized every bridge
# in another, both strong on the engines where Context::WEAK_WRAPPERS is
# false (CRuby < 3.4 and >= 4.1, moxml#303). A binding document recorded there
# pinned its native tree and its wrappers for the process: a consumer
# parsing one large document per example retained every document it
# parsed. The registry is the pre-1.9.163.5 document lookup, which
# doc_for never reads once the native layer exposes the owning document,
# and the memo is a fast path the binding's own wrap cache already
# serves. This spec pins the outcome: once the consumer drops its
# documents and releases the context, nothing of them stays.
RSpec.describe "leptris parsed-document retention (#1352)" do
  # Collect until the live count stops dropping: a conservative stack
  # scan can postpone a collection by a cycle, and Windows Ruby 3.3 lags
  # by 1-2 objects after a single GC.start (moxml-ruby#911). The stack
  # scrub overwrites dead frames' slots the collector still scans.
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

  let(:ctx) { Moxml.new(:leptris) }
  let(:body) { "<r>#{'<x><y>v</y></x>' * 120}</r>" }

  it "does not retain documents across parse-and-drop cycles" do
    # The #1352 symptom is ACCUMULATION: a process parsing and dropping
    # documents retained one more set per parse, whatever else it held.
    # The assertion is therefore growth-bounded against a warm
    # baseline, not an absolute zero — other live documents in the
    # process (other examples') are not this example's business.
    ctx.parse(body)
    baseline_docs = live(Leptris::XML::Document)
    baseline_elements = live(Leptris::XML::Element)

    3.times do
      # The cycle runs in a Fiber that terminates before the example
      # collects: its stack (the locals that carried the documents and
      # the bridged wrappers) is freed with it, so a conservative stack
      # scan cannot resurrect a document the consumer dropped.
      Fiber.new do
        documents = Array.new(3) { ctx.parse(body) }
        # Bridged nodes, as a consumer's hydrator mints them; each one
        # answers its owning document (the memoized path).
        bridged = documents.flat_map { |doc| doc.root.children.map(&:native) }
          .map { |native| Moxml::Node.wrap(native, ctx) }
        bridged.each(&:document)
        expect(live(Leptris::XML::Document)).to be > baseline_docs

        bridged.clear
        documents.clear
        ctx.release
      end.resume

      expect(live(Leptris::XML::Document)).to be <= baseline_docs
      expect(live(Leptris::XML::Element)).to be <= baseline_elements
    end
  end

  it "still answers a bridged node's owning document" do
    doc = ctx.parse("<r><x>v</x></r>")
    x = Moxml::Node.wrap(doc.root.children.first.native, ctx)

    expect(x.document.to_xml).to eq(doc.to_xml)
    expect(x.document).to equal(Moxml::Node.wrap(doc.root.children.first.native, ctx).document)
  end

  # moxml/moxml-ruby#822: the context is REUSED and never released —
  # the shape of a long-lived renderer that hands one Moxml.new around
  # its whole process life. On the weak-registry lane the entries die
  # with the wrappers the caller dropped; on the strong lane this is
  # the documented #648 trade (the context pins until it releases), so
  # the lane is the assertion and the count only runs where the
  # contract says the documents go.
  it "retains nothing from a reused, unreleased context's dropped documents" do
    skip "requires a weak-registry engine (#648)" unless Moxml::Context::WEAK_WRAPPERS

    parse_batch(ctx, 1)
    baseline = live(Leptris::XML::Document)

    parse_batch(ctx, 300)

    expect(live(Leptris::XML::Document)).to be <= baseline
  end

  # The batch is minted in its own frame: a document left in the
  # example frame's locals stays marked by the conservative stack scan
  # and reads as retention. Each parse is walked the way every consumer
  # walks one — the traversal is what mints the wrappers the registry
  # has to let go of (a bare parse mints too few to be observable, the
  # same trap the #1352 example above records).
  def parse_batch(target, count)
    count.times do
      doc = target.parse(body)
      doc.root.xpath("//y")
    end
    nil
  end
end
