# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 3.0/3.1 higher-order features" do
  let(:doc) { Moxml.new.parse("<r><a>1</a><a>2</a></r>") }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  describe "inline functions" do
    it "creates and calls function items" do
      expect(ev("let $f := function($x) { $x * 2 } return $f(21)")).to eq(42)
      expect(ev("(function($x, $y) { $x + $y })(2, 3)")).to eq(5)
      expect(ev("function() { 7 }()")).to eq(7)
    end

    it "captures variables in closures" do
      expect(ev("let $k := 10 return (function($x) { $x + $k })(5)")).to eq(15)
    end

    it "checks arity at call time" do
      expect { ev("let $f := function($x) { $x } return $f(1, 2)") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end

    it "checks typed parameters and return types" do
      expect(
        ev("let $f := function($x as xs:integer) as xs:integer { $x + 1 } return $f(1)"),
      ).to eq(2)
      expect do
        ev("let $f := function($x as xs:integer) { $x } return $f('a')")
      end.to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
      expect do
        ev("let $f := function($x) as xs:integer { 'a' } return $f(1)")
      end.to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end

    it "reports function-arity()" do
      expect(ev("function-arity(function($x, $y) { $x })")).to eq(2)
    end
  end

  describe "arrow operator" do
    it "passes the left operand as the first argument" do
      expect(ev("'abc' => upper-case()")).to eq("ABC")
      expect(ev("'a-b-c' => substring-before('-')")).to eq("a")
      expect(ev("(1 to 3) => count()")).to eq(3)
    end

    it "supports additional arguments" do
      expect(ev("'abc' => substring(2, 2)")).to eq("bc")
      expect(ev("(1, 2, 3) => reverse()")).to eq([3, 2, 1])
    end

    it "chains" do
      expect(ev("'  hi  ' => normalize-space() => upper-case()")).to eq("HI")
    end

    it "calls function items by variable or expression" do
      expect(ev("let $f := function($x) { $x * 2 } return 5 => $f()")).to eq(10)
      expect(ev("5 => (function($x) { $x + 1 })()")).to eq(6)
    end
  end

  describe "simple map operator" do
    it "evaluates the right side for each item" do
      expect(ev("(1, 2, 3) ! (. * 2)")).to eq([2, 4, 6])
      expect(ev("(1, 2, 3) ! xs:string(.)")).to eq(%w[1 2 3])
    end

    it "provides position and last context" do
      expect(ev("('a', 'b', 'c') ! (position() || ':' || .)"))
        .to eq(["1:a", "2:b", "3:c"])
      expect(ev("(1 to 3) ! last()")).to eq([3, 3, 3])
    end

    it "concatenates results from paths" do
      expect(ev("//a ! string(.)")).to eq(%w[1 2])
    end
  end

  describe "higher-order sequence functions" do
    it "implements for-each and filter" do
      expect(ev("for-each((1, 2, 3), function($x) { $x * 2 })")).to eq([2, 4, 6])
      expect(ev("filter((1, 2, 3, 4), function($x) { $x mod 2 = 0 })"))
        .to eq([2, 4])
    end

    it "implements fold-left and fold-right" do
      expect(ev("fold-left((1, 2, 3), 0, function($a, $b) { $a + $b })")).to eq(6)
      expect(
        ev("fold-right(('a', 'b', 'c'), '', function($a, $b) { $a || $b })"),
      ).to eq("abc")
    end

    it "implements apply" do
      expect(ev("apply(function($a, $b) { $a - $b }, [10, 3])")).to eq(7)
    end
  end
end
