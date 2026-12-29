# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 numeric functions" do
  let(:doc) { Moxml.new.parse("<r/>") }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  it "computes abs preserving type" do
    expect(ev("abs(-3)")).to eq(3)
    expect(ev("abs(-3)")).to be_a(Integer)
    expect(ev("abs(-1.5)")).to eq(1.5)
    expect(ev("abs(-1.5)")).to be_a(Rational)
    expect(ev("abs(-2e0)")).to eq(2.0)
    expect(ev("abs(-2e0)")).to be_a(Float)
    expect(ev("abs(())")).to be_nil
  end

  it "computes floor and ceiling preserving type" do
    expect(ev("floor(2.7)")).to eq(2)
    expect(ev("ceiling(2.1)")).to eq(3)
    expect(ev("floor(-2.1)")).to eq(-3)
    expect(ev("ceiling(-2.1)")).to eq(-2)
    expect(ev("floor(2e0)")).to eq(2.0)
    expect(ev("floor(xs:double('NaN'))")).to be_nan
  end

  it "rounds with tier-up ties for round()" do
    expect(ev("round(2.5)")).to eq(3)
    expect(ev("round(2.4)")).to eq(2)
    expect(ev("round(-2.5)")).to eq(-2)
    expect(ev("round(-2.4)")).to eq(-2)
    expect(ev("round(1.235, 2)")).to eq(1.24)
    expect(ev("round(1250, -2)")).to eq(1300)
    expect(ev("round(1234, -2)")).to eq(1200)
    expect(ev("round(())")).to be_nil
  end

  it "rounds ties to even with round-half-to-even()" do
    expect(ev("round-half-to-even(2.5)")).to eq(2)
    expect(ev("round-half-to-even(3.5)")).to eq(4)
    expect(ev("round-half-to-even(1.245, 2)")).to eq(1.24)
    expect(ev("round-half-to-even(1.235, 2)")).to eq(1.24)
    expect(ev("round-half-to-even(1250, -2)")).to eq(1200)
  end

  it "finds min and max with numeric promotion" do
    expect(ev("min((3, 1, 2))")).to eq(1)
    expect(ev("max((3, 1, 2))")).to eq(3)
    expect(ev("min((1, 2.5))")).to eq(1)
    expect(ev("min((1, 2.5))")).to be_a(Rational)
    expect(ev("max(('a', 'b', 'c'))")).to eq("c")
    expect(ev("min(())")).to be_nil
    expect(ev("max(())")).to be_nil
    expect { ev("min((1, 'a'))") }
      .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
  end

  it "sums sequences with type promotion" do
    expect(ev("sum((1, 2, 3))")).to eq(6)
    expect(ev("sum((1, 2.5))")).to eq(3.5)
    expect(ev("sum((1e0, 2))")).to eq(3.0)
    expect(ev("sum(())")).to eq(0)
    expect(ev("sum((), 5)")).to eq(5)
    expect { ev("sum(('a', 'b'))") }
      .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
  end

  it "averages sequences" do
    expect(ev("avg((1, 2, 3))")).to eq(2)
    expect(ev("avg((1, 2))")).to eq(1.5)
    expect(ev("avg((1, 2))")).to be_a(Rational)
    expect(ev("avg((1e0, 2e0))")).to eq(1.5)
    expect(ev("avg((1e0, 2e0))")).to be_a(Float)
    expect(ev("avg(())")).to be_nil
  end
end
