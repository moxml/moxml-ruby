# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 node and context functions" do
  let(:xml) do
    '<r xmlns="urn:def" xmlns:p="urn:p" xml:lang="en">' \
      '<a id="1">x</a><p:b p:k="v">y</p:b><c/><!--com--></r>'
  end
  let(:doc) { Moxml.new.parse(xml) }
  let(:ns) { { "d" => "urn:def", "p" => "urn:p" } }

  def ev(expression, namespaces = ns)
    Moxml::XPath2.evaluate(doc, expression, namespaces)
  end

  it "selects nodes with root()" do
    node = Moxml::XPath2.evaluate(doc, "//d:a", ns)
    expect(Moxml::XPath2.evaluate(node, "root()")).to be_a(Moxml::Document)
    expect(ev("root()")).to be_a(Moxml::Document)
  end

  it "answers QNames with name(), local-name() and namespace-uri()" do
    expect(ev("name(//d:a)")).to eq("a")
    expect(ev("name(//p:b)")).to eq("p:b")
    expect(ev("local-name(//p:b)")).to eq("b")
    expect(ev("namespace-uri(//p:b)")).to eq("urn:p")
    expect(ev("namespace-uri(//d:a)")).to eq("urn:def")
    expect(ev("name(//comment())")).to eq("")
    expect(ev("local-name(())")).to eq("")
  end

  it "answers node-name()" do
    qname = ev("node-name(//p:b)")
    expect(qname).to be_a(Moxml::XPath2::QName)
    expect(qname.prefix).to eq("p")
    expect(qname.local).to eq("b")
    expect(qname.uri).to eq("urn:p")
    expect(ev("node-name(//comment())")).to be_nil
  end

  it "answers base-uri() from the document base URI" do
    base_doc = Moxml.new.parse("<r/>", base_uri: "file:///tmp/a.xml")
    expect(Moxml::XPath2.evaluate(base_doc, "base-uri()")).to eq("file:///tmp/a.xml")
    expect(Moxml::XPath2.evaluate(base_doc, "base-uri(/)")).to eq("file:///tmp/a.xml")
    expect(ev("base-uri()")).to be_nil
  end

  it "tests xml:lang with lang()" do
    expect(ev('/d:r/lang("en")')).to be(true)
    expect(ev('/d:r/lang("EN")')).to be(true)
    expect(ev('/d:r/lang("fr")')).to be(false)
    expect(ev('/d:r/d:a/lang("en")')).to be(true)
    expect(ev('lang("en")')).to be(false)
  end

  it "reports position() and last() in predicates" do
    result = Moxml::XPath2.evaluate_sequence(
      doc, "(//d:a[position() = last()])", ns
    )
    expect(result.map { |n| n["id"] }).to eq(["1"])
  end

  it "evaluates attribute contexts" do
    attribute = Moxml::XPath2.evaluate(doc, "//p:b/@p:k", ns)
    expect(Moxml::XPath2.evaluate(attribute, "string(.)")).to eq("v")
    expect(Moxml::XPath2.evaluate(attribute, "name()")).to eq("p:k")
    expect(Moxml::XPath2.evaluate(attribute, "local-name()")).to eq("k")
    expect(Moxml::XPath2.evaluate(attribute, "namespace-uri()")).to eq("urn:p")
    expect(Moxml::XPath2.evaluate(attribute, "parent::*/local-name()")).to eq("b")
  end
end
