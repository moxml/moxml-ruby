# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 arithmetic" do
  let(:doc) { Moxml.new.parse('<r><a n="10">5</a></r>') }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  describe "additive and multiplicative operators" do
    it "computes integer arithmetic" do
      expect(ev("1 + 2")).to eq(3)
      expect(ev("5 - 2")).to eq(3)
      expect(ev("3 * 4")).to eq(12)
      expect(ev("-3")).to eq(-3)
      expect(ev("--3")).to eq(3)
      expect(ev("+3")).to eq(3)
    end

    it "respects operator precedence" do
      expect(ev("1 + 2 * 3")).to eq(7)
      expect(ev("(1 + 2) * 3")).to eq(9)
      expect(ev("-1 + 2")).to eq(1)
    end

    it "is left-associative" do
      expect(ev("10 - 3 - 2")).to eq(5)
      expect(ev("20 div 2 div 5")).to eq(2)
    end

    it "promotes numeric types" do
      expect(ev("1 + 1.5")).to eq(2.5)
      expect(ev("1 + 1.5")).to be_a(Rational)
      expect(ev("1 + xs:double(1)")).to be_a(Float)
      expect(ev("1 + xs:double(1)")).to eq(2.0)
    end

    it "returns the empty sequence when an operand is empty" do
      expect(ev("() + 1")).to be_nil
      expect(ev("1 * ()")).to be_nil
      expect(ev("-()")).to be_nil
    end

    it "casts untyped node values to double" do
      expect(ev("(//a/@n) + 1")).to eq(11.0)
      expect(ev("xs:untypedAtomic('5') + 1")).to eq(6.0)
    end
  end

  describe "div and idiv" do
    it "returns a decimal for integer div" do
      result = ev("1 div 2")
      expect(result).to be_a(Rational)
      expect(result).to eq(0.5)
      expect(ev("4 div 2")).to eq(2)
    end

    it "returns a double for double division" do
      expect(ev("1e0 div 2")).to be_a(Float)
      expect(ev("1e0 div 2")).to eq(0.5)
      expect(ev("1e0 div 0")).to eq(Float::INFINITY)
    end

    it "raises on decimal/integer division by zero" do
      expect { ev("1 div 0") }
        .to raise_error(Moxml::XPath::EvaluationError, /FOAR0001/)
      expect { ev("1.0 div 0") }
        .to raise_error(Moxml::XPath::EvaluationError, /FOAR0001/)
    end

    it "truncates toward zero with idiv" do
      expect(ev("5 idiv 2")).to eq(2)
      expect(ev("-7 idiv 2")).to eq(-3)
      expect(ev("7 idiv 2")).to eq(3)
      expect(ev("5.5 idiv 2")).to eq(2)
    end

    it "raises for idiv by zero or non-finite doubles" do
      expect { ev("1 idiv 0") }
        .to raise_error(Moxml::XPath::EvaluationError, /FOAR0001/)
      expect { ev("xs:double('NaN') idiv 2") }
        .to raise_error(Moxml::XPath::EvaluationError, /FOAR0002/)
    end
  end

  describe "mod" do
    it "follows the sign of the dividend" do
      expect(ev("5 mod 2")).to eq(1)
      expect(ev("-5 mod 2")).to eq(-1)
      expect(ev("5 mod -2")).to eq(1)
      expect(ev("-5 mod -2")).to eq(-1)
      expect(ev("5.5 mod 2")).to eq(1.5)
    end

    it "raises on zero divisor for integer and decimal" do
      expect { ev("5 mod 0") }
        .to raise_error(Moxml::XPath::EvaluationError, /FOAR0001/)
    end
  end

  describe "type errors" do
    it "rejects non-numeric operands" do
      expect { ev("'a' + 1") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
      expect { ev("(1, 2) + 1") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end

    it "returns empty for an empty node sequence" do
      expect(ev("//missing + 1")).to be_nil
    end
  end
end
