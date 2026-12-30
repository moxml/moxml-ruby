# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XSLT 2.0 serialization and xsl:result-document" do
  it "writes an XML declaration by default and honours omit-xml-declaration" do
    xsl = stylesheet(<<~XSL)
      <xsl:output method="xml" omit-xml-declaration="yes" encoding="UTF-8"/>
      <xsl:template match="/"><out/></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to eq("<out/>")
  end

  it "includes version, encoding and standalone in the XML declaration" do
    xsl = stylesheet(<<~XSL)
      <xsl:output version="1.0" encoding="UTF-8" standalone="yes"/>
      <xsl:template match="/"><out/></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>"))
      .to eq(%(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<out/>))
  end

  it "indents block content when indent=yes" do
    xsl = stylesheet(<<~XSL)
      <xsl:output indent="yes" omit-xml-declaration="yes"/>
      <xsl:template match="/"><out><a><b/></a><c>text</c></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>"))
      .to eq("<out>\n  <a><b/></a>\n  <c>text</c>\n</out>")
  end

  it "does not indent mixed content" do
    xsl = stylesheet(<<~XSL)
      <xsl:output indent="yes" omit-xml-declaration="yes"/>
      <xsl:template match="/"><out>pre<b/>post</out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to eq("<out>pre<b/>post</out>")
  end

  it "wraps text in cdata sections for cdata-section-elements" do
    xsl = stylesheet(<<~XSL)
      <xsl:output method="xml" omit-xml-declaration="yes" cdata-section-elements="script"/>
      <xsl:template match="/"><out><script>&lt;x&gt; &amp; ]]]&gt;</script><p>&lt;y&gt;</p></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r/>")
    expect(output).to include("<script><![CDATA[<x> & ]]]]]><![CDATA[>]]></script>")
    expect(output).to include("<p>&lt;y&gt;</p>")
  end

  it "matches cdata-section-elements by namespace-expanded name" do
    xsl = stylesheet(<<~XSL, extra_ns: %( xmlns:s="urn:s"))
      <xsl:output method="xml" omit-xml-declaration="yes" cdata-section-elements="s:script script"/>
      <xsl:template match="/"><out xmlns:s="urn:s"><s:script>&lt;a&gt;</s:script><script>&lt;b&gt;</script></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r/>")
    expect(output).to include("<s:script><![CDATA[<a>]]></s:script>")
    expect(output).to include("<script><![CDATA[<b>]]></script>")
  end

  it "encodes output and escapes characters outside the target encoding" do
    xsl = stylesheet(<<~XSL)
      <xsl:output encoding="ISO-8859-1"/>
      <xsl:template match="/"><out>é漢</out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r/>")
    expect(output.encoding).to eq(Encoding::ISO_8859_1)
    expect(output.bytes).to include(0xE9)
    expect(output).to include("&#x6F22;")
  end

  it "serializes text and html output methods" do
    text_xsl = stylesheet(<<~XSL)
      <xsl:output method="text"/>
      <xsl:template match="/"><xsl:value-of select="//a"/>|<xsl:value-of select="//b"/></xsl:template>
    XSL
    expect(compile_and_apply(text_xsl, "<r><a>1</a><b>2</b></r>")).to eq("1|2")

    html_xsl = stylesheet(<<~XSL)
      <xsl:output method="html" doctype-system="about:legacy-compat"/>
      <xsl:template match="/"><html><head><script>if (a &lt; b) {}</script></head><body><br/><p>hi</p></body></html></xsl:template>
    XSL
    html = compile_and_apply(html_xsl, "<r/>")
    expect(html).to start_with(%(<!DOCTYPE html SYSTEM "about:legacy-compat">\n))
    expect(html).to include("<br>")
    expect(html).to include("<script>if (a < b) {}</script>")
    expect(html).to include("<p>hi</p>")
  end

  it "honours use-character-maps for XML output and ignores them for html" do
    xsl = stylesheet(<<~XSL)
      <xsl:character-map name="cm">
        <xsl:output-character character="é" string="&amp;#xE9;"/>
      </xsl:character-map>
      <xsl:output method="xml" use-character-maps="cm" omit-xml-declaration="yes"/>
      <xsl:template match="/"><out a="é">é</out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>"))
      .to eq(%(<out a="&#xE9;">&#xE9;</out>))

    html_xsl = stylesheet(<<~XSL)
      <xsl:character-map name="cm">
        <xsl:output-character character="é" string="X"/>
      </xsl:character-map>
      <xsl:output method="html" use-character-maps="cm"/>
      <xsl:template match="/"><p>é</p></xsl:template>
    XSL
    expect(compile_and_apply(html_xsl, "<r/>")).to include("<p>é</p>")
  end

  it "applies multiple character maps with later maps taking precedence" do
    xsl = stylesheet(<<~XSL)
      <xsl:character-map name="one">
        <xsl:output-character character="a" string="ONE"/>
      </xsl:character-map>
      <xsl:character-map name="two">
        <xsl:output-character character="a" string="TWO"/>
        <xsl:output-character character="b" string="B"/>
      </xsl:character-map>
      <xsl:output method="xml" omit-xml-declaration="yes" use-character-maps="one two"/>
      <xsl:template match="/"><out>ab</out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to eq("<out>TWOB</out>")
  end

  it "stores media-type and exposes output properties" do
    xsl = stylesheet(<<~XSL)
      <xsl:output method="html" media-type="text/html; charset=utf-8"/>
      <xsl:template match="/"><p/></xsl:template>
    XSL
    compiled = Moxml::XSLT.compile(xsl).native
    expect(compiled.output_properties("").method).to eq("html")
    expect(compiled.output_properties("")[:media_type]).to eq("text/html; charset=utf-8")
  end

  it "writes secondary result documents with xsl:result-document and format properties" do
    xsl = stylesheet(<<~XSL)
      <xsl:output name="sub" method="xml" omit-xml-declaration="yes" indent="yes"/>
      <xsl:template match="/">
        <out>
          <xsl:result-document href="sub.xml" format="sub"><a><b/></a></xsl:result-document>
        </out>
      </xsl:template>
    XSL
    documents = {}
    output = Moxml::XSLT.compile(xsl).apply_to_string(Moxml.new.parse("<r/>"),
                                                      documents: documents)
    expect(strip_declaration(output)).to eq("<out/>")
    expect(documents["sub.xml"]).to eq("<a>\n  <b/>\n</a>")
  end

  it "supports text and AVT href on xsl:result-document" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <out><xsl:for-each select="//i"><xsl:result-document href="{@n}.txt" method="text"><xsl:value-of select="."/></xsl:result-document></xsl:for-each></out>
      </xsl:template>
    XSL
    documents = {}
    Moxml::XSLT.compile(xsl).apply_to_string(
      Moxml.new.parse(%(<r><i n="a">1</i><i n="b">2</i></r>)),
      documents: documents,
    )
    expect(documents).to eq("a.txt" => "1", "b.txt" => "2")
  end
end
