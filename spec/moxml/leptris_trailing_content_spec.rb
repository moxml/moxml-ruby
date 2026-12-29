# frozen_string_literal: true

require "spec_helper"
require "benchmark"

# Trailing-content detection for the leptris recover lane (#852): a
# non-strict parse refuses input with content after the root element
# (rootless document, reason on parse_errors). The check answers from
# the tail when the document ends in its root's close — the well-formed
# shape, which used to pay a full-buffer Ruby tag walk (~30x the parse
# of a 10 MB document) — and falls back to the forward scan for
# everything else.
RSpec.describe "leptris trailing-content detection" do
  let(:context) { Moxml.new(:leptris) }

  def recovery_error?(xml)
    doc = context.parse(xml, strict: false)
    doc.root.nil? && doc.parse_errors.any?
  end

  describe "well-formed documents pass the tail check" do
    [
      "<r>x</r>",
      "<r>x</r>  \n\t",
      "<r>x</r><!-- trailing comment -->",
      "<r>x</r><?pi data?>",
      "<r>x</r>  <!-- c -->  <?pi?>  ",
      "<r/>",
      "<r/> <!-- c -->",
      "  \n<r/>",
      %(<?xml version="1.0"?>\n<r/>),
      "<!DOCTYPE r><r></r>",
      %(<!DOCTYPE r [<!ENTITY e "x">]><r></r>),
      "<!-- lead --><r/><!-- trail -->",
      "<r><c></c></r>",
      "<r><r></r></r>",
      "<r><c/></r>",
      %(<r a="x>y"/>),
      "<r></r >",
      "<r><!-- </r> --></r>",
      "<r><![CDATA[</r>]]></r>",
      # The pre-scans walk bytes (getbyte); ASCII delimiters never occur
      # inside a UTF-8 continuation byte, and multibyte content must not
      # shift the scan off the tag boundary.
      "<r>中文</r>",
      "<r>中文</r>  <!-- 尾 -->",
      %(<r a="中>文" b='ü>ö'>中文</r>),
      "<!-- 首 --><r>中文</r>",
      "<r>中文<!-- c>d --></r>",
    ].each do |xml|
      it "accepts #{xml.inspect} in recover mode" do
        doc = context.parse(xml, strict: false)
        expect(doc.root).not_to be_nil
        expect(doc.parse_errors).to be_empty
      end
    end
  end

  describe "content after the root element is refused" do
    [
      "<r>x</r>trailing",
      "<r>x</r>trailing <",
      "<r>x</r><b/>",
      "<r/>text",
      "<r></r></r>",
      "<r></r>text</r>",
      "<r></r><r></r>",
      "<r>中文</r>尾巴",
    ].each do |xml|
      it "refuses #{xml.inspect} in recover mode" do
        doc = context.parse(xml, strict: false)
        expect(doc.root).to be_nil
        expect(doc.parse_errors).to include(
          "leptris parse: extra content after the root element",
        )
      end
    end
  end

  describe "cost on large documents (#852)" do
    it "adds no full-document scan to a non-strict parse" do
      xml = +"<root>"
      3000.times do |i|
        xml << %(<item id="#{i}"><name>v#{i}</name></item>)
      end
      xml << "</root>"
      context.parse(xml, readonly: true, strict: false)

      strict = AllocationHelper.count_allocations do
        context.parse(xml, readonly: true)
      end
      recover = AllocationHelper.count_allocations do
        context.parse(xml, readonly: true, strict: false)
      end
      # The forward tag walk allocated ~250,000 objects on this input;
      # the tail check adds a handful.
      expect(recover).to be < strict + 500
    end
  end

  describe "pre-scan loops allocate no per-byte strings (#868)" do
    it "escapes a bare ampersand without a String#[] per byte or per tag" do
      block = +"<record><name>Café — résumé 日本語</name>" \
               "<note>a &amp; b</note></record>"
      xml = +"<registry><introduction>A & B</introduction>"
      xml << block while xml.bytesize < 100_000
      xml << "</registry>"
      context.parse(xml, strict: false) # warm

      allocations = AllocationHelper.count_allocations do
        context.parse(xml, strict: false)
      end
      # The pre-scan used to allocate one 1-char String per byte plus a
      # slice per tag guard (~110,000 objects on this input); the byte
      # walk now allocates only around the bare ampersands.
      expect(allocations).to be < 20_000
    end

    it "keeps the bare-ampersand scan linear when the only amp is early" do
      xml = +"<registry><intro>A & B</intro>"
      8000.times do |i|
        xml << %(<item id="#{i}"><name>v#{i}</name></item>)
      end
      xml << "</registry>"
      context.parse(xml, strict: false) # warm

      seconds = Benchmark.realtime { context.parse(xml, strict: false) }
      # ~0.03s measured with the forward-only cursor; a lookup restarted
      # from each tag rescanned to the document end (0.36s here on the
      # same machine, quadratic). Bound leaves ~50x headroom.
      expect(seconds).to be < 2.0
    end
  end
end
