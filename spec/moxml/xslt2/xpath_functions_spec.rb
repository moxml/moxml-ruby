# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 functions added for XSLT" do
  let(:doc) { Moxml.new.parse(%(<r xmlns:p="urn:p"><a/></r>)) }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  it "formats numbers with picture strings" do
    expect(ev(%{format-number(1234.5, "#,##0.00")})).to eq("1,234.50")
    expect(ev(%{format-number(1.5, "#.##")})).to eq("1.5")
    expect(ev(%{format-number(0, "#.##")})).to eq("0")
    expect(ev(%{format-number(0.5, "0%")})).to eq("50%")
    expect(ev(%{format-number(-1234.5, "#,##0.00;(#,##0.00)")})).to eq("(1,234.50)")
    expect(ev(%{format-number(12.3, "00000.00")})).to eq("00012.30")
  end

  it "formats NaN and infinity with the decimal-format tokens" do
    expect(ev("format-number(xs:double('NaN'), '0.0')")).to eq("NaN")
    expect(ev("format-number(xs:double('INF'), '0.0')")).to eq("Infinity")
    expect(ev("format-number(xs:double('-INF'), '0.0')")).to eq("-Infinity")
  end

  it "raises for an unknown named decimal format" do
    expect { ev(%(format-number(1, "0", "missing"))) }
      .to raise_error(Moxml::XPath::FunctionError, /FODF1280/)
  end

  it "formats dates and times with picture strings" do
    expect(ev(%(format-date(xs:date("2026-12-30"), "[Y0001]-[M01]-[D01]"))))
      .to eq("2026-12-30")
    expect(ev(%(format-date(xs:date("2026-12-30"), "[D1o] [MNn,3-3] [Y]"))))
      .to eq("30th Dec 2026")
    expect(ev(%(format-time(xs:time("09:05:07"), "[h1]:[m01] [P]"))))
      .to eq("9:05 am")
    expect(ev(%(format-dateTime(xs:dateTime("2026-12-30T14:05:09.5Z"), "[H01]:[m01]:[s01].[f001] [Z]"))))
      .to eq("14:05:09.500 Z")
  end

  it "compares and converts strings and code points" do
    expect(ev("compare('a', 'b')")).to eq(-1)
    expect(ev("compare((), 'b')")).to eq(-1)
    expect(ev("compare((), ())")).to be_nil
    expect(ev("codepoint-equal('a', 'a')")).to be(true)
    expect(ev("codepoints-to-string((72, 105))")).to eq("Hi")
    expect(ev("string-to-codepoints('Hi')")).to eq([72, 105])
  end

  it "encodes URIs in the three XPath escaping modes" do
    expect(ev("encode-for-uri('a b&c')")).to eq("a%20b%26c")
    expect(ev("iri-to-uri('http://example.com/a b')")).to eq("http://example.com/a%20b")
    expect(ev("escape-html-uri('a b<c>')")).to eq("a b<c>")
    expect(ev("default-collation()"))
      .to eq("http://www.w3.org/2005/xpath-functions/collation/codepoint")
  end

  it "resolves URIs against the interpreter base URI" do
    interpreter = Moxml::XPath2::Interpreter.new(base_uri: "/docs/style/main.xsl")
    ast = Moxml::XPath2::Parser.parse("resolve-uri('inc.xsl')", version: 2.0)
    result = interpreter.evaluate(ast, nil)
    expect(Moxml::XPath2.export(result)).to eq("/docs/style/inc.xsl")
    static = Moxml::XPath2::Parser.parse("static-base-uri()", version: 2.0)
    expect(Moxml::XPath2.export(interpreter.evaluate(static, nil)))
      .to eq("/docs/style/main.xsl")
    expect(ev(%(resolve-uri('c.xsl', 'http://example.com/a/b.xsl'))))
      .to eq("http://example.com/a/c.xsl")
  end

  it "answers namespace and nilled queries over elements" do
    expect(ev("in-scope-prefixes(/*)")).to include("p", "xml")
    expect(ev("namespace-uri-for-prefix('p', /*)")).to eq("urn:p")
    expect(ev("namespace-uri-for-prefix('q', /*)")).to be_nil
    expect(ev("nilled(/*)")).to be(false)
  end
end
