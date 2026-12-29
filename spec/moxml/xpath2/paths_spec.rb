# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 paths and node tests" do
  let(:xml) do
    '<r xmlns:p="urn:p" xml:lang="en"><a id="1" n="10">x</a>' \
      '<a id="2" n="20">y</a><!--note--><?pi data?>' \
      '<p:b p:k="v">z</p:b><c><d/></c></r>'
  end
  let(:doc) { Moxml.new.parse(xml) }

  def ev(expression, namespaces = {})
    Moxml::XPath2.evaluate(doc, expression, namespaces)
  end

  def seq(expression, namespaces = {})
    Moxml::XPath2.evaluate_sequence(doc, expression, namespaces)
  end

  describe "axes and abbreviated syntax" do
    it "evaluates child, descendant and descendant-or-self" do
      expect(seq("/r/a").map(&:name)).to eq(%w[a a])
      expect(seq("//a").length).to eq(2)
      expect(seq("//d").length).to eq(1)
      expect(seq("/r/descendant-or-self::*").map(&:name)).to eq(%w[r a a b c d])
      expect(seq("//a[1]/self::a").map(&:name)).to eq(["a"])
    end

    it "evaluates parent and ancestor axes in reverse order" do
      expect(seq("//d/ancestor::*").map(&:name)).to eq(%w[r c])
      expect(seq("//d/ancestor::*[1]").map(&:name)).to eq(["c"])
      expect(seq("//d/ancestor::*[last()]").map(&:name)).to eq(["r"])
      expect(seq("//a[1]/parent::r").map(&:name)).to eq(["r"])
      expect(seq("//a[1]/..").map(&:name)).to eq(["r"])
    end

    it "evaluates sibling axes" do
      expect(seq("//a[1]/following-sibling::a").map { |n| n["id"] }).to eq(["2"])
      expect(seq("//a[2]/preceding-sibling::a").map { |n| n["id"] }).to eq(["1"])
      expect(seq("//a[1]/preceding-sibling::a")).to eq([])
    end

    it "evaluates following and preceding axes" do
      names = seq("//a[1]/following::*").map(&:name)
      expect(names).to include("a", "b", "c", "d")
      expect(seq("//d/preceding::*").map(&:name)).to eq(%w[a a b])
    end

    it "selects attributes with @ and attribute::" do
      expect(seq("//a/@id").map(&:value)).to eq(%w[1 2])
      expect(seq("//a/attribute::n").map(&:value)).to eq(%w[10 20])
      expect(seq("//a[1]/@id").map(&:value)).to eq(["1"])
      expect(seq("//@*").length).to eq(6)
    end

    it "evaluates the namespace axis" do
      namespaces = seq("//p:b/namespace::*")
      expect(namespaces.map(&:uri)).to include("urn:p")
      expect(seq("//p:b/namespace::p").map(&:uri)).to eq(["urn:p"])
    end

    it "returns the document for the root expression" do
      expect(ev("/")).to be_a(Moxml::Document)
      expect(ev("//d/root()")).to be_a(Moxml::Document)
    end

    it "rejects a path step over atomic values" do
      expect { ev("//a/string()/x") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0019/)
    end
  end

  describe "node tests" do
    it "matches node kinds" do
      expect(seq("//text()").length).to eq(3)
      expect(seq("//comment()").length).to eq(1)
      expect(seq("//processing-instruction()").length).to eq(1)
      expect(seq("//processing-instruction('pi')").length).to eq(1)
      expect(seq("//processing-instruction('other')")).to eq([])
      expect(seq("//node()").length).to be > 5
      expect(seq("//element()").map(&:name)).to include("a", "b", "c", "d")
      expect(seq("//attribute::attribute()").length).to eq(6)
    end

    it "matches document-node()" do
      expect(ev("/self::document-node()")).to be_a(Moxml::Document)
      expect(seq("/self::document-node(element(r))")).to eq([doc])
      expect(ev("/ instance of document-node()")).to be(true)
    end

    it "matches element() and attribute() name tests" do
      expect(seq("//element(a)").length).to eq(2)
      expect(seq("//a/attribute::id").length).to eq(2)
      expect(seq("//*[self::element(a)]").length).to eq(2)
      expect(seq("//a/@attribute()").length).to eq(4)
    end

    it "matches wildcards" do
      expect(seq("//*").map(&:name)).to eq(%w[r a a b c d])
      expect(seq("//p:*", { "p" => "urn:p" }).map(&:name)).to eq(["b"])
      expect(seq("//*:b").map(&:name)).to eq(["b"])
      expect(seq("//@*:k").map(&:value)).to eq(["v"])
      expect(seq("//*:a").length).to eq(2)
    end

    it "resolves namespace prefixes against the binding map" do
      expect(seq("//p:b", { "p" => "urn:p" }).length).to eq(1)
      expect(seq("//p:b", { p: "urn:p" }).length).to eq(1)
      expect(seq("//p:b", { "p" => "urn:other" })).to eq([])
      expect(seq("//p:b/@p:k", { "p" => "urn:p" }).map(&:value)).to eq(["v"])
    end

    it "matches unprefixed names against no-namespace nodes only" do
      ns_doc = Moxml.new.parse('<r xmlns="urn:a"><plain/><child/></r>')
      expect(Moxml::XPath2.evaluate_sequence(ns_doc, "//plain")).to eq([])
      expect(Moxml::XPath2.evaluate_sequence(ns_doc, "//r")).to eq([])
      expect(
        Moxml::XPath2.evaluate_sequence(ns_doc, "//x:plain", { "x" => "urn:a" }).length,
      ).to eq(1)
      expect(Moxml::XPath2.evaluate_sequence(ns_doc, "//*").length).to eq(3)
    end

    it "keeps the xmlns: default-namespace idiom" do
      ns_doc = Moxml.new.parse('<r xmlns="urn:a"><child/></r>')
      expect(Moxml::XPath2.evaluate_sequence(ns_doc, "//xmlns:child").length).to eq(1)
      expect(
        Moxml::XPath2.evaluate_sequence(ns_doc, "//xmlns:child", { "xmlns" => "urn:b" }),
      ).to eq([])
    end
  end

  describe "predicates and position" do
    it "filters with boolean predicates" do
      expect(seq("//a[@n = 20]").map { |n| n["id"] }).to eq(["2"])
      expect(seq("//a[@n > 15]/@id").map(&:value)).to eq(["2"])
      expect(seq("//a[starts-with(string(.), 'x')]/@id").map(&:value)).to eq(["1"])
    end

    it "uses position and last in axis order" do
      expect(seq("//a[1]/@id").map(&:value)).to eq(["1"])
      expect(seq("//a[last()]/@id").map(&:value)).to eq(["2"])
      expect(seq("//a[position() = 2]/@id").map(&:value)).to eq(["2"])
      expect(seq("//a[2]/preceding-sibling::a[1]/@id").map(&:value)).to eq(["1"])
    end

    it "evaluates predicates that return node sequences existentially" do
      expect(seq("//a[(@id, @n)]").length).to eq(2)
      expect(seq("//a[count((@id, @n)) = 2]").length).to eq(2)
    end

    it "supports numeric predicates on filter expressions" do
      expect(seq("(//a)[1]/@id").map(&:value)).to eq(["1"])
      expect(seq("(//a)[2]/@id").map(&:value)).to eq(["2"])
      expect(seq("(//a)[position() = last()]/@id").map(&:value)).to eq(["2"])
      expect(seq("(//a)[3]")).to eq([])
    end

    it "orders path results in document order" do
      ids = seq("//a[1] | //a[2]").map { |n| n["id"] }
      expect(ids).to eq(%w[1 2])
      union = seq("(//a[2], //a[1])")
      expect(union.map { |n| n["id"] }).to eq(%w[2 1])
      expect(seq("(//a[2], //a[1])[1]/@id").map(&:value)).to eq(["2"])
    end
  end

  describe "sequence-valued path steps" do
    it "evaluates a sequence expression as the final step" do
      expect(seq("//a/(@id, @n)").map(&:value)).to eq(%w[1 10 2 20])
      expect(seq("//a/(string(.), string-length(.))"))
        .to eq(["x", 1, "y", 1])
    end

    it "rejects mixing nodes and atomics in the final step" do
      expect { ev("//a/(@id, string(.))") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0018/)
    end
  end

  describe "set operators" do
    it "unions, intersects and excepts node sequences" do
      expect(seq("//a | //c").map(&:name)).to eq(%w[a a c])
      expect(seq("//a union //c").map(&:name)).to eq(%w[a a c])
      expect(seq("//a intersect //a[2]/@id/..").map { |n| n["id"] }).to eq(["2"])
      expect(seq("//a except //a[1]").map { |n| n["id"] }).to eq(["2"])
    end

    it "deduplicates union results" do
      expect(seq("//a | //a").length).to eq(2)
      expect(seq("//a union //a[1]").length).to eq(2)
    end

    it "requires node sequences" do
      expect { ev("1 | 2") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end
  end

  describe "operator precedence with paths" do
    it "applies predicates to the step" do
      expect(seq("//a[@id = '1' or @id = '2']").length).to eq(2)
      expect(seq("//a[@id = '1' and @n = 10]/@id").map(&:value)).to eq(["1"])
    end

    it "parenthesized filters run in document order" do
      expect(seq("(//a)[1]/@id").map(&:value)).to eq(["1"])
    end
  end
end
