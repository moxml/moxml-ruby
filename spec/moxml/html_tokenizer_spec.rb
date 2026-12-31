# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::HtmlTokenizer do
  it "tokenizes tags, attributes, comments, doctype and data" do
    tokens = described_class.tokenize(
      "<!DOCTYPE html><p a=\"1\" b='2' c=3>hi &amp; bye<!-- c --></p>",
    )
    expect(tokens).to eq([
                           ["DOCTYPE", "html", nil, nil, true],
                           ["StartTag", "p", { "a" => "1", "b" => "2", "c" => "3" }],
                           ["Character", "hi & bye"],
                           ["Comment", " c "],
                           ["EndTag", "p"],
                         ])
  end

  it "handles self-closing tags, duplicate attributes and case folding" do
    tokens = described_class.tokenize("<DIV X=1 x=2 />")
    expect(tokens).to eq([["StartTag", "div", { "x" => "1" }, true]])
    # first attribute wins for duplicate names
    expect(described_class.tokenize("<x x=1 x=2>")).to eq([["StartTag", "x", { "x" => "1" }]])
  end

  it "decodes named and numeric character references with legacy rules" do
    expect(described_class.tokenize("&not;it &notit &#x41; &#128;"))
      .to eq([["Character", "\u00ACit \u00ACit A \u20AC"]])
  end

  it "supports the RCDATA, RAWTEXT, script, plaintext and CDATA initial states" do
    expect(described_class.tokenize("a<b>&amp;</x>", state: "RCDATA state", last_start_tag: "x"))
      .to eq([["Character", "a<b>&"], ["EndTag", "x"]])
    expect(described_class.tokenize("<x>y</x>", state: "RAWTEXT state", last_start_tag: "x"))
      .to eq([["Character", "<x>y"], ["EndTag", "x"]])
    expect(described_class.tokenize("a]]>b", state: "CDATA section state"))
      .to eq([["Character", "ab"]])
    expect(described_class.tokenize("</plaintext>&x", state: "PLAINTEXT state"))
      .to eq([["Character", "</plaintext>&x"]])
  end

  it "emits comments, bogus comments and malformed doctype correctness flags" do
    expect(described_class.tokenize("<?pi?><!foo>")).to eq([
                                                             ["Comment", "?pi?"],
                                                             ["Comment", "foo"],
                                                           ])
    expect(described_class.tokenize("<!DOCTYPE>")).to eq([["DOCTYPE", nil, nil, nil, false]])
    expect(described_class.tokenize("<!DOCTYPE html>")).to eq([["DOCTYPE", "html", nil, nil, true]])
  end

  it "applies optional XML infoset coercion" do
    expect(described_class.tokenize("a\uFFFFb\fc", xml_coercion: true))
      .to eq([["Character", "a\uFFFDb c"]])
    expect(described_class.tokenize("<!-- a -- b -->", xml_coercion: true))
      .to eq([["Comment", " a - - b "]])
  end
end
