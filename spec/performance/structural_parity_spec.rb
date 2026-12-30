# frozen_string_literal: true

require "spec_helper"
require "support/allocation_helper"

# Structural parity gates (moxml-ruby#921).
#
# The structural rows of the published scoreboard (cold walk, children
# recursion, build, xpath each) are now at parity with raw Nokogiri on
# the leptris lane. These gates lock the mechanisms that bought it:
# lazy identity rows (no per-node ivar table), the IdentityRowSet fast
# lane, the build fast path, and the per-context compiled XPath cache.
# Allocation counts are deterministic, so a regression that brings
# back per-node wrapper adoption, priming, or per-query cache churn
# fails here on every performance run.
RSpec.describe "Structural parity gates (moxml-ruby#921)", :performance do
  if ENV["RUN_PERFORMANCE"]
    let(:ctx) { Moxml.new(:leptris) }
    let(:xml) do
      parts = [%(<?xml version="1.0"?><catalog>)]
      300.times do |i|
        parts << %(<record id="r#{i}" kind="k#{i % 3}">)
        4.times do |j|
          parts << %(<field name="f#{j}" unit="u#{j}">value #{i}.#{j}</field>)
        end
        parts << %(</record>)
      end
      parts << %(</catalog>)
      parts.join
    end

    before do
      skip "leptris not installed" unless Moxml::Adapter.available?(:leptris)
      skip "requires the leptris native layer" unless
        Moxml::Adapter::Leptris::NATIVE_READ_LAYER
      # Materialize the lazy fixtures before the allocation windows:
      # building the catalog string inside one would count its
      # allocations as traversal cost.
      ctx
      xml
    end

    def walk_moxml(doc, read: true)
      walk = lambda do |node|
        node.children.each do |child|
          next unless child.is_a?(Moxml::Element)

          child.name if read
          child.text if read
          walk.call(child)
        end
      end
      walk.call(doc.root)
    end

    def build_moxml(context)
      doc = context.create_document
      root = doc.add_element("catalog")
      300.times do |i|
        record = root.add_element("record", "id" => "r#{i}",
                                            "kind" => "k#{i % 3}")
        4.times do |j|
          field = record.add_element("field", "name" => "f#{j}",
                                              "unit" => "u#{j}")
          field.content = "value #{i}.#{j}"
        end
      end
      doc
    end

    it "keeps the cold walk within the lazy-identity allocation budget" do
      allocs = AllocationHelper.count_allocations do
        walk_moxml(ctx.parse(xml))
      end
      expect(allocs).to be <= 9_000,
                        "cold walk allocated #{allocs} objects (budget 9000)"
    end

    it "keeps children recursion within the identity-row budget" do
      allocs = AllocationHelper.count_allocations do
        doc = ctx.parse(xml)
        walk = lambda do |node|
          node.children.each do |child|
            next unless child.is_a?(Moxml::Element)

            child.name
            walk.call(child)
          end
        end
        walk.call(doc.root)
      end
      expect(allocs).to be <= 7_500,
                        "children recursion allocated #{allocs} objects (budget 7500)"
    end

    it "keeps the build fast path within the allocation budget" do
      allocs = AllocationHelper.count_allocations do
        build_moxml(ctx)
      end
      expect(allocs).to be <= 14_000,
                        "build allocated #{allocs} objects (budget 14000)"
    end

    it "reuses the per-context XPath cache across repeated queries" do
      doc = ctx.parse(xml)
      exec = -> { doc.xpath("//field").each(&:name) }
      exec.call

      warm = AllocationHelper.count_allocations { exec.call }
      detail = "warm xpath each allocated #{warm} objects (budget 250)"
      expect(warm).to be <= 250, detail

      repeated = AllocationHelper.count_allocations do
        100.times { exec.call }
      end
      detail = "100 cached queries allocated #{repeated} objects (budget 3000)"
      expect(repeated).to be <= 3_000, detail
      expect(ctx.xpath_cache.entries).to have_key("//field")
    end

    it "keeps Builder#build within the markup-face allocation budget" do
      allocs = AllocationHelper.count_allocations do
        ctx.build do
          catalog do
            300.times do |i|
              record(id: "r#{i}", kind: "k#{i % 3}") do
                4.times do |j|
                  field(name: "f#{j}", unit: "u#{j}") do
                    text "value #{i}.#{j}"
                  end
                end
              end
            end
          end
        end
      end
      expect(allocs).to be <= 22_000,
                        "Builder#build allocated #{allocs} objects (budget 22000)"
    end

    it "keeps a warm children access allocation-free apart from the set" do
      doc = ctx.parse(xml)
      root = doc.root
      root.children.to_a

      allocs = AllocationHelper.count_allocations { root.children.to_a }
      expect(allocs).to be <= 5,
                        "warm children to_a allocated #{allocs} objects (budget 5)"
    end
  else
    it "skips structural parity gates unless RUN_PERFORMANCE is set" do
      skip "Structural gates run only with RUN_PERFORMANCE=1 (rake spec:performance)"
    end
  end
end
