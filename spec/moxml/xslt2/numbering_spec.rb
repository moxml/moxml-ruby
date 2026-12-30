# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XSLT 2.0 xsl:number" do
  def numbered(body, xml, extra_ns: "")
    xsl = stylesheet(<<~XSL, extra_ns: extra_ns)
      <xsl:template match="/"><out><xsl:apply-templates select="//item" mode="n"/></out></xsl:template>
      <xsl:template match="item" mode="n"><n>#{body}</n></xsl:template>
    XSL
    compile_and_apply(xsl, xml)
  end

  it "numbers items at the single level with the default format" do
    xml = "<r><item/><item/><item/></r>"
    output = compile_and_apply(stylesheet(<<~XSL), xml)
      <xsl:template match="/"><out><xsl:apply-templates select="//item" mode="n"/></out></xsl:template>
      <xsl:template match="item" mode="n"><n><xsl:number/></n></xsl:template>
    XSL
    expect(output).to include("<n>1</n><n>2</n><n>3</n>")
  end

  it "formats decimal numbers with zero padding and grouping" do
    output = numbered(
      %(<xsl:number value="position() * 1000" format="00000" grouping-separator="," grouping-size="3"/>),
      "<r><item/><item/></r>",
    )
    expect(output).to include("<n>01,000</n><n>02,000</n>")
  end

  it "formats alphabetic, roman, word and ordinal numbers" do
    body = '<xsl:number value="position()" format="a"/>:' \
           '<xsl:number value="position()" format="I"/>:' \
           '<xsl:number value="position()" format="W"/>:' \
           '<xsl:number value="position()" format="1" ordinal="yes"/>'
    output = numbered(body, "<r><item/><item/><item/></r>")
    expect(output).to include("<n>a:I:ONE:1st</n><n>b:II:TWO:2nd</n><n>c:III:THREE:3rd</n>")
  end

  it "supports prefix and suffix in the format picture" do
    output = numbered(%(<xsl:number value="position()" format="(1)"/>),
                      "<r><item/></r>")
    expect(output).to include("<n>(1)</n>")
  end

  it "numbers multiple levels with a multi-token picture" do
    xml = "<r><item><item/><item/></item><item/></r>"
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//item" mode="n"/></out></xsl:template>
      <xsl:template match="item" mode="n"><n><xsl:number level="multiple" count="item" format="1.1"/></n><xsl:apply-templates select="item" mode="n"/></xsl:template>
    XSL
    output = compile_and_apply(xsl, xml)
    expect(output).to include("<n>1</n>")
    expect(output).to include("<n>1.1</n>")
    expect(output).to include("<n>1.2</n>")
    expect(output).to include("<n>2</n>")
  end

  it "restricts single-level counting with from" do
    xml = "<r><item/><group><item/><item/></group></r>"
    body = '<xsl:number level="single" count="item" from="group"/>'
    output = numbered(body, xml)
    expect(output).to include("<n/><n>1</n><n>2</n>")
  end

  it "numbers across the document with level=\"any\" and from" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//p" mode="n"/></out></xsl:template>
      <xsl:template match="p" mode="n"><n><xsl:number level="any" count="p" from="chapter"/></n></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r><p/><chapter><p/></chapter><p/></r>")
    expect(output).to include("<n>1</n><n>1</n><n>2</n>")
  end

  it "formats an explicit value sequence" do
    output = numbered(%(<xsl:number value="(1, 2, 3)" format="1.1.1"/>),
                      "<r><item/></r>")
    expect(output).to include("<n>1.2.3</n>")
  end
end
