# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XSLT 2.0 functions, keys and document loading" do
  it "defines and calls typed xsl:function values" do
    xsl = stylesheet(<<~XSL, extra_ns: %( xmlns:my="urn:my"))
      <xsl:function name="my:double" as="xs:integer">
        <xsl:param name="n" as="xs:integer"/>
        <xsl:sequence select="$n * 2"/>
      </xsl:function>
      <xsl:template match="/"><out><xsl:value-of select="my:double(21)"/></out></xsl:template>
    XSL
    output = strip_declaration(compile_and_apply(xsl, "<r/>"))
    expect(output).to match(%r{<out[^>]*>42</out>})
  end

  it "supports recursive xsl:function calls" do
    xsl = stylesheet(<<~XSL, extra_ns: %( xmlns:my="urn:my"))
      <xsl:function name="my:fact" as="xs:integer">
        <xsl:param name="n" as="xs:integer"/>
        <xsl:choose>
          <xsl:when test="$n &lt;= 1"><xsl:sequence select="1"/></xsl:when>
          <xsl:otherwise><xsl:sequence select="$n * my:fact($n - 1)"/></xsl:otherwise>
        </xsl:choose>
      </xsl:function>
      <xsl:template match="/"><out><xsl:value-of select="my:fact(5)"/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to match(/<out[^>]*>120<\/out>/)
  end

  it "returns constructed elements from xsl:function bodies" do
    xsl = stylesheet(<<~XSL, extra_ns: %( xmlns:my="urn:my"))
      <xsl:function name="my:box">
        <xsl:param name="x"/>
        <box><xsl:value-of select="$x"/></box>
      </xsl:function>
      <xsl:template match="/"><out><xsl:copy-of select="my:box('hi')"/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<box>hi</box>")
  end

  it "raises XsltError when a user function argument does not match its declared type" do
    xsl = stylesheet(<<~XSL, extra_ns: %( xmlns:my="urn:my"))
      <xsl:function name="my:double" as="xs:integer">
        <xsl:param name="n" as="xs:integer"/>
        <xsl:sequence select="$n * 2"/>
      </xsl:function>
      <xsl:template match="/"><out><xsl:value-of select="my:double('not a number')"/></out></xsl:template>
    XSL
    expect { compile_and_apply(xsl, "<r/>") }.to raise_error(Moxml::XsltError)
  end

  it "looks up nodes with xsl:key and key()" do
    xsl = stylesheet(<<~XSL)
      <xsl:key name="by-id" match="item" use="@id"/>
      <xsl:template match="/"><out><xsl:value-of select="key('by-id', 'b')"/></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><item id="a">A</item><item id="b">B</item></r>))
    expect(output).to include("<out>B</out>")
  end

  it "supports multiple xsl:key declarations per name and multi-valued keys" do
    xsl = stylesheet(<<~XSL)
      <xsl:key name="k" match="item" use="tokenize(@tags, ' ')"/>
      <xsl:key name="k" match="tag" use="."/>
      <xsl:template match="/"><out><xsl:for-each select="key('k', 'a')"><n><xsl:value-of select="."/></n></xsl:for-each></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><item tags="a b">1</item><tag>a</tag><item tags="b c">2</item></r>))
    expect(output).to include("<n>1</n>")
    expect(output).to include("<n>a</n>")
    expect(output).not_to include("<n>2</n>")
  end

  it "loads documents with document() through a resolver" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="document('other.xml')/o/v"/></out></xsl:template>
    XSL
    resolver = ->(href, _base) { href == "other.xml" ? "<o><v>EXT</v></o>" : nil }
    output = compile_and_apply(xsl, "<r/>", resolver: resolver)
    expect(output).to include("<out>EXT</out>")
  end

  it "caches loaded documents and exposes document('') as the stylesheet tree" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="count(document('')/*/*)"/>|<xsl:value-of select="document('a.xml')/a"/></out></xsl:template>
    XSL
    calls = []
    resolver = lambda do |href, _base|
      calls << href
      href == "a.xml" ? "<a>v</a>" : nil
    end
    output = compile_and_apply(xsl, "<r/>", resolver: resolver)
    expect(output).to include("<out>1|v</out>")
    expect(calls.count("a.xml")).to eq(1)
  end

  it "answers doc-available() and reads unparsed-text() through the resolver" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out>
        <xsl:value-of select="doc-available('ok.xml')"/>:<xsl:value-of select="doc-available('missing.xml')"/>:<xsl:value-of select="unparsed-text('note.txt')"/>
      </out></xsl:template>
    XSL
    resolver = ->(href, _base) { { "ok.xml" => "<a/>", "note.txt" => "raw" }[href] }
    output = compile_and_apply(xsl, "<r/>", resolver: resolver)
    expect(output).to include("<out>true:false:raw</out>")
  end

  it "formats numbers using named xsl:decimal-format declarations" do
    xsl = stylesheet(<<~XSL)
      <xsl:decimal-format name="eu" decimal-separator="," grouping-separator="."/>
      <xsl:template match="/"><out><xsl:value-of select="format-number(1234567.89, '#.##0,00', 'eu')"/>|<xsl:value-of select="format-number(1234567.89, '#,##0.00')"/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>"))
      .to include("<out>1.234.567,89|1,234,567.89</out>")
  end

  it "formats dates and times with format-date, format-dateTime and format-time" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out>
        <xsl:value-of select="format-date(xs:date('2026-12-30'), '[D1o] [MNn] [Y]')"/>
        <xsl:value-of select="format-date(xs:date('2026-01-01'), '[FNn,3-3], [MNn,3-3] [D01], [Y]')"/>
        <xsl:value-of select="format-dateTime(xs:dateTime('2026-12-30T14:05:09.25+02:00'), '[H01]:[m01]:[s01].[f001][Z]')"/>
        <xsl:value-of select="format-time(xs:time('14:05:09'), '[h01]:[m01] [PN]')"/>
      </out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r/>")
    expect(output).to include("<out>30th December 2026Thu, Jan 01, 2026")
    expect(output).to include("14:05:09.250+02:00")
    expect(output).to include("02:05 PM")
  end

  it "exposes system-property() and generate-id()" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out v="{system-property('xsl:version')}" id="{generate-id(/*)}"/></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r/>")
    expect(output).to include(%(v="2.0"))
    expect(output).to match(/id="id\d+"/)
  end

  it "generates stable ids for the same node within one transform" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out a="{generate-id(/*)}" b="{generate-id(/*)}" c="{generate-id(/*/*)}"/></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r><x/></r>")
    ids = output.scan(/"(id\d+)"/).flatten
    expect(ids.size).to eq(3)
    expect(ids.uniq.size).to eq(2)
    expect(ids[0]).to eq(ids[1])
  end
end
