# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 comparisons" do
  let(:doc) { Moxml.new.parse('<r><a id="1" n="10">x</a><a id="2" n="20">y</a><b/></r>') }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  describe "general comparisons" do
    it "compares atoms" do
      expect(ev("1 = 1")).to be(true)
      expect(ev("1 != 2")).to be(true)
      expect(ev("1 < 2")).to be(true)
      expect(ev("2 <= 2")).to be(true)
      expect(ev("3 > 2")).to be(true)
      expect(ev("2 >= 3")).to be(false)
    end

    it "is existential over sequences" do
      expect(ev("(1, 2, 3) = 2")).to be(true)
      expect(ev("(1, 2, 3) = 9")).to be(false)
      expect(ev("(1, 2) != 2")).to be(true)
      expect(ev("(1, 2) != (1, 2)")).to be(true)
      expect(ev("(1, 2) < 2")).to be(true)
    end

    it "returns false for an empty operand" do
      expect(ev("() = 1")).to be(false)
      expect(ev("() != 1")).to be(false)
      expect(ev("() < 1")).to be(false)
    end

    it "casts untyped node values to the other operand's type" do
      expect(ev("//a[1]/@n = 10")).to be(true)
      expect(ev("//a[1]/@n = '10'")).to be(true)
      expect(ev("//a[2]/@n > 15")).to be(true)
      expect(ev("//a/@id = '2'")).to be(true)
    end

    it "promotes numeric types" do
      expect(ev("1 = 1.0")).to be(true)
      expect(ev("xs:decimal(1) = xs:double(1)")).to be(true)
      expect(ev("xs:double('NaN') = xs:double('NaN')")).to be(false)
      expect(ev("xs:double('NaN') != xs:double('NaN')")).to be(true)
    end

    it "raises on incomparable types" do
      expect { ev("1 = 'a'") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
      expect { ev("true() = 1") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end

    it "compares dates and booleans" do
      expect(ev("xs:date('2020-01-01') < xs:date('2021-01-01')")).to be(true)
      expect(ev("true() > false()")).to be(true)
      expect(ev("xs:dateTime('2020-01-01T10:00:00Z') = xs:dateTime('2020-01-01T12:00:00+02:00')")).to be(true)
    end
  end

  describe "value comparisons" do
    it "compares single atomic values" do
      expect(ev("1 eq 1")).to be(true)
      expect(ev("1 ne 2")).to be(true)
      expect(ev("1 lt 2")).to be(true)
      expect(ev("2 le 2")).to be(true)
      expect(ev("3 gt 2")).to be(true)
      expect(ev("3 ge 4")).to be(false)
      expect(ev("'a' eq 'a'")).to be(true)
      expect(ev("'a' lt 'b'")).to be(true)
    end

    it "returns the empty sequence when an operand is empty" do
      expect(ev("() eq 1")).to be_nil
      expect(ev("1 eq ()")).to be_nil
    end

    it "raises on multi-item operands" do
      expect { ev("(1, 2) eq 1") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end

    it "casts untyped node values to string" do
      expect(ev('//a[1]/@id eq "1"')).to be(true)
      expect { ev("//a[1]/@n eq 10") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end

    it "compares values of compatible numeric types" do
      expect(ev("1 eq 1.0")).to be(true)
      expect(ev("xs:decimal(1) eq 1")).to be(true)
      expect(ev("xs:double('NaN') eq xs:double('NaN')")).to be(false)
    end
  end

  describe "node comparisons" do
    it "tests node identity with is" do
      expect(ev("//a[1] is //a[1]")).to be(true)
      expect(ev("//a[1] is //a[2]")).to be(false)
      expect(ev("//a[1]/@id is //a[1]/@id")).to be(true)
    end

    it "orders nodes with << and >>" do
      expect(ev("//a[1] << //a[2]")).to be(true)
      expect(ev("//a[2] << //a[1]")).to be(false)
      expect(ev("//a[2] >> //a[1]")).to be(true)
      expect(ev("//a[1] >> //a[1]")).to be(false)
    end

    it "returns the empty sequence for empty operands" do
      expect(ev("//missing is //a[1]")).to be_nil
      expect(ev("//a[1] << //missing")).to be_nil
    end

    it "requires single-node operands" do
      expect { ev("//a is //a[1]") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
      expect { ev("1 is //a[1]") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end
  end

  describe "effective boolean value" do
    it "follows the 2.0 rules" do
      expect(ev("boolean(())")).to be(false)
      expect(ev("boolean((1))")).to be(true)
      expect(ev("boolean((0))")).to be(false)
      expect(ev("boolean(('x'))")).to be(true)
      expect(ev("boolean((''))")).to be(false)
      expect(ev("boolean((//a))")).to be(true)
      expect(ev("boolean(false())")).to be(false)
    end

    it "rejects sequences of multiple atomics" do
      expect { ev("boolean((1, 2))") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0006/)
      expect { ev("boolean(map {})") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0006/)
    end
  end
end
