# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XSLT 2.0 template rules" do
  it "runs the identity transformation rule" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="@*|node()">
        <xsl:copy><xsl:apply-templates select="@*|node()"/></xsl:copy>
      </xsl:template>
    XSL
    input = %(<r a="1"><b>text</b><c/></r>)
    expect(strip_declaration(compile_and_apply(xsl, input)))
      .to eq(%(<r a="1"><b>text</b><c/></r>))
  end

  it "applies template rules for document, element, attribute and text nodes" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><doc><xsl:apply-templates select="//a"/></doc></xsl:template>
      <xsl:template match="a"><a><xsl:apply-templates select="@*|node()"/></a></xsl:template>
      <xsl:template match="@*"><att n="{name()}" v="{.}"/></xsl:template>
      <xsl:template match="text()"><txt><xsl:value-of select="."/></txt></xsl:template>
    XSL
    output = strip_declaration(compile_and_apply(xsl, %(<r><a id="x">t</a></r>)))
    expect(output).to eq(%(<doc><a><att n="id" v="x"/><txt>t</txt></a></doc>))
  end

  it "resolves template priority: specific name beats wildcard" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//*"/></out></xsl:template>
      <xsl:template match="*"><w/></xsl:template>
      <xsl:template match="b"><named/></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r><a/><b/></r>")
    expect(output).to include("<out><w/><w/><named/></out>")
  end

  it "uses explicit priority and declaration order to break conflicts" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//i"/></out></xsl:template>
      <xsl:template match="i" priority="1"><one/></xsl:template>
      <xsl:template match="i" priority="2"><two/></xsl:template>
      <xsl:template match="i" priority="2"><three/></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><i/></r>")).to include("<three/>")
  end

  it "gives default priorities to patterns (QName 0, wildcard -0.5, multi-step 0.5)" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//b"/></out></xsl:template>
      <xsl:template match="*"><wild/></xsl:template>
      <xsl:template match="a/b"><multi/></xsl:template>
      <xsl:template match="b"><name/></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><a><b/></a></r>")).to include("<multi/>")
  end

  it "computes default priority after stripping trailing predicates" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//i"/></out></xsl:template>
      <xsl:template match="*"><wild/></xsl:template>
      <xsl:template match="i[@k=']']"><pred/></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r><i k="]"/><i k="x"/></r>))
    expect(output).to include("<pred/><wild/>")
  end

  it "separates modes and matches mode-specific templates" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//i" mode="m"/></out></xsl:template>
      <xsl:template match="i" mode="m"><m><xsl:value-of select="."/></m></xsl:template>
      <xsl:template match="i"><default><xsl:value-of select="."/></default></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><i>a</i></r>")).to include("<m>a</m>")
  end

  it "supports mode=\"#all\" templates and mode=\"#current\"" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//b" mode="custom"/></out></xsl:template>
      <xsl:template match="b" mode="custom"><b><xsl:apply-templates select="*" mode="#current"/></b></xsl:template>
      <xsl:template match="c" mode="#all"><c/></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><b><c/></b></r>"))
      .to include("<b><c/></b>")
  end

  it "executes xsl:next-match through lower-priority matching templates" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//i"/></out></xsl:template>
      <xsl:template match="i" priority="2"><a><xsl:next-match/></a></xsl:template>
      <xsl:template match="i" priority="1"><b><xsl:value-of select="."/></b></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><i>x</i></r>")).to include("<a><b>x</b></a>")
  end

  it "passes with-param through xsl:next-match" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//i"/></out></xsl:template>
      <xsl:template match="i" priority="2">
        <xsl:next-match><xsl:with-param name="p" select="'passed'"/></xsl:next-match>
      </xsl:template>
      <xsl:template match="i" priority="1">
        <xsl:param name="p"/><v><xsl:value-of select="$p"/></v>
      </xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r><i/></r>")).to include("<v>passed</v>")
  end

  it "applies built-in template rules: elements recurse, text is copied" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/"><out><xsl:apply-templates select="//t"/></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r><t><b>beta</b><c>gamma</c></t></r>")
    expect(output).to include("<out>betagamma</out>")
  end

  it "returns current() as the node matched by the current template rule" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="r"><out><xsl:for-each select="//i"><xsl:value-of select="current()/@id"/>:<xsl:value-of select="@id"/>;</xsl:for-each></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, %(<r id="R"><i id="1"/><i id="2"/></r>))
    expect(output).to include("<out>R:1;R:2;</out>")
  end

  it "sorts apply-templates input and passes with-param" do
    xsl = stylesheet(<<~XSL)
      <xsl:template match="/">
        <out><xsl:apply-templates select="//i">
          <xsl:sort select="." data-type="number"/>
          <xsl:with-param name="suffix" select="'!'"/>
        </xsl:apply-templates></out>
      </xsl:template>
      <xsl:template match="i"><xsl:param name="suffix"/><v><xsl:value-of select="."/><xsl:value-of select="$suffix"/></v></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r><i>2</i><i>10</i><i>1</i></r>")
    expect(output).to include("<v>1!</v><v>2!</v><v>10!</v>")
  end

  it "invokes named templates with xsl:call-template and with-param" do
    xsl = stylesheet(<<~XSL)
      <xsl:template name="greet">
        <xsl:param name="who"/>
        <p>hello <xsl:value-of select="$who"/></p>
      </xsl:template>
      <xsl:template match="/"><out><xsl:call-template name="greet"><xsl:with-param name="who" select="'world'"/></xsl:call-template></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<p>hello world</p>")
  end

  it "keeps xsl:call-template variables lexically scoped to the named template" do
    xsl = stylesheet(<<~XSL)
      <xsl:template name="inner"><v><xsl:value-of select="$global"/></v></xsl:template>
      <xsl:variable name="global" select="'G'"/>
      <xsl:template match="/"><out><xsl:variable name="local" select="'L'"/><xsl:call-template name="inner"/></out></xsl:template>
    XSL
    expect(compile_and_apply(xsl, "<r/>")).to include("<v>G</v>")
  end

  it "supports named templates carrying both name and match" do
    xsl = stylesheet(<<~XSL)
      <xsl:template name="shared" match="i"><v>shared</v></xsl:template>
      <xsl:template match="/"><out><xsl:call-template name="shared"/><xsl:apply-templates select="//i"/></out></xsl:template>
    XSL
    output = compile_and_apply(xsl, "<r><i>a</i></r>")
    expect(output).to include("<v>shared</v><v>shared</v>")
  end
end
