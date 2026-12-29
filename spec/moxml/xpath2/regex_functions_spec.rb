# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 regex functions" do
  let(:doc) { Moxml.new.parse("<r/>") }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  describe "matches()" do
    it "matches unanchored patterns" do
      expect(ev("matches('abc123', '[0-9]+')")).to be(true)
      expect(ev("matches('abc', '[0-9]+')")).to be(false)
      expect(ev("matches('', '^$')")).to be(true)
    end

    it "anchors with ^ and $ only at the string edges" do
      expect(ev("matches('abc', '^abc$')")).to be(true)
      expect(ev("matches('xabc', '^abc$')")).to be(false)
      expect(ev("matches('abcx', '^abc$')")).to be(false)
    end

    it "supports the i, m, s and x flags" do
      expect(ev("matches('ABC', 'abc', 'i')")).to be(true)
      expect(ev("matches('a\nb', 'a.b')")).to be(false)
      expect(ev("matches('a\nb', 'a.b', 's')")).to be(true)
      expect(ev("matches('a\nb', '^b$', 'm')")).to be(true)
      expect(ev("matches('a\nb', '^b$')")).to be(false)
      expect(ev("matches('abc', 'a b c', 'x')")).to be(true)
    end

    it "supports Unicode property blocks through the XSD aliases" do
      expect(ev("matches('α', '\\p{IsGreek}+')")).to be(true)
      expect(ev("matches('a', '\\p{IsGreek}+')")).to be(false)
      expect(ev("matches('a', '\\p{L}')")).to be(true)
    end

    it "raises FORX0001 for invalid flags and FORX0002 for invalid patterns" do
      expect { ev("matches('a', 'a', 'q')") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORX0001/)
      expect { ev("matches('a', '[')") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORX0002/)
    end
  end

  describe "replace()" do
    it "replaces all matches" do
      expect(ev("replace('a1b2', '[0-9]', 'X')")).to eq("aXbX")
      expect(ev("replace('abc', 'z', 'X')")).to eq("abc")
    end

    it "supports group references and escapes in the replacement" do
      expect(ev("replace('abc123', '([a-z]+)([0-9]+)', '$2$1')")).to eq("123abc")
      expect(ev("replace('a1', '([0-9])', '<$1>')")).to eq("a<1>")
      expect(ev("replace('a', 'a', '\\$')")).to eq("$")
      expect(ev("replace('a', 'a', '\\\\')")).to eq("\\")
    end

    it "raises FORX0003 for zero-length-matching patterns" do
      expect { ev("replace('abc', 'a*', 'x')") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORX0003/)
    end

    it "raises FORX0004 for invalid replacement strings" do
      expect { ev("replace('abc', 'a', '\\x')") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORX0004/)
      expect { ev("replace('abc', 'a', '$x')") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORX0004/)
    end
  end

  describe "tokenize()" do
    it "splits on pattern matches preserving empty tokens" do
      expect(ev("tokenize('a,b,c', ',')")).to eq(%w[a b c])
      expect(ev("tokenize('a,,b', ',')")).to eq(["a", "", "b"])
      expect(ev("tokenize('a1b2c', '[0-9]')")).to eq(%w[a b c])
    end

    it "returns the empty sequence for empty input" do
      expect(ev("tokenize('', ',')")).to be_nil
    end

    it "raises FORX0003 for zero-length-matching patterns" do
      expect { ev("tokenize('abc', ',*')") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORX0003/)
    end
  end

  it "rejects non-string pattern arguments" do
    expect { ev("matches('a', 1)") }
      .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
  end
end
