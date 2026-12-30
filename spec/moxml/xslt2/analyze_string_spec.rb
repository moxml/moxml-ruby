# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XSLT 2.0 xsl:analyze-string" do
  it "processes matching and non-matching substrings" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:analyze-string select="//s" regex="([0-9]+)">
        <xsl:matching-substring>[<xsl:value-of select="regex-group(1)"/>]</xsl:matching-substring>
        <xsl:non-matching-substring>(<xsl:value-of select="."/>)</xsl:non-matching-substring>
      </xsl:analyze-string></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r><s>ab12cd34ef</s></r>")
    expect(output).to include("<out>(ab)[12](cd)[34](ef)</out>")
  end

  it "uses the matched substring as the context item in matching-substring" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:analyze-string select="'a1b2'" regex="[0-9]">
        <xsl:matching-substring><n><xsl:value-of select="."/></n></xsl:matching-substring>
      </xsl:analyze-string></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<out><n>1</n><n>2</n></out>")
  end

  it "drops unmatched text when xsl:non-matching-substring is omitted" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:analyze-string select="'a1b2c'" regex="[0-9]">
        <xsl:matching-substring>#</xsl:matching-substring>
      </xsl:analyze-string></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<out>##</out>")
  end

  it "supports case-insensitive matching with the i flag" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:analyze-string select="'AbA'" regex="a" flags="i">
        <xsl:matching-substring>[<xsl:value-of select="."/>]</xsl:matching-substring>
      </xsl:analyze-string></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<out>[A][A]</out>")
  end

  it "reports regex-group(0) as the whole match and empty strings for unmatched groups" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:analyze-string select="'ab'" regex="(a)(x)?(b)">
        <xsl:matching-substring><xsl:value-of select="regex-group(0)"/>|<xsl:value-of select="regex-group(1)"/>|<xsl:value-of select="regex-group(2)"/>|<xsl:value-of select="regex-group(3)"/></xsl:matching-substring>
      </xsl:analyze-string></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<out>ab|a||b</out>")
  end

  it "evaluates non-matching-substring context item as the unmatched text" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:analyze-string select="'left[1]right'" regex="\\[[0-9]+\\]">
        <xsl:matching-substring>M</xsl:matching-substring>
        <xsl:non-matching-substring><n><xsl:value-of select="."/></n></xsl:non-matching-substring>
      </xsl:analyze-string></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r/>")
    expect(output).to include("<n>left</n>M<n>right</n>")
  end
end
