# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XSLT 2.0 xsl:for-each-group" do
  it "groups by a key expression and exposes current-group and current-grouping-key" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each-group select="//i" group-by="@k">
        <g k="{current-grouping-key()}" n="{count(current-group())}"><xsl:value-of select="current-group()" separator="+"/></g>
      </xsl:for-each-group></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i k="a">1</i><i k="b">2</i><i k="a">3</i></r>))
    expect(output).to include(%(<g k="a" n="2">1+3</g><g k="b" n="1">2</g>))
  end

  it "places an item in several groups when group-by returns several values" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each-group select="//i" group-by="tokenize(@k, ' ')">
        <g k="{current-grouping-key()}"><xsl:value-of select="current-group()/@id" separator=","/></g>
      </xsl:for-each-group></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i id="1" k="a b"/><i id="2" k="b"/></r>))
    expect(output).to include(%(<g k="a">1</g>))
    expect(output).to include(%(<g k="b">1,2</g>))
  end

  it "treats composite group-by keys as sequences" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each-group select="//i" group-by="tokenize(@k, ' ')" composite="yes">
        <g><xsl:value-of select="current-grouping-key()" separator="+"/>:<xsl:value-of select="count(current-group())"/></g>
      </xsl:for-each-group></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i k="a b"/><i k="a c"/><i k="a b"/></r>))
    expect(output).to include("<g>a+b:2</g><g>a+c:1</g>")
  end

  it "groups adjacent items with group-adjacent" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each-group select="//i" group-adjacent="@k">
        <g k="{current-grouping-key()}"><xsl:value-of select="current-group()" separator="+"/></g>
      </xsl:for-each-group></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i k="a">1</i><i k="a">2</i><i k="b">3</i><i k="a">4</i></r>))
    expect(output).to include(%(<g k="a">1+2</g><g k="b">3</g><g k="a">4</g>))
  end

  it "groups adjacent atomic items" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each-group select="('a','a','b','a')" group-adjacent=".">
        <g k="{current-grouping-key()}"><xsl:value-of select="current-group()" separator=""/></g>
      </xsl:for-each-group></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>"))
      .to include(%(<g k="a">aa</g><g k="b">b</g><g k="a">a</g>))
  end

  it "starts groups at items matching group-starting-with" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each-group select="//*" group-starting-with="h">
        <g><xsl:value-of select="current-group()" separator="|"/></g>
      </xsl:for-each-group></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r><h>A</h><p>1</p><p>2</p><h>B</h><p>3</p></r>")
    expect(output).to include("<g>A|1|2</g>")
    expect(output).to include("<g>B|3</g>")
  end

  it "ends groups at items matching group-ending-with" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each-group select="//x" group-ending-with="x[@end='1']">
        <g><xsl:value-of select="current-group()/@id" separator=","/></g>
      </xsl:for-each-group></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><x id="1"/><x id="2" end="1"/><x id="3"/><x id="4"/></r>))
    expect(output).to include("<g>1,2</g><g>3,4</g>")
  end

  it "sorts groups and sets context position and size per group" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each-group select="//i" group-by="@k">
        <xsl:sort select="current-grouping-key()"/>
        <g k="{current-grouping-key()}" pos="{position()}" size="{last()}"><xsl:value-of select="count(current-group())"/></g>
      </xsl:for-each-group></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i k="b"/><i k="a"/><i k="c"/><i k="a"/></r>))
    expect(output).to include(%(<g k="a" pos="1" size="3">2</g>))
    expect(output).to include(%(<g k="c" pos="3" size="3">1</g>))
  end

  it "returns the first item of the group as the context item" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each-group select="//i" group-by="@k">
        <g><xsl:value-of select="@id"/></g>
      </xsl:for-each-group></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i k="a" id="1"/><i k="b" id="2"/><i k="a" id="3"/></r>))
    expect(output).to include(%(<g>1</g><g>2</g>))
  end

  it "raises for current-group() outside xsl:for-each-group" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="current-group()"/></out></xsl:template>
    XSL
    expect { compile_and_apply(xsl, "<r/>") }
      .to raise_error(Moxml::XsltError, /current-group/)
  end
end
