# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XSLT 2.0 whitespace handling" do
  it "strips whitespace-only text nodes from the stylesheet" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <out>
          <a/>
          <b/>
        </out>
      </xsl:template>
    XSL
    expect(strip_declaration(compile_and_apply(xsl, "<r/>"))).to eq("<out><a/><b/></out>")
  end

  it "preserves stylesheet whitespace inside xml:space=\"preserve\"" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><a xml:space="preserve">  </a></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include(%(<a xml:space="preserve">  </a>))
  end

  it "keeps xsl:text content verbatim" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:text>  a  </xsl:text></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<out>  a  </out>")
  end

  it "strips whitespace-only source text nodes for xsl:strip-space" do
    xsl = stylesheet(<<~XSL)
      <xsl:strip-space elements="*"/>
      <xsl:template match="/"><out><xsl:value-of select="string-length(//a)"/>|<xsl:value-of select="count(//a/text())"/></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r>\n  <a>   </a>\n</r>")
    expect(output).to include("<out>0|0</out>")
  end

  it "keeps non-whitespace text intact under xsl:strip-space" do
    xsl = stylesheet(<<~XSL)
      <xsl:strip-space elements="*"/>
      <xsl:template match="/"><out><xsl:value-of select="string-length(//a)"/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><a>  x  </a></r>")).to include("<out>5</out>")
  end

  it "lets xsl:preserve-space override xsl:strip-space" do
    xsl = stylesheet(<<~XSL)
      <xsl:strip-space elements="*"/>
      <xsl:preserve-space elements="pre"/>
      <xsl:template match="/"><out><xsl:value-of select="string-length(//pre)"/>|<xsl:value-of select="string-length(//a)"/></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r>\n  <pre>   </pre>\n  <a>   </a>\n</r>")
    expect(output).to include("<out>3|0</out>")
  end

  it "matches strip-space rules by namespace-expanded name" do
    xsl = stylesheet(<<~XSL, extra_ns: %( xmlns:p="urn:p" exclude-result-prefixes="p"))
      <xsl:strip-space elements="p:a"/>
      <xsl:template match="/"><out><xsl:value-of select="string-length(//p:a)"/>|<xsl:value-of select="string-length(//b)"/></out></xsl:template>
    XSL
    output = compile_and_apply(
      xsl,
      %(<r xmlns:p="urn:p"><p:a>   </p:a><b>   </b></r>),
    )
    expect(output).to include("<out>0|3</out>")
  end

  it "honours xml:space=\"preserve\" on source elements" do
    xsl = stylesheet(<<~XSL)
      <xsl:strip-space elements="*"/>
      <xsl:template match="/"><out><xsl:value-of select="string-length(//a)"/>|<xsl:value-of select="string-length(//b)"/></out></xsl:template>
    XSL
    output = compile_and_apply(
      xsl,
      %(<r>\n  <a xml:space="preserve">   </a>\n  <b>   </b>\n</r>),
    )
    expect(output).to include("<out>3|0</out>")
  end

  it "does not mutate the source document when stripping whitespace" do
    xsl = stylesheet(<<~XSL)
      <xsl:strip-space elements="*"/>
      <xsl:template match="/"><out/></xsl:template>
    XSL
    doc = Moxml.new.parse("<r>\n  <a>   </a>\n</r>")
    Moxml::XSLT.compile(xsl).apply_to_string(doc)
    expect(doc.root.children.to_a.any?(Moxml::Text)).to be(true)
  end
end
