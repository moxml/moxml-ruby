# frozen_string_literal: true

require "spec_helper"

RSpec.describe "XPath 2.0 date, time and duration functions" do
  let(:doc) { Moxml.new.parse("<r/>") }

  def ev(expression, **options)
    Moxml::XPath2.evaluate(doc, expression, {}, **options)
  end

  it "provides a stable current-dateTime() and injectable clock" do
    injected = Time.utc(2024, 5, 6, 7, 8, 9)
    expect(ev("current-dateTime() eq current-dateTime()", current_datetime: injected))
      .to be(true)
    expect(ev("current-dateTime()", current_datetime: injected))
      .to eq(DateTime.new(2024, 5, 6, 7, 8, 9, "+00:00"))
    expect(ev("current-date()", current_datetime: injected))
      .to eq(Date.new(2024, 5, 6))
    expect(ev("current-time()", current_datetime: injected).hour).to eq(7)
    expect(ev("current-dateTime()")).to be_a(DateTime)
    expect(ev("current-date()")).to be_a(Date)
  end

  it "reports the implicit timezone" do
    tz = ev("implicit-timezone()", current_datetime: Time.new(2024, 1, 1, 0, 0, 0, "+02:00"))
    expect(tz).to be_a(Moxml::XPath2::Duration)
    expect(tz.seconds).to eq(7200)
    expect(ev("implicit-timezone() instance of xs:dayTimeDuration")).to be(true)
  end

  it "extracts date parts" do
    expect(ev("year-from-date(xs:date('2020-03-15'))")).to eq(2020)
    expect(ev("month-from-date(xs:date('2020-03-15'))")).to eq(3)
    expect(ev("day-from-date(xs:date('2020-03-15'))")).to eq(15)
    expect(ev("timezone-from-date(xs:date('2020-03-15'))")).to be_a(Moxml::XPath2::Duration)
    expect(ev("year-from-date(())")).to be_nil
  end

  it "extracts dateTime parts" do
    expr = "xs:dateTime('2020-03-15T10:20:30.5+02:00')"
    expect(ev("year-from-dateTime(#{expr})")).to eq(2020)
    expect(ev("month-from-dateTime(#{expr})")).to eq(3)
    expect(ev("day-from-dateTime(#{expr})")).to eq(15)
    expect(ev("hours-from-dateTime(#{expr})")).to eq(10)
    expect(ev("minutes-from-dateTime(#{expr})")).to eq(20)
    expect(ev("seconds-from-dateTime(#{expr})")).to eq(30.5)
    expect(ev("timezone-from-dateTime(#{expr})").seconds).to eq(7200)
  end

  it "extracts time parts" do
    expect(ev("hours-from-time(xs:time('10:20:30'))")).to eq(10)
    expect(ev("minutes-from-time(xs:time('10:20:30'))")).to eq(20)
    expect(ev("seconds-from-time(xs:time('10:20:30'))")).to eq(30)
  end

  it "extracts positive duration parts" do
    duration = "xs:duration('P1Y2M3DT4H5M6S')"
    expect(ev("years-from-duration(#{duration})")).to eq(1)
    expect(ev("months-from-duration(#{duration})")).to eq(2)
    expect(ev("days-from-duration(#{duration})")).to eq(3)
    expect(ev("hours-from-duration(#{duration})")).to eq(4)
    expect(ev("minutes-from-duration(#{duration})")).to eq(5)
    expect(ev("seconds-from-duration(#{duration})")).to eq(6)
  end

  it "extracts negative duration parts with sign" do
    duration = "xs:duration('-P1Y2M3DT4H5M6S')"
    expect(ev("years-from-duration(#{duration})")).to eq(-1)
    expect(ev("months-from-duration(#{duration})")).to eq(-2)
    expect(ev("days-from-duration(#{duration})")).to eq(-3)
    expect(ev("hours-from-duration(#{duration})")).to eq(-4)
    expect(ev("minutes-from-duration(#{duration})")).to eq(-5)
    expect(ev("seconds-from-duration(#{duration})")).to eq(-6)
  end

  it "supports duration subtypes and comparison" do
    duration = ev("xs:duration('P1Y2M')")
    expect(duration.months).to eq(14)
    expect(duration.to_s).to eq("P1Y2M")
    expect(ev("xs:duration('P1Y') = xs:duration('P12M')")).to be(true)
    expect(ev("xs:duration('PT1H') = xs:duration('PT60M')")).to be(true)
    expect(ev("xs:dayTimeDuration('PT1H') lt xs:dayTimeDuration('PT2H')")).to be(true)
    expect(ev("xs:yearMonthDuration('P1M') lt xs:yearMonthDuration('P2M')")).to be(true)
    expect { ev("xs:duration('PT1H') lt xs:duration('PT2H')") }
      .to raise_error(Moxml::XPath::EvaluationError, /XPTY0004/)
    expect(ev("xs:yearMonthDuration('P1Y') eq xs:yearMonthDuration('P12M')")).to be(true)
  end

  it "compares dates and dateTimes across timezones" do
    expect(ev("xs:dateTime('2020-01-01T10:00:00Z') eq xs:dateTime('2020-01-01T12:00:00+02:00')"))
      .to be(true)
    expect(ev("xs:date('2020-01-01') lt xs:date('2020-01-02')")).to be(true)
    expect(ev("xs:date('2020-01-01') eq xs:date('2020-01-01')")).to be(true)
    expect(ev("xs:time('10:00:00') lt xs:time('11:00:00')")).to be(true)
  end

  it "rejects casting invalid temporal values" do
    expect { ev("xs:date('2020-02-30')") }
      .to raise_error(Moxml::XPath::EvaluationError, /FORG0001/)
    expect { ev("xs:dateTime('not-a-date')") }
      .to raise_error(Moxml::XPath::EvaluationError, /FORG0001/)
    expect { ev("xs:duration('P')") }
      .to raise_error(Moxml::XPath::EvaluationError, /FORG0001/)
    expect { ev("xs:duration('1Y')") }
      .to raise_error(Moxml::XPath::EvaluationError, /FORG0001/)
  end
end
