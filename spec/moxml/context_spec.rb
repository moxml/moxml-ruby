# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::Context do
  let(:context) { described_class.new }

  describe "#parse" do
    it "parses XML string" do
      doc = context.parse("<root><child/></root>")
      expect(doc).to be_a(Moxml::Document)
      expect(doc.root.name).to eq("root")
    end
  end

  describe "#parse_html" do
    it "delegates to the adapter's HTML mode" do
      ctx = Moxml.new(:nokogiri)
      doc = ctx.parse_html(%(<p>x</p>))
      expect(doc.root.name).to eq("html")
    end

    it "raises Moxml::AdapterError on adapters without an HTML mode" do
      ctx = Moxml.new(:rexml)
      expect { ctx.parse_html(%(<p>x</p>)) }.to raise_error(Moxml::AdapterError, /not supported/)
    end
  end

  describe "#config" do
    it "has a configuration" do
      expect(context.config).to be_a(Moxml::Config)
    end
  end

  describe "adapter access" do
    it "provides adapter through config" do
      expect(context.config.adapter).to be_a(Class)
      expect(context.config.adapter.ancestors).to include(Moxml::Adapter::Base)
    end
  end

  describe "#build" do
    it "creates a document via builder DSL" do
      doc = context.build do
        element("root") do
          element("child") do
            text("hello")
          end
        end
      end
      expect(doc).to be_a(Moxml::Document)
      expect(doc.root.name).to eq("root")
    end
  end

  describe "wrapper identity map" do
    it "hands back the same wrapper for the same native" do
      doc = context.parse("<root><item id='1'/></root>")
      first = doc.xpath("//item").first
      second = doc.xpath("//item").first
      expect(first).to equal(second)

      again = doc.root.children.last
      expect(again).to equal(first)
    end

    it "re-keys when refresh_native! swaps the native" do
      doc = context.create_document
      element = doc.create_element("x")
      doc.add_child(element)

      refreshed = doc.root
      expect(refreshed.name).to eq("x")

      # Exercise the swap explicitly: the map must answer the wrapper
      # under its CURRENT native after refresh_native!. (Probing the
      # pre-swap mint instead raced the wrap path — identity mints
      # register the map only when the canonical fast path was not
      # taken, which made the assertion order-sensitive.)
      replacement = doc.create_element("y")
      refreshed.refresh_native!(replacement.native)
      expect(context.wrapper_for(replacement.native)).to equal(refreshed)
    end
  end

  # #822: the registry flavor is a version ALLOWLIST of validated
  # WeakMap semantics. The 4.0 line was taken off it by 5f52d1ab —
  # whose own note records that the strong fallback did not stop the
  # crash it was aimed at, while it did make a reused context pin every
  # document it parsed. The 4.1 line was validated on 2027-01-02 (same
  # contract; see lib/moxml/context.rb). Pinned here so re-adding either
  # exclusion is a spec failure and not a memory report from the field.
  describe "wrapper registry flavor" do
    it "takes the weak registry on Ruby >= 3.4 where WeakMap is available" do
      skip "requires MRI Ruby >= 3.4" unless RUBY_ENGINE == "ruby" &&
        (RUBY_VERSION.split(".").map(&:to_i) <=> [3, 4]) >= 0
      skip "ObjectSpace::WeakMap unavailable" unless defined?(ObjectSpace::WeakMap)

      expect(Moxml::Context::WEAK_WRAPPERS).to be(true)
    end
  end

  describe "#release" do
    it "forgets the registry's wrappers while they keep answering" do
      doc = context.parse("<root><a/></root>")
      node = doc.xpath("//a").first
      native = Object.new
      token = Object.new
      context.register_wrapper(native, token)
      expect(context.wrapper_for(native)).to equal(token)

      expect(context.release).to equal(context)

      expect(context.wrapper_for(native)).to be_nil
      expect(node.name).to eq("a")
      expect(node.xpath("..").first.name).to eq("root")
      expect(node.document.to_xml).to include("<a>")
    end
  end

  describe "#for_document" do
    it "shares the configuration and the entity registry under a registry of its own" do
      scoped = context.for_document

      expect(scoped).not_to equal(context)
      expect(scoped.config).to equal(context.config)
      expect(scoped.entity_registry).to equal(context.entity_registry)

      doc = scoped.parse("<root><a/></root>")
      expect(doc.context).to equal(scoped)
      expect(doc.xpath("//a").first.context).to equal(scoped)

      native = Object.new
      scoped.register_wrapper(native, native)
      expect(scoped.wrapper_for(native)).to equal(native)
      expect(context.wrapper_for(native)).to be_nil
    end
  end

  # #648: on the strong-registry engines (CRuby < 3.4) a
  # registered wrapper pins its native, and the native its whole
  # document, for the context's lifetime until the context releases.
  # A scope that dies with its document lets go on either lane.
  describe "registry retention" do
    let(:payload_class) { Class.new { attr_accessor :native } }

    def live_payloads
      ObjectSpace.each_object(payload_class).count
    end

    def collect
      # Frames of our own over the dead ones that carried the pair: a
      # conservative stack scan must not resurrect them.
      scrub_stack
      GC.start(full_mark: true, immediate_sweep: true)
    end

    def collect_until_gone
      50.times do
        return if live_payloads.zero?

        collect
      end
    end

    def scrub_stack(depth = 256)
      return if depth.zero?

      scrub_stack(depth - 1)
    end

    before do
      skip "ObjectSpace not available on this engine" unless defined?(ObjectSpace.each_object)
    end

    it "lets a registered native go once the context releases it" do
      skip "requires a strong-registry engine" if Moxml::Context::WEAK_WRAPPERS

      # Registration and release run on a Fiber that terminates before
      # the example collects, so its dead stack slots cannot pin a
      # payload past the release (the #801 pattern below).
      Fiber.new do
        register_pair(context)
        collect
        expect(live_payloads).to eq(2)

        context.release
      end.resume
      collect_until_gone
      expect(live_payloads).to eq(0)
    end

    it "collects a document-scoped context's wrappers with the context" do
      register_scoped_pair { context.for_document }
      collect_until_gone

      expect(live_payloads).to eq(0)
    end

    # #822: the registry is the one thing a REUSED context cannot shed
    # — a caller that parses all process long hands one context around
    # and never calls #release. On the weak lane the entries die with
    # the wrappers the caller dropped, so nothing accumulates; on the
    # strong lane that is exactly the documented #648 trade (the
    # context pins until it releases), which is why the lane is the
    # assertion, not the count.
    it "sheds a dropped batch on a reused context without #release" do
      # The lane is the assertion: which flavor a runtime gets is a
      # version allowlist (a deployment fact, not a divergence), and
      # the strong lane's pinning is the documented #648 trade — the
      # sibling example above pins that lane's half.
      skip "requires a weak-registry engine (#648)" unless Moxml::Context::WEAK_WRAPPERS

      register_batch(context, 300)
      collect_until_gone

      expect(live_payloads).to eq(0)
    end

    private

    # Built in its own frame so no stale stack slot keeps the pair
    # alive past the return.
    def register_pair(target)
      native = payload_class.new
      wrapper = payload_class.new
      wrapper.native = native
      target.register_wrapper(native, wrapper)
      nil
    end

    # 300 pairs over ONE context: the parse-and-drop shape of #822,
    # where the strong registry grew a wrapper per native.
    def register_batch(target, count)
      count.times { register_pair(target) }
      nil
    end

    # The scope is minted — and the pair registered — on a Fiber that
    # terminates before the example collects (#801). In the example's own
    # frame the scoped context stayed marked on Ruby 4.1 linux x86_64 past
    # the 50-collection budget: no heap object referenced it, only the main
    # Fiber's stack and the machine context (a dead VM-stack slot of the
    # registration frame, which the collector still scans). A terminated
    # Fiber's stack is freed, so the assertion measures the object graph,
    # not the harness's own stack.
    def register_scoped_pair
      Fiber.new { register_pair(yield) }.resume
      nil
    end
  end
end
