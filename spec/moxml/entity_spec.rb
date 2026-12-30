# frozen_string_literal: true

# Processing model §Parsing (normative): pinned here.

require "spec_helper"

RSpec.describe Moxml::Entity do
  describe ".preprocess_entities" do
    it "marks non-standard entities and leaves the five standard ones" do
      marked = described_class.preprocess_entities("a &copy; b &amp; c &lt;")
      expect(marked).to include(described_class.reference_marker("copy"))
      expect(marked).to include("&amp;")
      expect(marked).to include("&lt;")
    end

    it "keys every marker to its entity name" do
      marked = described_class.preprocess_entities("a &copy; b &copy; c &nbsp;")

      references = marked.scan(described_class::MARKER_RE)
      expect(references.map { |tag, name| [name, tag] })
        .to all(satisfy { |(name, tag)| tag == described_class.tag(name) })
      expect(references.map(&:last)).to eq(%w[copy copy nbsp])
    end

    it "returns the input untouched when it contains no ampersand" do
      input = "plain text"
      expect(described_class.preprocess_entities(input)).to equal(input)
    end

    it "always returns UTF-8" do
      binary = "caf\xC3\xA9 &copy;".b
      result = described_class.preprocess_entities(binary)
      expect(result.encoding).to eq(Encoding::UTF_8)
    end

    it "returns an empty string for nil" do
      expect(described_class.preprocess_entities(nil)).to eq("")
    end

    it "marks entities in character data that resembles markup" do
      text = "<!--&copy;--> <![CDATA[&trade;]]> <?p &reg;?>"
      marked = described_class.preprocess_entities(text)
      expect(marked.scan(described_class::MARKER).size).to eq(3)
      expect(described_class.restore_entities(marked)).to eq(text)
    end
  end

  describe ".preprocess_with_marker_flag" do
    def marker(name)
      described_class.reference_marker(name)
    end

    {
      "a CDATA section" => "<![CDATA[A&trade; B]]>",
      "a multi-line CDATA section" => "<![CDATA[A\n&trade;\n]] > B]]>",
      "a comment" => "<!-- A&trade; B -->",
      "a processing instruction" => "<?p A&trade; B?>",
      "an unterminated CDATA section" => "<![CDATA[A&trade; B",
      "an unterminated comment" => "<!-- A&trade; B",
      "an unterminated processing instruction" => "<?p A&trade; B",
    }.each do |description, construct|
      it "returns the input unmarked when the only entity is in #{description}" do
        input = "<a>#{construct}"
        processed, marked = described_class.preprocess_with_marker_flag(input)
        expect(processed).to equal(input)
        expect(marked).to be(false)
      end

      it "marks an entity before #{description}, not inside it" do
        processed, marked = described_class.preprocess_with_marker_flag(
          "<a>&copy;#{construct}",
        )
        expect(processed).to eq("<a>#{marker('copy')}#{construct}")
        expect(marked).to be(true)
      end
    end

    it "yields a document key only when it mints a marker" do
      calls = 0
      provided = lambda do
        calls += 1
        "doc-key"
      end
      processed, marked = described_class.preprocess_with_marker_flag(
        "<a>plain &amp; text</a>", &provided
      )
      expect(processed).to eq("<a>plain &amp; text</a>")
      expect(marked).to be(false)
      expect(calls).to be_zero

      processed, marked = described_class.preprocess_with_marker_flag(
        "<a>&copy;</a>", &provided
      )
      expect(calls).to eq(1)
      expect(marked).to be(true)
      expect(processed).to eq(
        "<a>#{described_class.reference_marker('copy', 'doc-key')}</a>",
      )
    end

    it "marks entities between and after literal constructs" do
      processed, marked = described_class.preprocess_with_marker_flag(
        '<a b="&reg;"><![CDATA[&trade;]]>&copy;<!--&trade;-->&nbsp;&amp;</a>',
      )
      expect(processed).to eq(
        "<a b=\"#{marker('reg')}\"><![CDATA[&trade;]]>#{marker('copy')}" \
        "<!--&trade;-->#{marker('nbsp')}&amp;</a>",
      )
      expect(marked).to be(true)
    end

    it "ends a literal construct at its own terminator only" do
      processed, = described_class.preprocess_with_marker_flag(
        "<a><![CDATA[<!-- &trade; ]]>&copy;<!-- <![CDATA[ &trade; -->&reg;</a>",
      )
      expect(processed).to eq(
        "<a><![CDATA[<!-- &trade; ]]>#{marker('copy')}" \
        "<!-- <![CDATA[ &trade; -->#{marker('reg')}</a>",
      )
    end

    it "marks every entity in a DOCTYPE internal subset" do
      processed, marked = described_class.preprocess_with_marker_flag(
        %(<!DOCTYPE a [<!ENTITY e "x&trade;"><!-- don't &copy; ]> --><?p &reg;?>]><a/>),
      )
      expect(processed).to eq(
        %(<!DOCTYPE a [<!ENTITY e "x#{marker('trade')}"><!-- don't #{marker('copy')} ]> -->) +
        %(<?p #{marker('reg')}?>]><a/>),
      )
      expect(marked).to be(true)
    end

    it "does not open a comment from a quoted value in a DOCTYPE" do
      processed, = described_class.preprocess_with_marker_flag(
        %(<!DOCTYPE a [<!ENTITY o "<!-- ">]><a>&nbsp;<!-- &trade; --></a>),
      )
      expect(processed).to eq(
        %(<!DOCTYPE a [<!ENTITY o "<!-- ">]><a>#{marker('nbsp')}<!-- &trade; --></a>),
      )
    end
  end

  describe ".decode_entities" do
    it "decodes numeric and standard named references in one pass" do
      expect(described_class.decode_entities("&#65;&#x42;&amp;&lt;"))
        .to eq("AB&<")
    end

    it "preserves invalid numeric codepoints verbatim" do
      expect(described_class.decode_entities("&#0;&#xD800;")).to eq("&#0;&#xD800;")
    end

    it "skips strings without ampersands" do
      input = "plain"
      expect(described_class.decode_entities(input)).to equal(input)
    end
  end

  describe ".restore_entities" do
    it "maps markers back to named references" do
      restored = described_class.restore_entities(
        "a#{described_class.reference_marker('copy')}b",
      )
      expect(restored).to eq("a&copy;b")
    end

    it "restores markers a native serializer rendered as character references" do
      serialized = described_class.reference_marker("copy")
        .sub(described_class::MARKER, "&#xFFFC;&#xFEFF;")
      expect(described_class.restore_entities("a#{serialized}b")).to eq("a&copy;b")
    end

    # GHSA-rxc2-66gj-vrmx: a marker in untrusted data carries no valid
    # tag, so it never turns into a reference the input did not contain.
    it "leaves an unkeyed marker in data as literal text" do
      input = "a#{described_class::MARKER}evil;b"

      expect(described_class.restore_entities(input)).to eq(input)
    end

    it "leaves a marker whose tag does not verify for its name as literal text" do
      forged = "#{described_class::MARKER}#{described_class.tag('nbsp')}evil;"

      expect(described_class.restore_entities(forged)).to eq(forged)
    end

    it "returns marker-free strings without a regex pass" do
      input = "no markers here"
      expect(described_class.restore_entities(input)).to equal(input)
    end
  end

  describe Moxml::Entity::Reference do
    it "round-trips as a serialized entity reference" do
      expect(described_class.new("copy").to_xml).to eq("&copy;")
    end

    it "compares by name" do
      reference = described_class.new("copy")
      expect(reference).to eq(described_class.new("copy"))
      expect(reference).not_to eq(described_class.new("nbsp"))
    end
  end
end
