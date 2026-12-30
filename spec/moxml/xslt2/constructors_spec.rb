# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XSLT 2.0 sequence constructors and variables" do
  it "joins xsl:value-of over a sequence with a separator" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="//i" separator=","/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><i>1</i><i>2</i><i>3</i></r>"))
      .to include("<out>1,2,3</out>")
  end

  it "defaults the xsl:value-of separator to a single space" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="//i"/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><i>a</i><i>b</i></r>")).to include("<out>a b</out>")
  end

  it "evaluates xsl:value-of content as a sequence constructor" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="'a'"/><xsl:value-of select="'b'"/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<out>ab</out>")
  end

  it "adds xsl:sequence items to the result sequence with atomic separation" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:sequence select="(1, 2, 3)"/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<out>1 2 3</out>")
  end

  it "supports xsl:if, xsl:choose, xsl:when and xsl:otherwise" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <out>
          <xsl:if test="//i[@k='a']"><yes/></xsl:if>
          <xsl:choose>
            <xsl:when test="//i[@k='z']"><z/></xsl:when>
            <xsl:when test="//i[@k='b']"><b/></xsl:when>
            <xsl:otherwise><other/></xsl:otherwise>
          </xsl:choose>
        </out>
      </xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i k="a"/><i k="b"/></r>))
    expect(output).to include("<yes/>")
    expect(output).to include("<b/>")
  end

  it "iterates with xsl:for-each and xsl:sort" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each select="//i">
        <xsl:sort select="@n" data-type="number" order="descending"/>
        <v n="{@n}"><xsl:value-of select="."/></v>
      </xsl:for-each></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i n="2">b</i><i n="10">c</i><i n="1">a</i></r>))
    expect(output).to include(%(<v n="10">c</v><v n="2">b</v><v n="1">a</v>))
  end

  it "sorts text with a case-insensitive collation and is stable" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:for-each select="//i">
        <xsl:sort select="." collation="http://www.w3.org/2005/xpath-functions/collation/html-ascii-case-insensitive"/>
        <v><xsl:value-of select="."/></v>
      </xsl:for-each></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i>b</i><i>A</i><i>a</i><i>B</i></r>))
    expect(output).to include("<v>A</v><v>a</v><v>b</v><v>B</v>")
  end

  it "evaluates xsl:sort order as an attribute value template" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <xsl:variable name="dir" select="'descending'"/>
        <out><xsl:for-each select="//i"><xsl:sort select="." order="{$dir}"/><v><xsl:value-of select="."/></v></xsl:for-each></out>
      </xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><i>a</i><i>c</i><i>b</i></r>"))
      .to include("<v>c</v><v>b</v><v>a</v>")
  end

  it "creates elements and attributes dynamically with AVT names and namespaces" do
    xsl = stylesheet(<<~XSL, extra_ns: %( xmlns:p="urn:p"))
      <xsl:template match="/">
        <xsl:element name="p:e{//@name}" namespace="urn:p">
          <xsl:attribute name="p:a" namespace="urn:p">v</xsl:attribute>
          <xsl:attribute name="plain" select="'x'" separator=""/>
          <t/>
        </xsl:element>
      </xsl:template>
    XSL
    output = strip_declaration(compile_and_apply(xsl, %(<r name="1"/>)))
    expect(output).to include('<p:e1 xmlns:p="urn:p" p:a="v" plain="x"><t/></p:e1>')
  end

  it "merges attribute sets, including nested use-attribute-sets, with later overrides" do
    xsl = stylesheet(<<~XSL)
      <xsl:attribute-set name="base">
        <xsl:attribute name="a">1</xsl:attribute>
        <xsl:attribute name="b">2</xsl:attribute>
      </xsl:attribute-set>
      <xsl:attribute-set name="derived" use-attribute-sets="base">
        <xsl:attribute name="b">3</xsl:attribute>
      </xsl:attribute-set>
      <xsl:template match="/"><out><xsl:element name="e" use-attribute-sets="derived"/><xsl:copy-of select="."/></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r/>")
    expect(output).to include(%(<e a="1" b="3"/>))
  end

  it "applies literal-result-element namespaces, attributes and use-attribute-sets" do
    xsl = stylesheet(<<~XSL, extra_ns: %( xmlns:p="urn:p" exclude-result-prefixes="p"))
      <xsl:attribute-set name="s"><xsl:attribute name="cls">c</xsl:attribute></xsl:attribute-set>
      <xsl:template match="/"><p:out xsl:use-attribute-sets="s" a="literal"><xsl:attribute name="a">override</xsl:attribute><p:in/></p:out></xsl:template>
    XSL
    output = strip_declaration(compile_and_apply(xsl, "<r/>"))
    expect(output).to match(%r{<p:out[^>]* xmlns:p="urn:p"[^>]* cls="c" a="override"><p:in/></p:out>})
  end

  it "copies shallow and deep nodes with xsl:copy and xsl:copy-of" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out>
        <shallow><xsl:copy select="//a"><xsl:attribute name="added">1</xsl:attribute></xsl:copy></shallow>
        <deep><xsl:copy-of select="//b"/></deep>
      </out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><a x="1"><child/><y/></a><b>t</b></r>))
    expect(output).to include(%(<shallow><a added="1"/></shallow>))
    expect(output).to include("<deep><b>t</b></deep>")
  end

  it "copies attributes and creates comments and processing instructions" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out>
        <xsl:copy select="//@x"><xsl:value-of select="'ignored'"/></xsl:copy>
        <xsl:comment>note</xsl:comment>
        <xsl:processing-instruction name="pi">data</xsl:processing-instruction>
      </out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r x="orig"/>))
    expect(output).to include(%(<out x="orig"><!--note--><?pi data?></out>))
  end

  it "binds select variables and makes them visible to following siblings" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <xsl:variable name="items" select="//i"/>
        <xsl:variable name="count" select="count($items)"/>
        <out n="{$count}"><xsl:copy-of select="$items"/></out>
      </xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r><i>a</i><i>b</i></r>")
    expect(output).to include(%(<out n="2"><i>a</i><i>b</i></out>))
  end

  it "builds a temporary tree from variable content and supports path navigation" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <xsl:variable name="v"><item>a</item><item>b</item></xsl:variable>
        <out><xsl:copy-of select="$v/item"/><xsl:value-of select="$v/item[2]"/></out>
      </xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r/>")
    expect(output).to include("<out><item>a</item><item>b</item>b</out>")
  end

  it "builds a temporary document node for single-root variable content" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <xsl:variable name="v"><wrap><a>1</a><a>2</a></wrap></xsl:variable>
        <out><xsl:value-of select="$v/wrap/a[2]"/>:<xsl:value-of select="count($v/wrap/a)"/></out>
      </xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<out>2:2</out>")
  end

  it "coerces content variables to a declared atomic type" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <xsl:variable name="n" as="xs:integer"><xsl:value-of select="'41'"/></xsl:variable>
        <out><xsl:value-of select="$n + 1"/></out>
      </xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<out>42</out>")
  end

  it "binds template parameters from xsl:with-param or defaults" do
    xsl = stylesheet(<<~XSL)
      <xsl:template name="t">
        <xsl:param name="a" select="'default'"/>
        <xsl:param name="b"/>
        <p><xsl:value-of select="$a"/>:<xsl:value-of select="$b"/></p>
      </xsl:template>
      <xsl:template match="/"><out><xsl:call-template name="t"><xsl:with-param name="b" select="'B'"/></xsl:call-template><xsl:call-template name="t"><xsl:with-param name="a" select="'A'"/><xsl:with-param name="b">content</xsl:with-param></xsl:call-template></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r/>")
    expect(output).to include("<p>default:B</p>")
    expect(output).to include("<p>A:content</p>")
  end

  it "keeps local variables scoped to their block" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out>
        <xsl:variable name="outer" select="'O'"/>
        <xsl:if test="true()"><xsl:variable name="inner" select="'I'"/><a><xsl:value-of select="$outer"/><xsl:value-of select="$inner"/></a></xsl:if>
        <b><xsl:value-of select="$outer"/></b>
      </out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<a>OI</a><b>O</b>")
  end

  it "adds namespace nodes with xsl:namespace and generated prefixes for namespaced attributes" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:namespace name="q">urn:q</xsl:namespace><xsl:attribute name="a" namespace="urn:x">1</xsl:attribute></out></xsl:template>
    XSL
    output = strip_declaration(compile_and_apply(xsl, "<r/>"))
    expect(output).to include(%(xmlns:q="urn:q"))
    expect(output).to include(%(xmlns:ns1="urn:x" ns1:a="1"))
  end

  it "terminates on xsl:message with terminate=\"yes\"" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><xsl:message terminate="yes">stop now</xsl:message></xsl:template>
    XSL
    expect { compile_and_apply(xsl, "<r/>") }
      .to raise_error(Moxml::XsltError, /stop now/)
  end
end
