# frozen_string_literal: true

require "spec_helper"

# The native engine answers reverse axes in reverse document order
# (the model's path results are document-ordered), so reverse axes
# route expressions to the Ruby engine. Inside a predicate a reverse
# axis only feeds a boolean or positional test, which the native
# engine evaluates with XPath axis semantics — it cannot affect the
# result order. The gate used to route any expression containing a
# reverse axis anywhere to the Ruby engine; metanorma's collection
# compile runs `//xmlns:tag[@attr][not(ancestor-or-self::*[local-name()='svg'])]`
# and `.//permission[not(ancestor::permission)] | ...` over whole
# documents, which turned into minutes of Ruby-engine evaluation
# (moxml#893). Likewise the union guard compared the parent chain
# against the Document wrapper, which the binding's parentless root
# never reaches, routing every element-context union to the Ruby
# engine; it now compares against the root element.
RSpec.describe "leptris XPath gate: reverse axes inside predicates (moxml#893)" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:doc) do
    ctx.parse(<<~XML)
      <r xmlns="urn:root" xmlns:s="urn:svg" id="root">
        <a id="a1"><b id="b1"/></a>
        <a id="a2"><b id="b2"><s:svg id="svg1"><a id="inside"/></s:svg></b></a>
        <permission id="p1"><requirement id="r1"><permission id="p2"/></requirement></permission>
        <permission id="p3"/>
        <group id="g1"><item id="i1"/></group>
        <group id="g2"><item id="i2"/></group>
      </r>
    XML
  end
  let(:adapter) { ctx.config.adapter }
  let(:ns) { { "xmlns" => "urn:root" } }

  def ids(nodes)
    nodes.map { |n| [n.name, n["id"]] }
  end

  def ruby_ids(context_node, expression, namespaces)
    result = Moxml::XPath.evaluate(context_node, expression, namespaces)
    result = result.to_a if result.respond_to?(:to_a) && !result.is_a?(String)
    Array(result).map do |n|
      wrapper = n.is_a?(Moxml::Node) ? n : Moxml::Node.wrap(n, context_node.context)
      [wrapper.name, wrapper["id"]]
    end
  end

  describe "reverse axes inside predicates ride the native lane" do
    let(:expr) do
      "//xmlns:*[@id][not(ancestor-or-self::*[local-name()='svg'])]"
    end

    it "routes the metanorma suffix-cleanup expression natively" do
      expect(adapter.native_xpath(doc.native, expr, {})).not_to be_nil
    end

    it "matches the Ruby engine reference in document order" do
      native = ids(doc.xpath(expr))
      expect(native).to eq(ruby_ids(doc, expr, ns))
      expect(native.flatten).to include("a1", "b1", "a2", "b2")
      expect(native.map(&:last)).not_to include("svg1")
      expect(native.map(&:last)).not_to include("inside")
    end

    it "excludes svg descendants when svg carries the id" do
      svg_id = doc.xpath("//xmlns:a[@id='a2']//xmlns:b").first["id"]
      expect(svg_id).to eq("b2")
      excluded = doc.xpath("//xmlns:a[ancestor-or-self::*[local-name()='svg']]")
      expect(excluded.map { |n| n["id"] }).to include("inside")
    end

    it "routes element-context union with ancestor predicates natively" do
      union =
        ".//xmlns:permission[not(ancestor::xmlns:permission)] | " \
        ".//xmlns:requirement[not(ancestor::xmlns:permission)]"
      root = doc.root
      expect(adapter.native_xpath(root.native, union, {})).not_to be_nil
      expect(ids(root.xpath(union))).to eq(ruby_ids(root, union, ns))
      expect(ids(root.xpath(union))).to eq(
        [["permission", "p1"], ["permission", "p3"]],
      )
    end

    it "answers a predicate differential corpus identically" do
      corpus = [
        "//xmlns:a[ancestor::xmlns:b]",
        "//xmlns:a[not(ancestor-or-self::*[local-name()='svg'])]",
        "//xmlns:a[../xmlns:b]",
        "//xmlns:a[parent::xmlns:b]",
        "//xmlns:item[parent::xmlns:group[@id='g2']]",
        "//xmlns:a[preceding-sibling::xmlns:a]",
        "//xmlns:a[preceding::xmlns:b]",
        "//xmlns:group[following-sibling::xmlns:group]",
        "//xmlns:a[ancestor::xmlns:b][1]",
        "//xmlns:a[count(ancestor::*) = 3]",
        "//xmlns:*[last()]",
      ]
      corpus.each do |expression|
        expect(adapter.native_xpath(doc.native, expression, {}))
          .not_to be_nil, expression
        expect(ids(doc.xpath(expression)))
          .to eq(ruby_ids(doc, expression, ns)), expression
      end
    end
  end

  describe "union contexts" do
    it "routes an attached element-context union natively in document order" do
      root = doc.root
      union = ".//xmlns:item | .//xmlns:group"
      expect(adapter.native_xpath(root.native, union, {})).not_to be_nil
      expect(ids(root.xpath(union))).to eq(
        [["group", "g1"], ["item", "i1"], ["group", "g2"], ["item", "i2"]],
      )
    end

    it "keeps a detached subtree's union on the Ruby engine in document order" do
      detached_doc = ctx.parse(
        '<r><a id="a1"><x id="1"/><y id="2"/><x id="3"/></a>' \
        '<a id="a2"/></r>',
      )
      detached = detached_doc.root.elements.first
      detached.remove
      union = ".//x | .//y"
      expect(adapter.native_xpath(detached.native, union, {})).to be_nil
      expect(ids(detached.xpath(union))).to eq(
        [["x", "1"], ["y", "2"], ["x", "3"]],
      )
    end
  end

  describe "reverse axes in the result path keep the Ruby engine" do
    it "keeps top-level reverse axes on the Ruby lane" do
      a1 = doc.xpath("//xmlns:a[@id='a1']").first
      expect(adapter.native_xpath(a1.native, "ancestor::*", {})).to be_nil
      expect(adapter.native_xpath(a1.native, "preceding-sibling::*", {})).to be_nil
      expect(adapter.native_xpath(a1.native, "ancestor::* | ./xmlns:b", {})).to be_nil
      expect(adapter.native_xpath(doc.native, "//xmlns:a/ancestor::*", {})).to be_nil
    end

    it "keeps filter expressions on the Ruby lane" do
      expr = "(./ancestor-or-self::*/@id)[last()]"
      a2 = doc.xpath("//xmlns:a[@id='a2']").first
      expect(adapter.native_xpath(a2.native, expr, {})).to be_nil
      expect(a2.xpath(expr).map(&:value)).to eq(["a2"])
    end
  end

  describe "preceding-sibling positional predicates (reverse axis order)" do
    let(:reverse_doc) do
      ctx.parse(
        '<r><a id="a1" cross-align="true"/>' \
        '<a id="a2" cross-align="true"/><d/></r>',
      )
    end

    it "indexes positional predicates nearest-first through node.xpath" do
      d = reverse_doc.xpath("//d").first
      expect(d.xpath("preceding-sibling::*[1]").map { |n| n["id"] })
        .to eq(["a2"])
      expect(d.xpath("preceding-sibling::*[last()]").map { |n| n["id"] })
        .to eq(["a1"])
      expect(d.xpath("preceding-sibling::*[position() <= 2]")
        .map { |n| n["id"] }).to eq(["a1", "a2"])
      expect(
        d.xpath('preceding-sibling::*[@cross-align="true"][1]/@id')
          .map(&:value),
      ).to eq(["a2"])
    end
  end
end
