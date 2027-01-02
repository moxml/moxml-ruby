# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe "Moxml::XSLT extension functions, capabilities and schema-aware" do
  let(:context) { Moxml.new(:rexml) }

  let(:stylesheet) do
    <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
        <xsl:param name="label" select="'default'"/>
        <xsl:template match="/">
          <out label="{$label}">
            <direct><xsl:value-of select="shout(//item)"/></direct>
            <variable><xsl:variable name="upper" select="shout(//item)"/><xsl:value-of select="$upper"/></variable>
            <pair><xsl:value-of select="pair(//item, 'world')"/></pair>
            <cond><xsl:if test="flag(//item, 'hello')">yes</xsl:if></cond>
            <pred><xsl:value-of select="//item[flag(., 'hello')]"/></pred>
            <avt n="{pair('a', 'b')}"/>
            <available><xsl:value-of select="function-available('shout')"/></available>
          </out>
        </xsl:template>
      </xsl:stylesheet>
    XSL
  end

  let(:doc) { context.parse("<root><item>hello</item></root>") }

  def demo_functions
    {
      "shout" => Moxml::XSLT::ExtensionFunction.new(
        "shout", ->(args) { args[0].upcase }, arity: 1
      ),
      "pair" => Moxml::XSLT::ExtensionFunction.new(
        "pair", ->(args) { "#{args[0]}:#{args[1]}" }, arity: 2
      ),
      "flag" => Moxml::XSLT::ExtensionFunction.new(
        "flag", ->(args) { args[0] == args[1] ? "1" : "" }, arity: 2..2
      ),
    }
  end

  def expect_demo_output(output, label: "run")
    expect(output).to include(%(<out label="#{label}"))
    expect(output).to include("<direct>HELLO</direct>")
    expect(output).to include("<variable>HELLO</variable>")
    expect(output).to include("<pair>hello:world</pair>")
    expect(output).to include("<cond>yes</cond>")
    expect(output).to include("<pred>hello</pred>")
    expect(output).to include('n="a:b"')
    expect(output).to include("<available>true</available>")
  end

  it "runs extension functions from value-of, variable @select, AVT, predicate and xsl:if" do
    sheet = Moxml::XSLT.compile(
      stylesheet, context: context, functions: demo_functions
    )
    expect_demo_output(
      sheet.apply_to_string(doc, params: { "label" => "run" }),
    )
  end

  it "accepts callable hashes and per-transform functions (scoped to the call)" do
    sheet = Moxml::XSLT.compile(stylesheet, context: context)
    output = sheet.apply_to_string(
      doc,
      params: { "label" => "run" },
      functions: {
        "shout" => ->(args) { args[0].upcase },
        "pair" => ->(args) { "#{args[0]}:#{args[1]}" },
        "flag" => ->(args) { args[0] == args[1] ? "1" : "" },
      },
    )
    expect_demo_output(output)

    # A later transform with no registration sees the functions as unknown.
    expect { sheet.apply_to_string(doc) }.to raise_error(Moxml::XsltError)
    expect { sheet.apply_to_string(doc) }.to raise_error(/shout/)
  end

  it "merges compile-time functions with per-transform overrides" do
    sheet = Moxml::XSLT.compile(
      stylesheet, context: context, functions: demo_functions
    )
    override = { "shout" => ->(args) { "override:#{args[0]}" } }
    output = sheet.apply_to_string(
      doc,
      params: { "label" => "run" },
      functions: override,
    )
    expect(output).to include("<direct>override:hello</direct>")
    expect(output).to include("<variable>override:hello</variable>")
    expect(output).to include("<pair>hello:world</pair>")
  end

  it "routes prefixed extension function names" do
    prefixed_sheet = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="2.0">
        <xsl:template match="/">
          <out><xsl:value-of select="my:shout(//item)"/><xsl:text>|</xsl:text><xsl:value-of select="function-available('my:shout')"/></out>
        </xsl:template>
      </xsl:stylesheet>
    XSL
    sheet = Moxml::XSLT.compile(
      prefixed_sheet, context: context,
                      functions: { "my:shout" => ->(args) { args[0].upcase } }
    )
    expect(sheet.apply_to_string(doc)).to match(%r{<out[^>]*>HELLO\|true</out>})
  end

  it "exposes extension functions through Context#xslt for the Ruby lane" do
    sheet = context.xslt(stylesheet, functions: demo_functions)
    expect_demo_output(sheet.apply_to_string(doc, params: { "label" => "ctx" }),
                       label: "ctx")
  end

  it "raises a typed unsupported error on the native XSLT 1.0 lane" do
    native_sheet = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
        <xsl:template match="/"><out><xsl:value-of select="shout(//item)"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
    native_context = Moxml.new(:leptris)
    sheet = native_context.xslt(
      native_sheet, functions: { "shout" => ->(args) { args[0].upcase } }
    )
    native_doc = native_context.parse("<root><item>hi</item></root>")
    expect { sheet.apply_to_string(native_doc) }.to raise_error(
      Moxml::XsltError, /native XSLT 1\.0 lane/
    )
    expect { sheet.apply_to(native_doc) }.to raise_error(
      Moxml::XsltError, /native XSLT 1\.0 lane/
    )
  end

  it "validates extension function names and arity declarations" do
    fn = Moxml::XSLT::ExtensionFunction.new(
      "f", ->(_args) { "x" }, arity: 1
    )
    expect(fn.name).to eq("f")
    expect(fn.arity).to eq(1)
    expect(fn.arity_description).to eq("exactly 1 argument")
    expect(fn.invoke(["a"])).to eq("x")
    expect do
      fn.invoke([])
    end.to raise_error(Moxml::XsltError, /extension function `f`: expects exactly 1 argument, got 0/)

    ranged = Moxml::XSLT::ExtensionFunction.new(
      "r", ->(_args) { "r" }, arity: 1..2
    )
    expect(ranged.arity).to eq(1..2)
    expect(ranged.arity_description).to eq("1 to 2 arguments")
    expect(ranged.invoke(%w[a b])).to eq("r")
  end

  it "rejects invalid extension function declarations" do
    expect do
      Moxml::XSLT::ExtensionFunction.new("bad name", ->(_args) { "" })
    end.to raise_error(ArgumentError, /invalid extension function name/)
    expect do
      Moxml::XSLT::ExtensionFunction.new("a:b:c", ->(_args) { "" })
    end.to raise_error(ArgumentError, /invalid extension function name/)
    expect do
      Moxml::XSLT::ExtensionFunction.new("count", ->(_args) { "" })
    end.to raise_error(ArgumentError, /collides with a standard/)
    expect do
      Moxml::XSLT::ExtensionFunction.new("f", 42)
    end.to raise_error(ArgumentError, /callback must be callable/)
    expect do
      Moxml::XSLT::ExtensionFunction.new("f", ->(_args) { "" }, arity: 33)
    end.to raise_error(ArgumentError, /0 <= min <= max <= 32/)
    expect do
      Moxml::XSLT::ExtensionFunction.new("f", ->(_args) { "" }, arity: 2..1)
    end.to raise_error(ArgumentError, /0 <= min <= max <= 32/)
    expect do
      Moxml::XSLT::ExtensionFunction.new("f", ->(_args) { "" }, arity: 1...3)
    end.to raise_error(ArgumentError, /inclusive/)
  end

  it "rejects mismatched mapping keys and non-ExtensionFunction list entries" do
    fn = Moxml::XSLT::ExtensionFunction.new("shout", ->(args) { args[0] })
    expect do
      Moxml::XSLT.compile(stylesheet, context: context,
                                      functions: { "other" => fn })
    end.to raise_error(ArgumentError, /does not match ExtensionFunction name/)
    expect do
      Moxml::XSLT.compile(stylesheet, context: context,
                                      functions: ["not-a-function"])
    end.to raise_error(ArgumentError, /ExtensionFunction instances/)
  end

  it "surfaces arity, callback and return-type errors naming the function" do
    two_arg = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
        <xsl:template match="/"><out><xsl:value-of select="shout('a', 'b')"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
    sheet = Moxml::XSLT.compile(
      two_arg, context: context,
               functions: { "shout" => Moxml::XSLT::ExtensionFunction.new(
                 "shout", lambda(&:join), arity: 1
               ) }
    )
    expect { sheet.apply_to_string(doc) }.to raise_error(
      Moxml::XsltError, /extension function `shout`: expects exactly 1 argument, got 2/
    )

    failing = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
        <xsl:template match="/"><out><xsl:value-of select="sabotage(//item)"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
    bad = Moxml::XSLT.compile(
      failing, context: context,
               functions: { "sabotage" => ->(_args) { raise "disk is on fire" } }
    )
    expect { bad.apply_to_string(doc) }.to raise_error(
      Moxml::XsltError, /extension function `sabotage`: disk is on fire/
    )

    non_string = Moxml::XSLT.compile(
      failing, context: context,
               functions: { "sabotage" => ->(_args) { 42 } }
    )
    expect { non_string.apply_to_string(doc) }.to raise_error(
      Moxml::XsltError, /extension function `sabotage` must return a String/
    )
  end

  it "passes extension functions through record-window streaming" do
    record_sheet = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
        <xsl:template match="/">
          <item><xsl:value-of select="shout(/*/@id)"/>:<xsl:value-of select="shout(/*/name)"/></item>
        </xsl:template>
      </xsl:stylesheet>
    XSL
    xml = "<feed><record id='1'><name>a</name></record>" \
          "<record id='2'><name>b</name></record></feed>"
    sink = StringIO.new
    sheet = Moxml::XSLT.compile(
      record_sheet, context: context,
                    functions: { "shout" => ->(args) { args[0].upcase } }
    )
    result = sheet.stream_records(
      StringIO.new(xml), sink: sink, record: "record", separator: "|"
    )
    expect(result.records).to eq(2)
    expect(sink.string).to include("<item>1:A</item>|<item>2:B</item>")

    sink2 = StringIO.new
    result2 = Moxml::XSLT.stream_records(
      record_sheet, xml, sink: sink2, record: "record", context: context,
                         functions: { "shout" => ->(args) { args[0].upcase } }
    )
    expect(result2.records).to eq(2)
    expect(sink2.string).to include("<item>1:A</item><item>2:B</item>")
  end

  it "reports capabilities and the schema-aware placeholder as unsupported" do
    caps = Moxml::XSLT.capabilities
    expect(caps.keys).to contain_exactly(
      :transform, :params, :extension_functions, :typed_extension_functions,
      :result_documents, :result_streaming, :record_window_streaming,
      :schema_aware
    )
    expect(caps[:transform]).to be true
    expect(caps[:params]).to be true
    expect(caps[:extension_functions]).to be true
    expect(caps[:typed_extension_functions]).to be false
    expect(caps[:result_documents]).to be true
    expect(caps[:result_streaming]).to be false
    expect(caps[:record_window_streaming]).to be true
    expect(caps[:schema_aware]).to be false

    expect do
      Moxml::XSLT::SchemaAwareStylesheet.compile(
        "<xs:schema/>", "<xsl:stylesheet/>"
      )
    end.to raise_error(Moxml::XsltError, /schema-aware XSLT is not supported/)
  end
end
