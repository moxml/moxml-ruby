# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::HtmlSerializer do
  def token_stream(html_tokens)
    html_tokens
  end

  it "serializes start/end tags, attributes and escaping" do
    tokens = [
      ["StartTag", "http://www.w3.org/1999/xhtml", "span",
       [{ "namespace" => nil, "name" => "title", "value" => 'test "with" &quot;' }]],
      ["Characters", "a<b>&c"],
      ["EndTag", "http://www.w3.org/1999/xhtml", "span"],
    ]
    expect(described_class.serialize(token_stream(tokens)))
      .to eq(%(<span title='test "with" &amp;quot;'>a&lt;b&gt;&amp;c</span>))
  end

  it "serializes void, doctype, comment and rcdata tokens" do
    expect(described_class.serialize([
                                       ["Doctype", "HTML"],
                                       ["EmptyTag", "img", {}],
                                       ["Comment", "note"],
                                       ["StartTag", "http://www.w3.org/1999/xhtml", "script", {}],
                                       ["Characters", "a<b>"],
                                     ])).to eq("<!DOCTYPE HTML><img><!--note--><script>a<b>")
  end

  it "omits optional tags by default" do
    tokens = [
      ["StartTag", "http://www.w3.org/1999/xhtml", "html", {}],
      ["StartTag", "http://www.w3.org/1999/xhtml", "body", {}],
      ["StartTag", "http://www.w3.org/1999/xhtml", "p", {}],
      ["Characters", "hi"],
      ["EndTag", "http://www.w3.org/1999/xhtml", "p"],
      ["EndTag", "http://www.w3.org/1999/xhtml", "body"],
      ["EndTag", "http://www.w3.org/1999/xhtml", "html"],
    ]
    expect(described_class.serialize(tokens)).to eq("<p>hi")
    expect(described_class.serialize(tokens, omit_optional_tags: false))
      .to eq("<html><body><p>hi</p></body></html>")
  end

  it "supports whitespace collapsing and meta charset injection" do
    tokens = [["Characters", " a \t b "]]
    expect(described_class.serialize(tokens, strip_whitespace: true)).to eq(" a b ")
    head = [
      ["StartTag", "http://www.w3.org/1999/xhtml", "head", {}],
      ["EndTag", "http://www.w3.org/1999/xhtml", "head"],
    ]
    expect(described_class.serialize(head, encoding: "utf-8", inject_meta_charset: true))
      .to eq("<meta charset=utf-8>")
  end

  it "escapes attribute values and chooses quote characters" do
    attr = ->(value) { [{ "namespace" => nil, "name" => "title", "value" => value }] }
    expect(described_class.serialize(
             [["EmptyTag", "img", attr.call("foo<bar")]],
           )).to eq("<img title=foo&lt;bar>")
    expect(described_class.serialize(
             [["EmptyTag", "img", attr.call('foo"bar')]],
           )).to eq(%(<img title='foo"bar'>))
  end
end
