# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 sequences" do
  let(:doc) { Moxml.new.parse("<r><a id='1'>x</a><a id='2'>y</a><b>3</b></r>") }

  def ev(expression)
    Moxml::XPath2.evaluate_sequence(doc, expression)
  end

  describe "constructors and operators" do
    it "builds sequences with the comma operator" do
      expect(ev("(1, 2, 3)")).to eq([1, 2, 3])
      expect(ev("(1, (2, 3), ())")).to eq([1, 2, 3])
      expect(ev("()")).to eq([])
    end

    it "flattens nested sequences" do
      expect(ev("((1, 2), (3, (4, 5)))")).to eq([1, 2, 3, 4, 5])
    end

    it "builds integer ranges with to" do
      expect(ev("1 to 4")).to eq([1, 2, 3, 4])
      expect(ev("4 to 1")).to eq([])
      expect(ev("(1 to 2, 4 to 5)")).to eq([1, 2, 4, 5])
      expect(ev("() to 3")).to eq([])
    end

    it "rejects non-integer range operands" do
      expect { ev("1.5 to 3") }
        .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    end

    it "keeps sequence order through parenthesized predicates" do
      expect(ev("(3, 1, 2)[2]")).to eq([1])
      expect(ev("(1 to 5)[. gt 3]")).to eq([4, 5])
    end

    it "evaluates numeric predicates against position" do
      expect(ev("(10, 20, 30)[2]")).to eq([20])
      expect(ev("(10, 20, 30)[2.0]")).to eq([20])
      expect(ev("(10, 20, 30)[0]")).to eq([])
      expect(ev("(10, 20, 30)[last()]")).to eq([30])
    end

    it "evaluates boolean predicates over atomics" do
      expect(ev("(1, 2, 3)[position() mod 2 = 0]")).to eq([2])
    end

    it "raises when a predicate's EBV is undefined" do
      expect { ev("(1, 2, 3)[(1, 2)]") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0006/)
    end
  end

  describe "sequence functions" do
    it "counts, tests emptiness and existence" do
      expect(ev("count((1, 2, 3))")).to eq([3])
      expect(ev("count(())")).to eq([0])
      expect(ev("empty(())")).to eq([true])
      expect(ev("empty((1))")).to eq([false])
      expect(ev("exists(())")).to eq([false])
      expect(ev("exists((0))")).to eq([true])
      expect(ev("exists(//a)")).to eq([true])
    end

    it "reverses sequences" do
      expect(ev("reverse((1, 2, 3))")).to eq([3, 2, 1])
      expect(ev("reverse(())")).to eq([])
    end

    it "removes duplicate atomic values" do
      expect(ev("distinct-values((1, 2, 1, 3, 2))")).to eq([1, 2, 3])
      expect(ev('distinct-values(("a", "b", "a"))')).to eq(%w[a b])
      expect(ev("distinct-values((1, 1.0))")).to eq([1])
      expect(ev("distinct-values(())")).to eq([])
    end

    it "finds value positions with index-of" do
      expect(ev("index-of((10, 20, 10), 10)")).to eq([1, 3])
      expect(ev("index-of((10, 20), 30)")).to eq([])
      expect(ev('index-of(("a", "b"), "b")')).to eq([2])
    end

    it "inserts sequences before a position" do
      expect(ev("insert-before((1, 2, 3), 2, 9)")).to eq([1, 9, 2, 3])
      expect(ev("insert-before((1, 2), 1, (7, 8))")).to eq([7, 8, 1, 2])
      expect(ev("insert-before((1, 2), 99, 9)")).to eq([1, 2, 9])
      expect(ev("insert-before((1, 2), 0, 9)")).to eq([9, 1, 2])
    end

    it "removes a position" do
      expect(ev("remove((1, 2, 3), 2)")).to eq([1, 3])
      expect(ev("remove((1, 2), 99)")).to eq([1, 2])
      expect(ev("remove((1, 2), 0)")).to eq([1, 2])
    end

    it "takes subsequences with 1-based rounded positions" do
      expect(ev("subsequence((1, 2, 3, 4, 5), 2, 3)")).to eq([2, 3, 4])
      expect(ev("subsequence((1, 2, 3, 4, 5), 2)")).to eq([2, 3, 4, 5])
      expect(ev("subsequence((1, 2, 3), 1.5, 2.6)")).to eq([2, 3])
      expect(ev("subsequence((1, 2, 3), 0, 2)")).to eq([1])
    end

    it "enforces cardinality helpers" do
      expect(ev("zero-or-one((1))")).to eq([1])
      expect(ev("zero-or-one(())")).to eq([])
      expect { ev("zero-or-one((1, 2))") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0003/)
      expect(ev("one-or-more((1, 2))")).to eq([1, 2])
      expect { ev("one-or-more(())") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0004/)
      expect(ev("exactly-one(1)")).to eq([1])
      expect { ev("exactly-one(())") }
        .to raise_error(Moxml::XPath::EvaluationError, /FORG0005/)
    end

    it "takes head and tail" do
      expect(ev("head((1, 2, 3))")).to eq([1])
      expect(ev("head(())")).to eq([])
      expect(ev("tail((1, 2, 3))")).to eq([2, 3])
      expect(ev("tail((1))")).to eq([])
    end

    it "compares deep-equal on atomics, nodes and function items" do
      expect(ev("deep-equal((1, 2), (1, 2))")).to eq([true])
      expect(ev("deep-equal((1, 2), (2, 1))")).to eq([false])
      expect(ev("deep-equal((1, 2), (1, 3))")).to eq([false])
      expect(ev("deep-equal(xs:double('NaN'), xs:double('NaN'))")).to eq([true])
      expect(ev("deep-equal(//a, //a)")).to eq([true])
      expect(ev("deep-equal(//a[1], //a[2])")).to eq([false])
      expect(ev('deep-equal(map {"a": 1}, map {"a": 1})')).to eq([true])
      expect(ev('deep-equal(map {"a": 1}, map {"a": 2})')).to eq([false])
      expect(ev("deep-equal([1, 2], [1, 2])")).to eq([true])
      expect(ev("deep-equal([1, 2], [2, 1])")).to eq([false])
    end
  end
end
