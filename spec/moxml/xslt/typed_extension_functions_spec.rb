# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe "typed XSLT extension functions on the native engine" do
  before do
    skip "Moxml::Native extension not available" unless Moxml::Native.available?
  end

  let(:context) { Moxml.new(:native) }
  let(:doc) { context.parse("<root><item id='a'>one</item><item id='b'>two</item></root>") }

  let(:stylesheet) do
    <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="2.0">
        <xsl:template match="/">
          <out>
            <double><xsl:value-of select="my:double(21)"/></double>
            <pick><xsl:copy-of select="my:pick(//item)"/></pick>
            <names><xsl:value-of select="my:names(//item)"/></names>
            <focus><xsl:for-each select="//item"><xsl:value-of select="my:focus(.)"/><xsl:text>;</xsl:text></xsl:for-each></focus>
            <seq><xsl:value-of select="my:seq-count((1, 2, 3))"/></seq>
          </out>
        </xsl:template>
      </xsl:stylesheet>
    XSL
  end

  def declarations(saved: nil)
    [
      Moxml::XSLT::TypedExtensionFunction.new(
        "urn:my", "double",
        ->(call) { call.arg_number(0) * 2 },
        arity: 1
      ),
      Moxml::XSLT::TypedExtensionFunction.new(
        "{urn:my}pick",
        ->(call) { [call.arg_nodes(0).last] },
      ),
      Moxml::XSLT::TypedExtensionFunction.new(
        "urn:my", "names",
        lambda do |call|
          nodes = call.arg_nodes(0)
          saved << [call.arg_kind(0), call.arg_node_count(0)] if saved
          nodes.map { |node| "#{node.kind}:#{node.name}:#{node.text}" }
            .join("+")
        end
      ),
      Moxml::XSLT::TypedExtensionFunction.new(
        "urn:my", "focus",
        lambda do |call|
          context_node = call.context_node
          current = call.current_node
          [
            call.arg_string(0),
            context_node&.name,
            context_node&.text,
            call.context_position.to_i,
            call.context_size.to_i,
            call.namespace_uri("my"),
            call.namespace_uri("missing").inspect,
            current ? "current" : "none",
          ].join("|")
        end
      ),
      Moxml::XSLT::TypedExtensionFunction.new(
        "urn:my", "seq-count",
        lambda do |call|
          call.arg_item_count(0).to_s
        end
      ),
    ]
  end

  it "runs typed callbacks with number, node-set, sequence, focus and namespace args" do
    sheet = context.xslt(stylesheet, typed_functions: declarations)
    expect(sheet.ruby_lane?).to be(false)

    output = sheet.apply_to_string(doc)
    expect(output).to include("<double>42</double>")
    expect(output).to include('<pick><item id="b">two</item></pick>')
    expect(output).to include("<names>element:item:one+element:item:two</names>")
    expect(output).to include("<seq>3</seq>")
    expect(output).to include("one|item|one|1|2|urn:my|nil|current")
    expect(output).to include("two|item|two|2|2|urn:my|nil|current")
  end

  it "accepts typed declarations mixed into functions: and in an Array" do
    sheet = context.xslt(stylesheet, functions: declarations)
    expect(sheet.apply_to_string(doc)).to include("<double>42</double>")

    typed = Moxml::XSLT::TypedExtensionFunction.new(
      "urn:my", "double", ->(call) { call.arg_number(0) + 1 }, arity: 1
    )
    mixed = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="1.0">
        <xsl:template match="/"><out><xsl:value-of select="shout('hi')"/><xsl:text>|</xsl:text><xsl:value-of select="my:double(4)"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
    sheet2 = context.xslt(
      mixed,
      functions: {
        "shout" => Moxml::XSLT::ExtensionFunction.new(
          "shout", ->(args) { args[0].upcase }, arity: 1
        ),
        "typed" => typed,
      },
    )
    out = sheet2.apply_to_string(doc)
    expect(out).to include("HI|5")
  end

  it "returns strings, booleans, empty values and single nodes" do
    xsl = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="1.0">
        <xsl:template match="/">
          <out>
            <s><xsl:value-of select="my:s()"/></s>
            <b><xsl:value-of select="my:b()"/></b>
            <e><xsl:value-of select="my:e()"/></e>
            <n><xsl:copy-of select="my:first(//item)"/></n>
          </out>
        </xsl:template>
      </xsl:stylesheet>
    XSL
    sheet = context.xslt(
      xsl,
      typed_functions: [
        Moxml::XSLT::TypedExtensionFunction.new("urn:my", "s", ->(_call) { "text" }),
        Moxml::XSLT::TypedExtensionFunction.new("urn:my", "b", ->(_call) { true }),
        Moxml::XSLT::TypedExtensionFunction.new("urn:my", "e", ->(_call) {}),
        Moxml::XSLT::TypedExtensionFunction.new(
          "urn:my", "first", ->(call) { call.arg_nodes(0).first }
        ),
      ],
    )
    output = sheet.apply_to_string(doc)
    expect(output).to include("<s>text</s>")
    expect(output).to include("<b>true</b>")
    expect(output).to match(%r{<e\s*/>})
    expect(output).to include('<n><item id="a">one</item></n>')
  end

  it "keeps per-transform state in a fresh Ruby state object" do
    xsl = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="1.0">
        <xsl:template match="/"><out><xsl:for-each select="//item"><xsl:value-of select="my:counter(.)"/><xsl:text>|</xsl:text></xsl:for-each></out></xsl:template>
      </xsl:stylesheet>
    XSL
    counter = Moxml::XSLT::TypedExtensionFunction.new(
      "urn:my", "counter",
      ->(call, state) {
        state[:n] += 1
        "#{call.arg_string(0)}:#{state[:n]}"
      },
      init: -> { { n: 0 } }
    )
    sheet = context.xslt(xsl, typed_functions: [counter])
    expect(counter).to be_stateful
    expect(sheet.apply_to_string(doc)).to include("one:1|two:2|")
    expect(sheet.apply_to_string(doc)).to include("one:1|two:2|")
  end

  it "surfaces callback failures, typed error codes and arity mismatches" do
    boom = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="1.0">
        <xsl:template match="/"><out><xsl:value-of select="my:boom()"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
    sheet = context.xslt(
      boom,
      typed_functions: [
        Moxml::XSLT::TypedExtensionFunction.new(
          "urn:my", "boom", ->(_call) { raise "kapow" }
        ),
      ],
    )
    expect { sheet.apply_to_string(doc) }
      .to raise_error(Moxml::XsltError, /extension function `\{urn:my\}boom`: kapow/)

    caught = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="3.0">
        <xsl:template match="/"><out><xsl:try><xsl:value-of select="my:boom()"/><xsl:catch><xsl:value-of select="'caught'"/></xsl:catch></xsl:try></out></xsl:template>
      </xsl:stylesheet>
    XSL
    sheet2 = context.xslt(
      caught,
      typed_functions: [
        Moxml::XSLT::TypedExtensionFunction.new(
          "urn:my", "boom",
          ->(_call) { raise Moxml::XSLT::ExtensionError.new("kapow", code: "FOER0000") }
        ),
      ],
    )
    expect(sheet2.apply_to_string(doc)).to include(">caught</out>")

    arity_xsl = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="1.0">
        <xsl:template match="/"><out><xsl:value-of select="my:one()"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
    sheet3 = context.xslt(
      arity_xsl,
      typed_functions: [
        Moxml::XSLT::TypedExtensionFunction.new(
          "urn:my", "one", ->(call) { call.arg_number(0).to_s }, arity: 1
        ),
      ],
    )
    expect { sheet3.apply_to_string(doc) }
      .to raise_error(Moxml::XsltError, /expects exactly 1 argument, got 0/)
  end

  it "fails closed when a callback retains a call-scoped node handle" do
    saved = []
    saved_nodes = []
    xsl = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="1.0">
        <xsl:template match="/"><out><xsl:value-of select="my:save(//item)"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
    sheet = context.xslt(
      xsl,
      typed_functions: [
        Moxml::XSLT::TypedExtensionFunction.new(
          "urn:my", "save",
          lambda do |call|
            saved_nodes << call.arg_nodes(0).first
            call.arg_kind(0).to_s
          end
        ),
      ],
    )
    expect(sheet.apply_to_string(doc)).to include("node_set")
    expect(saved.size).to eq(0)
    expect { saved_nodes.first.kind }
      .to raise_error(Moxml::Native::XsltError, /only valid during the callback/)
  end

  it "validates typed declarations" do
    expect do
      Moxml::XSLT::TypedExtensionFunction.new("bad name", ->(_c) { "x" })
    end.to raise_error(ArgumentError, /invalid extension function local name/)
    expect do
      Moxml::XSLT::TypedExtensionFunction.new("urn:my", "bad name", ->(_c) { "x" })
    end.to raise_error(ArgumentError, /invalid extension function local name/)
    expect do
      Moxml::XSLT::TypedExtensionFunction.new("count", ->(_c) { "x" })
    end.to raise_error(ArgumentError, /collides with a standard/)
    expect do
      Moxml::XSLT::TypedExtensionFunction.new("urn:my", "f", 42)
    end.to raise_error(ArgumentError, /callback must be callable/)
    expect do
      Moxml::XSLT::TypedExtensionFunction.new("urn:my", "f", ->(_c) { "x" },
                                              init: 42)
    end.to raise_error(ArgumentError, /init must be callable/)
  end

  it "exposes the direct native Stylesheet typed-function surface" do
    native = Moxml::Native
    xsl = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="1.0">
        <xsl:template match="/"><out><xsl:value-of select="my:double(21)"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
    sheet = native::Stylesheet.compile(xsl)
    native_doc = native.parse("<root/>")
    typed = [{ namespace: "urn:my", local_name: "double",
               callback: ->(call) { call.arg_number(0) * 2 }, arity: 1 }]
    expect(sheet.apply_to_string(native_doc, typed_functions: typed))
      .to include(">42</out>")
    expect(sheet.apply_with_functions(
      native_doc,
      functions: { "{urn:my}double" => ->(call) { call.arg_number(0) + 1 } },
    ).root.name).to eq("out")
    expect(sheet.apply_to_string_with_typed_functions(
             native_doc,
             functions: { "{urn:my}double" => ->(call) { call.arg_number(0) + 2 } },
           )).to include(">23</out>")

    streams = native::Stylesheet.compile(<<~XSL)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="1.0">
        <xsl:template match="record"><r><xsl:value-of select="my:double(.)"/></r></xsl:template>
      </xsl:stylesheet>
    XSL
    result = streams.stream_records(
      "<feed><record>2</record><record>3</record></feed>",
      "//record",
      typed_functions: typed,
    )
    expect(result[:records]).to eq(2)
    expect(result[:output]).to match(%r{<r[^>]*>4</r>})
    expect(result[:output]).to match(%r{<r[^>]*>6</r>})
  end

  it "supports typed functions through the facade stream_records entry point" do
    xsl = <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:my="urn:my" version="1.0">
        <xsl:template match="record"><r><xsl:value-of select="my:double(.)"/></r></xsl:template>
      </xsl:stylesheet>
    XSL
    closed = Moxml::XSLT::TypedExtensionFunction.new(
      "urn:my", "double", ->(call) { call.arg_number(0) * 2 }, arity: 1
    )
    sink = StringIO.new
    result = Moxml::XSLT.stream_records(
      xsl,
      "<feed><record>2</record><record>3</record></feed>",
      context: context,
      sink: sink,
      record: "record",
      typed_functions: [closed],
    )
    expect(result.records).to eq(2)
    expect(sink.string).to match(%r{<r[^>]*>4</r>})
    expect(sink.string).to match(%r{<r[^>]*>6</r>})
  end
end
