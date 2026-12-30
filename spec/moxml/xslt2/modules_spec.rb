# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe "XSLT 2.0 stylesheet modules" do
  let(:imported) do
    stylesheet(<<~XSL)
      <xsl:template match="item">imported:<xsl:value-of select="."/></xsl:template>
      <xsl:template match="/"><imported-root/></xsl:template>
    XSL
  end

  it "resolves xsl:import with lower precedence than the importing module" do
    xsl = stylesheet(<<~XSL)
      <xsl:import href="base.xsl"/>
      <xsl:template match="item">main:<xsl:value-of select="."/><xsl:apply-imports/></xsl:template>
      <xsl:template match="/"><out><xsl:apply-templates select="//item"/></out></xsl:template>
    XSL
    resolver = ->(href, _base) { href == "base.xsl" ? imported : nil }
    output = compile_and_apply(xsl, "<r><item>x</item></r>", resolver: resolver)
    expect(output).to include("<out>main:ximported:x</out>")
  end

  it "resolves xsl:include at the same precedence as the including module" do
    included = stylesheet(<<~XSL)
      <xsl:template match="item">included:<xsl:value-of select="."/></xsl:template>
    XSL
    xsl = stylesheet(<<~XSL)
      <xsl:include href="inc.xsl"/>
      <xsl:template match="/"><out><xsl:apply-templates select="//item"/></out></xsl:template>
    XSL
    resolver = ->(href, _base) { href == "inc.xsl" ? included : nil }
    output = compile_and_apply(xsl, "<r><item>x</item></r>", resolver: resolver)
    expect(output).to include("<out>included:x</out>")
  end

  it "lets the main module override an imported template rule" do
    xsl = stylesheet(<<~XSL)
      <xsl:import href="base.xsl"/>
      <xsl:template match="/"><main-root/></xsl:template>
    XSL
    resolver = ->(href, _base) { href == "base.xsl" ? imported : nil }
    output = compile_and_apply(xsl, "<r/>", resolver: resolver)
    expect(output).to include("<main-root/>")
    expect(output).not_to include("imported-root")
  end

  it "gives later xsl:import elements higher precedence than earlier ones" do
    first = stylesheet(%(<xsl:template match="/"><first/></xsl:template>))
    second = stylesheet(%(<xsl:template match="/"><second/></xsl:template>))
    xsl = stylesheet(<<~XSL)
      <xsl:import href="first.xsl"/>
      <xsl:import href="second.xsl"/>
    XSL
    resolver = ->(href, _base) { href == "first.xsl" ? first : second }
    output = compile_and_apply(xsl, "<r/>", resolver: resolver)
    expect(output).to include("<second/>")
  end

  it "honours apply-imports from an imported template invoked by next-match" do
    base = stylesheet(<<~XSL)
      <xsl:template match="i" priority="1"><base/></xsl:template>
    XSL
    xsl = stylesheet(<<~XSL)
      <xsl:import href="base.xsl"/>
      <xsl:template match="/"><out><xsl:apply-templates select="//i"/></out></xsl:template>
      <xsl:template match="i" priority="2"><top><xsl:apply-imports/></top></xsl:template>
    XSL
    resolver = ->(href, _base) { href == "base.xsl" ? base : nil }
    expect(compile_and_apply(xsl, "<r><i/></r>", resolver: resolver))
      .to include("<top><base/></top>")
  end

  it "resolves nested includes relative to the included module's base URI" do
    inner = stylesheet(%(<xsl:template match="/"><inner/></xsl:template>))
    outer = stylesheet(%(<xsl:include href="inner.xsl"/>))
    xsl = stylesheet(%(<xsl:include href="sub/outer.xsl"/>))
    requests = []
    resolver = lambda do |href, base|
      requests << [href, base]
      case href
      when "sub/outer.xsl" then outer
      when "inner.xsl" then inner
      end
    end
    output = compile_and_apply(xsl, "<r/>", resolver: resolver,
                                            base_uri: "/styles/main.xsl")
    expect(output).to include("<inner/>")
    expected_base = File.expand_path("sub/outer.xsl", File.dirname("/styles/main.xsl"))
    expect(requests.last).to eq(["inner.xsl", expected_base])
  end

  it "loads modules and resolves base_uri from the filesystem" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "inc.xsl"),
                 stylesheet(%(<xsl:template match="/"><from-file/></xsl:template>)))
      main = File.join(dir, "main.xsl")
      File.write(main, stylesheet(%(<xsl:include href="inc.xsl"/>)))
      sheet = Moxml::XSLT.compile(File.read(main), base_uri: main)
      expect(sheet.apply_to_string(Moxml.new.parse("<r/>")))
        .to include("<from-file/>")
    end
  end

  it "raises XsltError on circular include" do
    xsl = stylesheet(%(<xsl:include href="self.xsl"/>))
    resolver = ->(_href, _base) { xsl }
    expect { compile_and_apply(xsl, "<r/>", resolver: resolver) }
      .to raise_error(Moxml::XsltError, /circular/)
  end

  it "merges xsl:output declarations across modules, higher precedence winning" do
    base = stylesheet(<<~XSL)
      <xsl:output method="xml" indent="no"/>
    XSL
    xsl = stylesheet(<<~XSL)
      <xsl:import href="base.xsl"/>
      <xsl:output method="xml" indent="yes" omit-xml-declaration="yes"/>
      <xsl:template match="/"><out><a/></out></xsl:template>
    XSL
    resolver = ->(href, _base) { href == "base.xsl" ? base : nil }
    output = compile_and_apply(xsl, "<r/>", resolver: resolver)
    expect(output).to start_with("<out>")
    expect(output).to include("\n  <a/>\n")
  end
end
