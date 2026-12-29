# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 3.1 arrays" do
  let(:doc) { Moxml.new.parse("<r/>") }

  def ev(expression)
    Moxml::XPath2.evaluate(doc, expression)
  end

  it "constructs arrays with array { } and [ ]" do
    curly = ev("array { 1, 2, 3 }")
    expect(curly).to be_a(Moxml::XPath2::ArrayValue)
    expect(curly.size).to eq(3)
    expect(curly.to_a).to eq([1, 2, 3])

    square = ev("[1, 2, 3]")
    expect(square.to_a).to eq([1, 2, 3])

    expect(ev("[]").size).to eq(0)
    expect(ev("array { () }").size).to eq(0)
  end

  it "distinguishes sequence members from flattened items" do
    expect(ev("array { (1, 2) }").to_a).to eq([1, 2])
    expect(ev("[(1, 2), 3]").to_a).to eq([[1, 2], 3])
    expect(ev("array:get([(1, 2), 3], 1)")).to eq([1, 2])
    expect(ev("array:get([(1, 2), 3], 2)")).to eq(3)
  end

  it "indexes with [n] using 1-based subscripts" do
    expect(ev("let $a := [10, 20, 30] return $a[1]")).to eq(10)
    expect(ev("let $a := [10, 20, 30] return $a[2]")).to eq(20)
    expect(ev("let $a := [10, 20, 30] return $a[3]")).to eq(30)
    expect(ev("let $a := [10, 20, 30] return $a[0]")).to be_nil
    expect(ev("let $a := [10, 20, 30] return $a[4]")).to be_nil
    expect(ev("let $a := [(1, 2), 3] return $a[1]")).to eq([1, 2])
  end

  it "indexes with ?n, ?* and function calls" do
    expect(ev("let $a := [10, 20] return $a?2")).to eq(20)
    expect(ev("let $a := [10, 20] return $a?*")).to eq([10, 20])
    expect(ev("let $a := [10, 20] return $a(2)")).to eq(20)
    expect(ev("let $a := [[1, 2], [3]] return $a[2]?1")).to eq(3)
  end

  it "queries and flattens arrays" do
    expect(ev("array:size([1, 2, 3])")).to eq(3)
    expect(ev("array:get([1, 2], 2)")).to eq(2)
    expect(ev("array:flatten(([1, [2, 3]], 4))")).to eq([1, 2, 3, 4])
    expect(ev("array:flatten([1, 2])")).to eq([1, 2])
    expect(ev("array:head([1, 2])")).to eq(1)
    expect(ev("array:tail([1, 2, 3])").to_a).to eq([2, 3])
  end

  it "builds new arrays immutably" do
    expect(ev("array:append([1, 2], 3)").to_a).to eq([1, 2, 3])
    expect(ev("array:append([1, 2], (3, 4))").to_a).to eq([1, 2, [3, 4]])
    expect(ev("array:put([1, 2], 1, 9)").to_a).to eq([9, 2])
    expect(ev("array:remove([1, 2, 3], 2)").to_a).to eq([1, 3])
    expect(ev("array:remove([1, 2, 3], (1, 3))").to_a).to eq([2])
    expect(ev("array:join(([1, 2], [3]))").to_a).to eq([1, 2, 3])
    expect(ev("array:reverse([1, 2, 3])").to_a).to eq([3, 2, 1])
    expect(ev("array:subarray([1, 2, 3, 4], 2, 2)").to_a).to eq([2, 3])
    expect(ev("array:subarray([1, 2, 3, 4], 3)").to_a).to eq([3, 4])
    expect(ev("array:insert-before([1, 2], 2, 9)").to_a).to eq([1, 9, 2])
  end

  it "maps and filters arrays with function items" do
    doubled = ev("array:for-each([1, 2, 3], function($x) { $x * 2 })")
    expect(doubled).to be_a(Moxml::XPath2::ArrayValue)
    expect(doubled.to_a).to eq([2, 4, 6])
    evens = ev("array:filter([1, 2, 3, 4], function($x) { $x mod 2 = 0 })")
    expect(evens.to_a).to eq([2, 4])
  end

  it "raises for out-of-bounds array:get and array:put" do
    expect { ev("array:get([1], 2)") }
      .to raise_error(Moxml::XPath::EvaluationError, /FOAY0001/)
    expect { ev("array:get([1], 0)") }
      .to raise_error(Moxml::XPath::EvaluationError, /FOAY0001/)
    expect { ev("array:put([1], 2, 3)") }
      .to raise_error(Moxml::XPath::EvaluationError, /FOAY0001/)
    expect { ev("array:head([])") }
      .to raise_error(Moxml::XPath::EvaluationError, /FOAY0001/)
  end

  it "keeps arrays immutable" do
    expect(
      ev("let $a := [1, 2], $b := array:append($a, 3) " \
         "return (array:size($a), array:size($b))"),
    ).to eq([2, 3])
  end
end
