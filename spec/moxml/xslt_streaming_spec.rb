# frozen_string_literal: true

require "spec_helper"
require "stringio"

RSpec.describe "XSLT bounded-memory record streaming" do
  let(:context) { Moxml.new(:nokogiri) }

  let(:stylesheet) do
    <<~XSL
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
        <xsl:template match="/">
          <xsl:apply-templates select="*"/>
        </xsl:template>
        <xsl:template match="record">
          <out id="{@id}"><xsl:value-of select="normalize-space(.)"/></out>
        </xsl:template>
      </xsl:stylesheet>
    XSL
  end

  let(:feed) do
    <<~XML
      <feed xmlns:x="urn:x">
        <record id="1">alpha</record>
        <record id="2">beta <x:em>two</x:em></record>
      </feed>
    XML
  end

  it "transforms records from an IO source with prolog, separator and epilog" do
    sheet = Moxml::XSLT.compile(stylesheet, context: context)
    sink = StringIO.new
    result = sheet.stream_records(
      StringIO.new(feed),
      sink: sink,
      record: "record",
      prolog: "<records>",
      separator: "|",
      epilog: "</records>",
    )

    expect(result.records).to eq(2)
    expect(result.input_source).to eq(:io)
    expect(result.largest_record_bytes).to be > 0
    expect(sink.string).to eq(
      '<records><out id="1">alpha</out>|<out id="2">beta two</out></records>',
    )
    expect(result.bytes_written).to eq(sink.string.bytesize)
  end

  it "injects inherited namespace bindings and preserves prefixed names and attributes" do
    xml = '<feed xmlns="urn:feed" xmlns:pre="urn:pre"><pre:record pre:id="7">' \
          "<pre:child>x &amp; y</pre:child></pre:record></feed>"
    sheet = Moxml::XSLT.compile(<<~XSL, context: context)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      xmlns:pre="urn:pre" version="2.0">
        <xsl:template match="/"><xsl:apply-templates select="*"/></xsl:template>
        <xsl:template match="pre:record">
          <xsl:copy-of select="."/>
        </xsl:template>
      </xsl:stylesheet>
    XSL
    sink = StringIO.new
    sheet.stream_records(xml, sink: sink, record: "record")
    expect(sink.string).to include("<pre:record ")
    expect(sink.string).to include('pre:id="7"')
    expect(sink.string).to include("<pre:child>x &amp; y</pre:child>")
    reparsed = context.parse(sink.string)
    expect(Moxml::XPath.evaluate(reparsed, "string(/*/@pre:id)", { "pre" => "urn:pre" })).to eq("7")
  end

  it "accepts Regexp/Proc selectors, lazy Enumerator chunks, and module entry point" do
    chunks = Enumerator.new do |yielder|
      yielder << "<feed>"
      yielder << '<record id="a">one</record>'
      yielder << '<record id="b">two</record>'
      yielder << "</feed>"
    end
    sink = StringIO.new
    result = Moxml::XSLT.stream_records(
      stylesheet,
      chunks,
      context: context,
      sink: sink,
      record: ->(name) { name.split(":").last == "record" },
    )
    expect(result.records).to eq(2)
    expect(result.input_source).to eq(:enumerator)
    expect(sink.string).to eq('<out id="a">one</out><out id="b">two</out>')

    sink2 = StringIO.new
    sheet = Moxml::XSLT.compile(stylesheet, context: context)
    sheet.stream_records(
      feed,
      sink: sink2,
      record: /\Arecord\z/,
    )
    expect(sink2.string).to eq(
      '<out id="1">alpha</out><out id="2">beta two</out>',
    )
  end

  it "matches the whole-document transform output for a decomposable stylesheet" do
    whole_sheet = Moxml::XSLT.compile(<<~XSL, context: context)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
        <xsl:template match="/">
          <xsl:for-each select="/feed/record">
            <out id="{@id}"><xsl:value-of select="normalize-space(.)"/></out>
          </xsl:for-each>
        </xsl:template>
      </xsl:stylesheet>
    XSL
    whole = whole_sheet.apply_to_string(context.parse(feed))
      .sub(/\A<\?xml[^?]*\?>\n?/, "")
    sink = StringIO.new
    Moxml::XSLT.compile(stylesheet, context: context)
      .stream_records(feed, sink: sink, record: "record")
    expect(sink.string).to eq(whole)
  end

  it "enforces max_record_bytes as the per-record memory bound" do
    sheet = Moxml::XSLT.compile(stylesheet, context: context)
    expect do
      sheet.stream_records(
        feed,
        sink: StringIO.new,
        record: "record",
        max_record_bytes: 8,
      )
    end.to raise_error(Moxml::XsltError, /exceeds max_record_bytes/)
  end

  it "rejects unsupported source and sink objects" do
    sheet = Moxml::XSLT.compile(stylesheet, context: context)
    expect do
      sheet.stream_records(123, sink: StringIO.new, record: "record")
    end.to raise_error(ArgumentError, /source must be/)
    expect do
      sheet.stream_records(feed, sink: Object.new, record: "record")
    end.to raise_error(ArgumentError, /sink must be/)
  end
end
