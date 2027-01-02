# frozen_string_literal: true

require "spec_helper"

# Native document expand_empty (libleptris 1.9.95+ / binding ext
# serialize face): documents expand empty elements in the engine when
# the load-time probe finds the ext field honored, skipping the Ruby
# normalizer's full-output "/>" probe and regex rewrite. Output must
# stay byte-identical to the normalizer across literal regions,
# attributes, declarations, indentation, encoding and non-ASCII
# fallback, and unsupported bindings must keep the old path.
RSpec.describe "leptris native document expand_empty" do
  let(:ctx) { Moxml.new(:leptris) }
  let(:serialize) { Moxml::Adapter::Leptris::Serialize }

  before do
    skip "leptris not installed" unless Moxml::Adapter.available?(:leptris)
  end

  it "expands empty elements in parsed documents" do
    doc = ctx.parse(
      %(<?xml version="1.0"?><root id="1"><empty/><nested><leaf a="x"/></nested></root>),
    )

    expect(doc.to_xml).to eq(
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" \
      "<root id=\"1\"><empty></empty><nested><leaf a=\"x\"></leaf>" \
      "</nested></root>\n",
    )
  end

  it "keeps CDATA, comments and PIs literal while expanding elements" do
    doc = ctx.parse(
      %(<root><!-- <keep/> --><a/><b x="/>"><!-- <d/> --></b><?pi <p/>?></root>),
    )

    expect(doc.to_xml).to eq(
      "<root><!-- <keep/> --><a></a><b x=\"/&gt;\">" \
      "<!-- <d/> --></b><?pi <p/>?></root>\n",
    )
  end

  it "honors indent and indent_text on created documents" do
    doc = ctx.build do |x|
      x.root do
        x.a
        x.b { x.c }
      end
    end

    expect(doc.to_xml(indent: 2)).to eq(
      "<root>\n  <a></a>\n  <b>\n    <c></c>\n  </b>\n</root>\n",
    )
    expect(doc.to_xml(indent: 2, indent_text: "  ")).to eq(
      "<root>\n    <a></a>\n    <b>\n        <c></c>\n    </b>\n</root>\n",
    )
    expect(doc.to_xml(indent: 2, indent_text: "  ", expand_empty: false))
      .to eq(
        "<root>\n    <a/>\n    <b>\n        <c/>\n    </b>\n</root>\n",
      )
  end

  it "keeps declaration and encoding output byte-identical" do
    doc = ctx.parse(%(<?xml version="1.0"?><root><a/></root>))

    expect(doc.to_xml(encoding: "UTF-8")).to eq(
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" \
      "<root><a></a></root>\n",
    )
    expect(doc.to_xml(encoding: "ISO-8859-1")).to eq(
      "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?>\n" \
      "<root><a></a></root>\n",
    )
  end

  it "matches the Ruby normalizer for non-ASCII element names" do
    doc = ctx.parse("<root><é/><aé/><a/></root>")

    expect(doc.to_xml(indent: 2, indent_text: "  ")).to eq(
      "<root>\n    <é/>\n    <aé></a>\n    <a></a>\n</root>\n",
    )
    expect(doc.to_xml(indent: 2, indent_text: "  ", declaration: false))
      .to eq(
        "<root>\n    <é/>\n    <aé></a>\n    <a></a>\n</root>\n",
      )

    built = ctx.build do |x|
      x.root do
        x.a
        x.send(:é)
      end
    end
    expect(built.to_xml).to eq("<root>\n  <a></a>\n  <é/>\n</root>\n")
    expect(built.to_xml(indent: 2, indent_text: "  ")).to eq(
      "<root>\n    <a></a>\n    <é/>\n</root>\n",
    )
  end

  it "skips the Ruby normalizer when the engine expands natively" do
    skip "requires native document expand support" unless
      serialize::DOCUMENT_EXPAND_EMPTY

    doc = ctx.parse("<r><a/><!-- <keep/> --></r>")

    expect(Moxml::Adapter::Leptris).not_to receive(:normalize_serialization)
    expect(doc.to_xml).to eq("<r><a></a><!-- <keep/> --></r>\n")
    expect(doc.to_xml(indent: 2, indent_text: "  ")).to eq(
      "<r>\n    <a></a>\n    <!-- <keep/> -->\n</r>\n",
    )
  end

  it "falls back to the Ruby normalizer without native expand support" do
    stub_const("#{serialize.name}::DOCUMENT_EXPAND_EMPTY", false)
    stub_const("#{serialize.name}::DOCUMENT_EXPAND_EMPTY_NATIVE_FAST", false)
    stub_const("#{serialize.name}::ELEMENT_UNIT_EXPAND_EMPTY", false)

    doc = ctx.parse("<r><a/><!-- <keep/> --></r>")

    expect(Moxml::Adapter::Leptris).to receive(:normalize_serialization)
      .twice.and_call_original
    expect(doc.to_xml).to eq("<r><a></a><!-- <keep/> --></r>\n")
    expect(doc.to_xml(indent: 2, indent_text: "  ")).to eq(
      "<r>\n    <a></a>\n    <!-- <keep/> -->\n</r>\n",
    )
  end
end
