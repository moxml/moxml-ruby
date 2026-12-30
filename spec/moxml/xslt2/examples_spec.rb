# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XSLT 2.0 identity and multi-phase transformations" do
  it "matches the Saxon identity transform output" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="@*|node()">
        <xsl:copy><xsl:apply-templates select="@*|node()"/></xsl:copy>
      </xsl:template>
    XSL
    input = %(<catalog xmlns:o="urn:o"><o:item id="1"><title>One</title><price cur="USD">10</price></o:item></catalog>)
    expected = %(<catalog xmlns:o="urn:o"><o:item id="1"><title>One</title><price cur="USD">10</price></o:item></catalog>)
    expect(strip_declaration(compile_and_apply(xsl, input))).to eq(expected)
  end

  it "runs a two-phase transformation: normalize then group and summarize" do
    phase_one = stylesheet(<<~XSL, extra_ns: %( xmlns:o="urn:o" exclude-result-prefixes="o"))
      <xsl:template match="@*|node()">
        <xsl:copy><xsl:apply-templates select="@*|node()"/></xsl:copy>
      </xsl:template>
      <xsl:template match="o:item">
        <item><xsl:copy-of select="@*"/><xsl:attribute name="total" select="xs:decimal(price) * xs:decimal(@qty)"/><xsl:copy-of select="title"/></item>
      </xsl:template>
    XSL
    phase_two = stylesheet(<<~XSL)
      <xsl:template match="/">
        <report>
          <xsl:for-each-group select="//item" group-by="@sku">
            <xsl:sort select="current-grouping-key()"/>
            <line sku="{current-grouping-key()}" count="{count(current-group())}" total="{sum(current-group()/@total)}"/>
          </xsl:for-each-group>
          <grand-total><xsl:value-of select='format-number(sum(//item/@total), "#,##0.00")'/></grand-total>
        </report>
      </xsl:template>
    XSL
    input = <<~XML
      <catalog xmlns:o="urn:o">
        <o:item sku="A-1" qty="2"><title>Alpha</title><price>3.50</price></o:item>
        <o:item sku="B-2" qty="1"><title>Beta</title><price>10.00</price></o:item>
        <o:item sku="A-1" qty="1"><title>Gamma</title><price>4.00</price></o:item>
      </catalog>
    XML
    interim = Moxml::XSLT.compile(phase_one).apply_to_string(Moxml.new.parse(input))
    final = Moxml::XSLT.compile(phase_two).apply_to_string(Moxml.new.parse(interim))
    expect(strip_declaration(final)).to eq(
      %(<report><line sku="A-1" count="2" total="11"/><line sku="B-2" count="1" total="10"/><grand-total>21.00</grand-total></report>),
    )
  end
end
