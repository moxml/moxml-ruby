# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Moxml::XSLT.compile (XSLT 2.0/3.0 Ruby lane)" do
  let(:count_sheet) do
    stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="count(//i)"/></out></xsl:template>
    XSL
  end
  let(:doc) { Moxml.new.parse("<r><i>1</i><i>2</i></r>") }

  it "compiles and applies to a document" do
    sheet = Moxml::XSLT.compile(count_sheet)
    expect(sheet.ruby_lane?).to be(true)
    expect(sheet.apply(doc).root.name).to eq("out")
    expect(sheet.apply(doc).root.text).to eq("2")
  end

  it "returns serialized output through apply_to_string" do
    output = Moxml::XSLT.compile(count_sheet).apply_to_string(doc)
    expect(strip_declaration(output)).to eq("<out>2</out>")
  end

  it "reuses a compiled stylesheet across documents" do
    sheet = Moxml::XSLT.compile(count_sheet)
    one = Moxml.new.parse("<r><i/></r>")
    three = Moxml.new.parse("<r><i/><i/><i/></r>")
    expect(sheet.apply_to_string(one)).to include("<out>1</out>")
    expect(sheet.apply_to_string(three)).to include("<out>3</out>")
  end

  it "threads top-level stylesheet parameters" do
    xsl = stylesheet(<<~XSL)
      <xsl:param name="n" select="'0'"/>
      <xsl:template match="/"><out><xsl:value-of select="$n"/></out></xsl:template>
    XSL
    output = Moxml::XSLT.compile(xsl).apply_to_string(doc, params: { "n" => "7" })
    expect(output).to include("<out>7</out>")
  end

  it "coerces externally supplied parameters to the declared type" do
    xsl = stylesheet(<<~XSL)
      <xsl:param name="n" as="xs:integer" select="0"/>
      <xsl:template match="/"><out><xsl:value-of select="$n * 2"/></out></xsl:template>
    XSL
    output = Moxml::XSLT.compile(xsl).apply_to_string(doc, params: { "n" => "21" })
    expect(output).to include("<out>42</out>")
  end

  it "raises XsltError for a non-stylesheet root element" do
    expect { Moxml::XSLT.compile("<not-a-stylesheet/>") }
      .to raise_error(Moxml::XsltError, /not xsl:stylesheet/)
  end

  it "raises XsltError for an invalid XPath expression" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><xsl:value-of select="1 +"/></xsl:template>
    XSL
    expect { Moxml::XSLT.compile(xsl) }
      .to raise_error(Moxml::XsltError, /invalid XPath/)
  end

  it "raises XsltError for an unknown XSLT instruction" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><xsl:bogus/></xsl:template>
    XSL
    expect { Moxml::XSLT.compile(xsl) }.to raise_error(Moxml::XsltError, /bogus/)
  end

  it "raises XsltError on apply_to for non-XML output" do
    xsl = stylesheet(<<~XSL)
      <xsl:output method="text"/>
      <xsl:template match="/">plain text</xsl:template>
    XSL
    sheet = Moxml::XSLT.compile(xsl)
    expect { sheet.apply(doc) }.to raise_error(Moxml::XsltError, /text/)
    expect(sheet.apply_to_string(doc)).to eq("plain text")
  end

  it "collects xsl:result-document output into the documents hash" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <out/><xsl:result-document href="part.xml" omit-xml-declaration="yes"><p/></xsl:result-document>
      </xsl:template>
    XSL
    documents = {}
    output = Moxml::XSLT.compile(xsl).apply_to_string(doc, documents: documents)
    expect(strip_declaration(output)).to eq("<out/>")
    expect(documents).to eq("part.xml" => "<p/>")
  end

  it "runs the Ruby lane for XSLT 3.0 stylesheets and 3.0 XPath" do
    xsl = stylesheet(<<~XSL, version: "3.0")
      <xsl:template match="/"><out><xsl:value-of select="(//i) ! (string-length(.) * 10)" separator=","/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><i>a</i><i>bb</i></r>")).to include("<out>10,20</out>")
  end

  context "when dispatched through Context#xslt" do
    it "routes 2.0 stylesheets to the Ruby lane on adapters without an engine" do
      ctx = Moxml.new(:rexml)
      sheet = ctx.xslt(stylesheet(<<~XSL))
        <xsl:template match="/"><out>2.0</out></xsl:template>
      XSL
      expect(sheet.ruby_lane?).to be(true)
      expect(sheet.apply_to_string(ctx.parse("<r/>"))).to include("<out>2.0</out>")
    end

    it "keeps XSLT 1.0 stylesheets on the native engine where present" do
      ctx = Moxml.new(:nokogiri)
      sheet = ctx.xslt(<<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:template match="/"><out><xsl:value-of select="count(//i)"/></out></xsl:template>
        </xsl:stylesheet>
      XSL
      expect(sheet.ruby_lane?).to be(false)
      expect(sheet.apply_to_string(ctx.parse("<r><i/><i/></r>"))).to include("<out>2</out>")
    end

    it "still raises NotImplementedError for XSLT 1.0 on an adapter without an engine" do
      ctx = Moxml.new(:rexml)
      xsl = <<~XSL
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:template match="/"><out/></xsl:template>
        </xsl:stylesheet>
      XSL
      expect { ctx.xslt(xsl) }.to raise_error(Moxml::NotImplementedError)
    end
  end

  it "produces the same output across adapters" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="sum(//i)"/></out></xsl:template>
    XSL
    outputs = %i[rexml nokogiri].map do |adapter|
      Moxml::XSLT.compile(xsl, context: Moxml.new(adapter))
        .apply_to_string(Moxml.new(adapter).parse("<r><i>1</i><i>2</i></r>"))
    end
    expect(outputs).to all(include("<out>3</out>"))
  end
end
