# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 string functions" do
  let(:doc) { Moxml.new.parse("<r><a>  hello   world  </a><a>AbC</a></r>") }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  it "concatenates with concat" do
    expect(ev("concat('a', 'b', 'c')")).to eq("abc")
    expect(ev("concat('a', (), 1, true())")).to eq("a1true")
    expect { ev("concat('a')") }.to raise_error(Moxml::XPath::FunctionError)
  end

  it "joins sequences with string-join" do
    expect(ev("string-join(('a', 'b', 'c'), '-')")).to eq("a-b-c")
    expect(ev("string-join(('a', 'b'), '')")).to eq("ab")
    expect(ev("string-join(('a', 'b'))")).to eq("ab")
    expect(ev("string-join((), ',')")).to eq("")
    expect { ev("string-join((1, 2), ',')") }
      .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
  end

  it "computes string-length in characters" do
    expect(ev("string-length('abc')")).to eq(3)
    expect(ev("string-length('héllo')")).to eq(5)
    expect(ev("string-length(())")).to eq(0)
    expect(ev("string-length(//a[1])")).to eq(17)
  end

  it "normalizes whitespace" do
    expect(ev("normalize-space('  a  b \t c \n')")).to eq("a b c")
    expect(ev("normalize-space(//a[1])")).to eq("hello world")
    expect(ev("normalize-space(())")).to eq("")
  end

  it "changes case" do
    expect(ev("upper-case('aBc')")).to eq("ABC")
    expect(ev("lower-case('aBc')")).to eq("abc")
    expect(ev("upper-case(())")).to eq("")
    expect(ev("lower-case(//a[2])")).to eq("abc")
  end

  it "translates characters" do
    expect(ev("translate('bar', 'abc', 'ABC')")).to eq("BAr")
    expect(ev("translate('abc', 'abc', 'A')")).to eq("A")
    expect(ev("translate('abc', '', 'x')")).to eq("abc")
  end

  it "tests containment and prefixes/suffixes" do
    expect(ev("contains('abc', 'b')")).to be(true)
    expect(ev("contains('abc', '')")).to be(true)
    expect(ev("contains('', 'a')")).to be(false)
    expect(ev("starts-with('abc', 'ab')")).to be(true)
    expect(ev("starts-with('abc', 'bc')")).to be(false)
    expect(ev("ends-with('abc', 'bc')")).to be(true)
    expect(ev("ends-with('abc', 'ab')")).to be(false)
    expect(ev("ends-with((), ())")).to be(true)
  end

  it "extracts substrings before and after a separator" do
    expect(ev("substring-before('a-b-c', '-')")).to eq("a")
    expect(ev("substring-after('a-b-c', '-')")).to eq("b-c")
    expect(ev("substring-before('abc', 'x')")).to eq("")
    expect(ev("substring-after('abc', 'x')")).to eq("")
    expect(ev("substring-before('abc', '')")).to eq("")
    expect(ev("substring-after('abc', '')")).to eq("abc")
  end

  it "extracts substrings with 2.0 rounding" do
    expect(ev("substring('12345', 2, 3)")).to eq("234")
    expect(ev("substring('12345', 2)")).to eq("2345")
    expect(ev("substring('12345', 1.5, 2.6)")).to eq("234")
    expect(ev("substring('12345', 0, 3)")).to eq("12")
    expect(ev("substring('12345', -1, 3)")).to eq("1")
    expect(ev("substring('12345', 1, 0)")).to eq("")
    expect(ev("substring((), 1, 3)")).to eq("")
    expect(ev("substring('12345', 5, 2)")).to eq("5")
  end

  it "converts values with string()" do
    expect(ev("string(1)")).to eq("1")
    expect(ev("string(1.5)")).to eq("1.5")
    expect(ev("string(xs:double(1))")).to eq("1")
    expect(ev("string(true())")).to eq("true")
    expect(ev("string(())")).to eq("")
    expect(ev("string(//a[1])")).to eq("  hello   world  ")
    expect { ev("string(map {})") }
      .to raise_error(Moxml::XPath::EvaluationError, /FOTY0014/)
  end

  it "atomizes sequences with data()" do
    expect(ev("data(//a[2])")).to eq("AbC")
    expect(ev("data((1, 2))")).to eq([1, 2])
    expect(ev("data(())")).to be_nil
  end

  it "rejects non-string arguments where xs:string is required" do
    expect { ev("upper-case(1)") }
      .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    expect { ev("contains(1, 'a')") }
      .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
  end

  it "converts values with number()" do
    expect(ev("number('12.5')")).to eq(12.5)
    expect(ev("number(' 42 ')")).to eq(42.0)
    expect(ev("number(true())")).to eq(1.0)
    expect(ev("number(())")).to be_nan
    expect(ev("number('abc')")).to be_nan
  end
end
