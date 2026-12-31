# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::HtmlEncoding do
  it "sniffs BOMs before transport or meta" do
    expect(described_class.sniff("\xEF\xBB\xBF<meta charset='iso8859-2'>".b))
      .to eq("utf-8")
    expect(described_class.sniff("\xFF\xFE<\x00".b)).to eq("utf-16le")
    expect(described_class.sniff("\xFE\xFF\x00<".b)).to eq("utf-16be")
  end

  it "honours transport encoding over meta and defaults to windows-1252" do
    expect(described_class.sniff("<meta charset='utf-8'>", transport_encoding: "iso-8859-2"))
      .to eq("iso-8859-2")
    expect(described_class.sniff("<p>no meta</p>")).to eq("windows-1252")
  end

  it "prescans meta charset and http-equiv declarations" do
    expect(described_class.sniff('<meta charset="iso8859-2">')).to eq("iso-8859-2")
    expect(described_class.sniff("<meta charset=iso8859-2>")).to eq("iso-8859-2")
    expect(described_class.sniff(%(<meta http-equiv="Content-Type" content="text/html; charset=euc-jp">)))
      .to eq("euc-jp")
    expect(described_class.sniff('<meta charset="utf-8"><meta charset="iso-8859-2">'))
      .to eq("utf-8")
  end

  it "maps UTF-16 meta labels to utf-8 and unknown labels to the default" do
    expect(described_class.sniff('<meta charset="UTF-16">')).to eq("utf-8")
    expect(described_class.sniff('<meta charset="UTF-16BE">')).to eq("utf-8")
    expect(described_class.sniff('<meta charset="bogus">')).to eq("windows-1252")
  end

  it "skips comments and observes the 1024-byte prescan limit" do
    commented = '<!-- <meta charset="iso8859-2"> --><meta charset="euc-jp">'
    expect(described_class.sniff(commented)).to eq("euc-jp")
    late = "<!-- #{'x' * 1100} --><meta charset=\"iso8859-2\">"
    expect(described_class.sniff(late)).to eq("windows-1252")
  end

  it "decodes bytes to UTF-8 and strips a matching BOM" do
    expect(described_class.decode("\xEF\xBB\xBFcaf\xC3\xA9".b)).to eq("café")
    expect(described_class.decode("<p>\x93hi\x94</p>".b)).to eq("<p>“hi”</p>")
  end
end
