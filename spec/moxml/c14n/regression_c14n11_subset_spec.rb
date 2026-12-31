# frozen_string_literal: true

require "spec_helper"

RSpec.describe "C14N subset and XPath regression fixes" do
  let(:context) { Moxml.new(:leptris) }

  it "keeps namespace owners and resolves id() unions in the reference XPath engine" do
    doc = context.parse(
      %(<doc xmlns="urn:d"><e1/></doc>),
    )

    namespaces = doc.xpath("//namespace::*").to_a
    expect(namespaces).not_to be_empty
    expect(namespaces.filter_map(&:parent).map(&:name)).to include("doc")

    doc_with_id = context.parse(%(<doc id="E3"><e1/></doc>))
    expect(doc_with_id.xpath(%(count(id("E3")|ancestor-or-self::node()))))
      .to eq(2.0)
  end

  it "walks documents carrying a DOCTYPE without raising" do
    doc = context.parse("<!DOCTYPE r><r><a/></r>")

    count = 0
    doc.each_node { |_node| count += 1 }
    expect(count).to be_positive
  end

  it "selects a subset after a prolog comment and matches C14N 1.1 xml:base fixup" do
    xml = <<~XML
      <?xml version="1.0"?>
      <!-- prolog -->
      <a xml:base="foo/bar">
        <b xml:base="..">
          <c xml:base="..">
            <d xml:base="x"/>
          </c>
        </b>
      </a>
    XML
    doc = context.parse(xml)
    matched = doc.xpath("(//. | //@* | //namespace::*)[self::a or self::d]").to_a
    canonical = Moxml::C14n.canonicalize_subset(
      doc, nil, nodes: matched, algorithm: :inclusive11
    )

    expect(canonical).to include(%(<a xml:base="foo/bar">))
    expect(canonical).to include(%(<d xml:base="../../x">))
  end

  it "renders exclusive default namespace undeclarations after the default namespace axis node" do
    doc = context.parse(
      %(<doc><e1 xmlns="urn:e"><e2 xmlns=""/></e1></doc>),
    )
    matched = doc.xpath("(//. | //@* | //namespace::*)[ancestor-or-self::doc or ancestor-or-self::e2]").to_a
    canonical = Moxml::C14n.canonicalize_subset(
      doc, nil, nodes: matched, algorithm: :exclusive10
    )

    expect(canonical).to include(%(<e2 xmlns=""></e2>))
  end
end
