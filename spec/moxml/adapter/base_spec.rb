# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::Adapter::Base do
  describe ".name" do
    it "returns adapter name" do
      expect(described_class.name).to include("Base")
    end
  end

  describe "interface methods" do
    it "defines parse method" do
      expect(described_class).to respond_to(:parse)
    end

    it "defines create_document method" do
      expect(described_class).to respond_to(:create_document)
    end

    it "defines serialize method" do
      # Base class doesn't implement serialize - each adapter does
      # This is tested in the individual adapter specs
      skip "Serialize is adapter-specific, not in Base"
    end
  end

  describe "children compatibility (issue #218, metanorma/metanorma#1828)" do
    before do
      Moxml::Adapter.load(:nokogiri)
      Moxml::Adapter.load(:leptris)
    end

    it "calls one-argument downstream overrides through both children reads" do
      legacy = Class.new(Moxml::Adapter::Nokogiri) do
        class << self
          # The override exists for its one-argument signature —
          # the pre-0.5.36 downstream shape.
          # rubocop:disable-next Lint/UselessMethodDefinition
          def children(node)
            super
          end
        end
      end
      node = Moxml.new(:nokogiri).parse(%(<r><e>x</e></r>)).root.native
      expect(legacy.children(node).length).to eq(1)
      expect(legacy.children_with_entity_bearing(node).length).to eq(1)
    end

    it "takes exactly one positional argument on the built-in adapters" do
      [Moxml::Adapter::Nokogiri, Moxml::Adapter::Leptris].each do |adapter|
        expect(adapter.method(:children).arity).to eq(1)
        expect(adapter.method(:children_with_entity_bearing).arity).to eq(1)
      end
    end

    it "keeps a one-argument #children monkeypatch working when applied late" do
      # metanorma-document 0.2.9 redefines Moxml::Adapter::Nokogiri.children
      # with one argument after moxml has already served children reads:
      # the old per-class signature cache went stale and the model then
      # passed a keyword to the one-argument override.
      adapter = Moxml::Adapter::Nokogiri
      context = Moxml.new(:nokogiri)
      expect(context.parse(%(<r><e>x</e></r>)).root.children.length).to eq(1)
      adapter.singleton_class.class_eval do
        alias_method :__spec_children_backup, :children
        define_method(:children) { |node| node.children.to_a }
      end
      begin
        fresh = context.parse(%(<r><e>x</e></r>))
        expect(fresh.root.children.length).to eq(1)
      ensure
        adapter.singleton_class.class_eval do
          alias_method :children, :__spec_children_backup
          remove_method :__spec_children_backup
        end
      end
    end
  end
end
