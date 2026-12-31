# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::XPath::ContextCache do
  let(:cache) { described_class.new }

  describe "#fetch" do
    it "caches the block result per expression" do
      calls = 0
      built = [nil, true, false, false].freeze
      first = cache.fetch("//item") do
        calls += 1
        built
      end
      second = cache.fetch("//item") { raise "must not rebuild" }

      expect(first).to equal(built)
      expect(second).to equal(built)
      expect(calls).to eq(1)
      expect(cache.size).to eq(1)
    end

    it "keeps distinct expressions in separate entries" do
      one = cache.fetch("//a") { [1] }
      two = cache.fetch("//b") { [2] }

      expect(cache.size).to eq(2)
      expect(cache.fetch("//a") { raise "must not rebuild" }).to equal(one)
      expect(cache.fetch("//b") { raise "must not rebuild" }).to equal(two)
      expect(one).not_to equal(two)
    end

    it "clears every entry" do
      cache.fetch("//a") { [1] }
      cache.clear

      expect(cache.size).to eq(0)
      rebuilt = cache.fetch("//a") { [2] }
      expect(rebuilt).to eq([2])
    end

    it "bounds the entry count by evicting the oldest entry, not clearing" do
      stub_const("#{described_class}::MAX_ENTRIES", 3)
      cache.fetch("//e0") { [0] }
      cache.fetch("//e1") { [1] }
      cache.fetch("//e2") { [2] }
      cache.fetch("//e3") { [3] }

      expect(cache.size).to eq(3)
      expect(cache.fetch("//e3") { raise "must not rebuild" }).to eq([3])
      expect(cache.fetch("//e2") { raise "must not rebuild" }).to eq([2])
      expect(cache.fetch("//e1") { raise "must not rebuild" }).to eq([1])
      expect(cache.fetch("//e0") { [40] }).to eq([40])
    end

    it "answers one consistent entry under concurrent misses" do
      threads = Array.new(8) do
        Thread.new do
          cache.fetch("//shared") { [Thread.current.object_id] }
        end
      end
      entries = threads.map(&:value)

      expect(entries.uniq.length).to eq(1)
      expect(cache.size).to eq(1)
    end
  end

  describe "#ns_set_for" do
    it "reuses the pointer for an equal binding value" do
      skip "requires the leptris binding" unless
        Moxml::Adapter.available?(:leptris)

      first = cache.ns_set_for({ "m" => "urn:m" })
      second = cache.ns_set_for({ "m" => "urn:m" })
      other = cache.ns_set_for({ "m" => "urn:other" })

      expect(second).to equal(first)
      expect(other).not_to equal(first)
    end
  end
end
