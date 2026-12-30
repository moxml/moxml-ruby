# frozen_string_literal: true

require "benchmark"
require "spec_helper"

# Nokogiri-parity fixes surfaced by the metanorma Moxml port
# (metanorma/metanorma#1913, moxml/moxml-ruby#754): stale native
# attribute cache after mutation, children= String namespace context
# and recovery parsing, remove_namespaces! native state, and absolute
# XPath anchored at the document root.
RSpec.describe "port parity: attribute cache, children=, namespaces, XPath" do
  let(:context) { Moxml.new(:leptris) }

  describe "attribute reads after mutation" do
    it "does not resurrect a deleted attribute through the native cache" do
      doc = context.parse('<r><name id="_abc">T</name></r>')
      x = doc.xpath("//name").first
      expect(x["id"]).to eq("_abc")

      x["original-id"] = x["id"]
      x.delete("id")

      expect(x["original-id"]).to eq("_abc")
      expect(x["id"]).to be_nil
    end
  end

  describe "children= with String" do
    it "parses prefixed markup in the element namespace scope" do
      doc = context.parse('<r xmlns="urn:x" xmlns:p="urn:p"><a/></r>')
      a = doc.root.at("./*")
      a.children = "<p:b><p:c/></p:b><d/>"

      expect(doc.to_xml.chomp).to eq(
        '<r xmlns="urn:x" xmlns:p="urn:p"><a><p:b><p:c></p:c></p:b>' \
        "<d></d></a></r>",
      )
      expect(a.at("./*").namespace&.href).to eq("urn:p")
      expect(a.at("./*").namespace&.prefix).to eq("p")
    end

    it "recovers unbalanced markup like Nokogiri" do
      doc = context.parse("<root/>")
      doc.root.children = "<ul><li><ul><li>y</li></ul></ul>"

      expect(doc.to_xml.chomp).to eq(
        "<root><ul><li><ul><li>y</li></ul></li></ul></root>",
      )
    end
  end

  describe "remove_namespaces!" do
    it "clears native namespace state for unprefixed native XPath" do
      doc = context.parse(
        '<r xmlns="urn:x" xmlns:p="urn:p"><p:a p:k="v"><b/></p:a></r>',
      )
      doc.remove_namespaces!

      expect(doc.to_xml.chomp).to eq('<r><a k="v"><b></b></a></r>')
      expect(doc.xpath("//a").map(&:name)).to eq(["a"])
      expect(doc.xpath("//b").size).to eq(1)
    end
  end

  describe "absolute XPath from an element context" do
    it "anchors // and / at the document root on the Ruby engine" do
      doc = context.parse(
        "<root xmlns=\"urn:x\" xmlns:p=\"urn:p\"><bib><a/></bib>" \
        "<other><p:b/></other></root>",
      )
      bib = doc.at("//xmlns:bib", "xmlns" => "urn:x")

      expect(bib.xpath("//xmlns:other/p:b", "xmlns" => "urn:x",
                                            "p" => "urn:p").map(&:name))
        .to eq(["b"])
      expect(bib.xpath("/xmlns:root/xmlns:other", "xmlns" => "urn:x")
        .map(&:name)).to eq(["other"])
    end

    it "keeps relative paths anchored at the element" do
      doc = context.parse(
        '<root xmlns="urn:x"><bib><a/></bib><other><b/></other></root>',
      )
      bib = doc.at("//xmlns:bib", "xmlns" => "urn:x")

      expect(bib.xpath(".//xmlns:a", "xmlns" => "urn:x").map(&:name))
        .to eq(["a"])
      expect(bib.xpath(".//xmlns:other", "xmlns" => "urn:x").size).to eq(0)
    end

    it "anchors absolute paths on the native engine too" do
      doc = context.parse("<root><bib><a/></bib><other><b/></other></root>")
      bib = doc.at("//bib")

      expect(bib.xpath("//b").map(&:name)).to eq(["b"])
    end
  end

  describe "fragment builder serialization" do
    it "self-closes empty elements with expand_empty: false" do
      builder = Moxml.fragment
      builder.build do |xml|
        xml.p { |p| p.br clear: "all" }
      end

      expect(builder.to_xml(expand_empty: false))
        .to eq('<p><br clear="all"/></p>')
    end
  end

  describe "element renames and the native element index" do
    it "sees renamed elements through the renamed path" do
      doc = context.parse("<r><example><figure/></example></r>")
      doc.xpath("//example/figure")

      doc.at("//example").name = "figure"

      expect(doc.xpath("//figure/figure").size).to eq(1)
    end
  end

  describe "parenthesized filter predicates on reverse axes" do
    it "applies filter positions in document order like Nokogiri" do
      doc = context.parse(
        '<r><clause id="1"><clause id="2"><clause id="3"><p>t</p>' \
        "</clause></clause></clause></r>",
      )
      para = doc.at("//p")

      expect(para.xpath("(./ancestor::clause)[last()]").map { |x| x["id"] })
        .to eq(["3"])
      expect(para.xpath("(./ancestor::clause)[1]").map { |x| x["id"] })
        .to eq(["1"])
      expect(para.xpath("./ancestor::clause[last()]").map { |x| x["id"] })
        .to eq(["1"])
    end
  end

  describe "detached element XPath context" do
    it "does not poison the document element index for later renames" do
      doc = context.parse("<r><a>1</a><a>2</a></r>")
      detached = doc.create_element("x")
      16.times { detached.xpath(".//zzz") }
      doc.xpath("//a").each { |n| n.name = "b" }

      expect(doc.xpath("//b").map(&:text)).to eq(["1", "2"])
    end
  end

  describe "attach-time namespace reconciliation" do
    it "reconciles node children assigned through children=" do
      doc = context.parse('<r xmlns="u"><a/></r>')
      other = context.parse('<semx xmlns="u">hi</semx>')
      doc.root.at("./*").children = [other.root]

      expect(doc.to_xml.chomp).to eq('<r xmlns="u"><a><semx>hi</semx></a></r>')
    end

    it "reconciles string children assigned through children=" do
      doc = context.parse('<r xmlns="u"><a/></r>')
      doc.root.at("./*").children = '<semx xmlns="u">hi</semx>'

      expect(doc.to_xml.chomp).to eq('<r xmlns="u"><a><semx>hi</semx></a></r>')
    end
  end

  describe "recover-mode libxml2 parity" do
    it "closes only the innermost element on a mismatched end tag" do
      doc = context.parse(
        "<r><classification><tag>target</target><value>ABC</value>" \
        "</classification></r>",
        strict: false,
      )

      expect(doc.to_xml.chomp).to eq(
        "<r><classification><tag>target</tag><value>ABC</value>" \
        "</classification></r>",
      )
    end

    it "keeps siblings after a nested mismatched end tag" do
      doc = context.parse("<r><a><b>x</r>", strict: false)

      expect(doc.root.to_xml).to eq("<r><a><b>x</b></a></r>")
    end

    it "preserves a bare ampersand in recover mode and rejects it in strict mode" do
      recover_doc = context.parse("<r>a & b</r>", strict: false)

      expect(recover_doc.root.text).to eq("a & b")
      expect { context.parse("<r>a & b</r>", strict: true) }
        .to raise_error(Moxml::ParseError, /expected entity name/)
    end

    it "refuses content after the root element in recover mode" do
      doc = context.parse("<r>x</r>trailing", strict: false)

      expect(doc.root).to be_nil
      expect(doc.parse_errors).not_to be_empty
      expect { context.parse("<r>x</r>trailing", strict: true) }
        .to raise_error(Moxml::ParseError)
    end
  end

  describe "parse preprocessing cost (#791)" do
    # Well-formed input never contains a bare `&`: the escaping pass
    # stays a single probe instead of walking the document (the walk
    # cost ~1s per 400KB of entity-bearing XML in the relaton crawls).
    # The strict lane validates well-formedness before this pass (#914),
    # so the probe is pinned on the recover lane.
    it "does not walk well-formed, entity-bearing input in recover mode" do
      record = '<record id="%d"><name>Alpha &amp; Beta</name>' \
               "<note>see &lt;http://example.org/x&gt;</note></record>"
      xml = +"<registry>"
      2000.times { |i| xml << format(record, i) }
      xml << "</registry>"
      context.parse(xml, strict: false)

      allocations = AllocationHelper.count_allocations do
        context.parse(xml, strict: false)
      end

      expect(allocations).to be < 2_000
    end

    # Input with a bare `&` does run the walk; on multibyte text every
    # character index is O(n) in MRI, which made it quadratic (#806):
    # 0.5MB took 39s and a 4.9MB ISO document 166 CPU-minutes.
    it "stays linear on multibyte input that carries a bare ampersand" do
      record = "<record><name>Café — résumé 日本語</name><note>a &amp; b</note></record>"
      xml = +"<registry><introduction>A & B</introduction>"
      xml << record while xml.bytesize < 1_000_000
      xml << "</registry>"

      doc = nil
      seconds = Benchmark.realtime { doc = context.parse(xml, strict: false) }

      expect(doc.root.at("./*").text).to eq("A & B")
      # ~0.17s measured; the bound leaves ~30x headroom on slow runners.
      # The FFI-only lane parses without the native bundle: a wider bound
      # (the quadratic bug this pins measured 39s for 0.5MB).
      bound = Moxml::Adapter::Leptris::NATIVE_READ_LAYER ? 5 : 20
      expect(seconds).to be < bound
    end
  end
end
