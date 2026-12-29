# frozen_string_literal: true

require "spec_helper"
require "moxml/streaming"
require "digest/sha2"

# Adapters with a chunked SAX IO lane (the deprecated libxml adapter
# has no IO SAX parser and its SAX bridge drops attribute prefixes;
# see docs/_guides/streaming.adoc).
ADAPTERS_WITH_IO_LANE = %i[nokogiri rexml leptris].freeze

RSpec.describe Moxml::Streaming do
  let(:streaming_adapters) { ADAPTERS_WITH_IO_LANE }
  let(:comment_modes) { [false, true] }

  let(:corpus) do
    {
      "attributes and empty elements" =>
        %(<r b="2" a="1"><x/><y></y></r>),
      "attribute escaping and whitespace normalization" =>
        %(<r c="&lt;&amp;&quot;&gt;" b="x&#10;y&#9;z" a="single 'q'"/>),
      "text escaping and character references" =>
        %(<r>1 &lt; 2 &amp; 3 &gt; 0&#13; end</r>),
      "CDATA as escaped character data" =>
        %(<r>a<![CDATA[x<y & z]]>b</r>),
      "empty CDATA sections" =>
        %(<r>a<![CDATA[]]>b</r>),
      "comments and processing instructions" =>
        %(<!--lead--><r><!--inner--><?pi data?><a/></r><!--trail-->),
      "empty processing instruction data" =>
        %(<?pi?><r><?p2?></r>),
      "XML declaration and document-level misc" =>
        %(<?xml version="1.0" encoding="UTF-8"?>\n<!--c-->\n<r/>\n<?after x?>\n),
      "comment content is preserved verbatim" =>
        %(<r><!-- &amp; <stuff> --></r>),
      "namespaces and attribute namespace sort" =>
        %(<n:r xmlns:n="urn:n" xmlns:m="urn:m" z="1" a="2"><n:a m:k="v" a="1"/></n:r>),
      "default namespace transitions and undeclaration" =>
        %(<r xmlns="urn:x"><a xmlns=""><b xmlns="urn:y"/></a></r>),
      "root empty default namespace" =>
        %(<r xmlns=""/>),
      "prefix redeclaration same and changed URIs" =>
        %(<a xmlns:x="urn:1"><b xmlns:x="urn:1"/><c xmlns:x="urn:2"/></a>),
      "xml namespace attributes" =>
        %(<r xmlns:xml="http://www.w3.org/XML/1998/namespace" xml:lang="en"><s xml:space="preserve">x</s></r>),
      "nested default namespaces" =>
        %(<r xmlns="urn:a"><c:b xmlns:c="urn:c"><d xmlns="urn:d"/></c:b></r>),
      "whitespace text preserved" =>
        %(  <r>  x  <a/>  y  </r>  ),
      "UTF-8 text" =>
        %(<r>café — naïve 😀</r>),
      "deep nesting" => begin
        inner = +"leaf"
        20.downto(1) { |i| inner = %(<l#{i}>#{inner}</l#{i}>) }
        %(<r>#{inner}</r>)
      end,
    }
  end

  describe "differential parity with DOM Moxml::C14n" do
    ADAPTERS_WITH_IO_LANE.each do |adapter_name|
      context "with the #{adapter_name} adapter" do
        it "matches canonicalize and SHA-256 digest over the corpus" do
          corpus.each do |name, xml|
            comment_modes.each do |with_comments|
              expected = Moxml::C14n.canonicalize(
                xml, with_comments: with_comments
              )
              expected_digest = Digest::SHA256.hexdigest(expected)

              expect(
                described_class.canonicalize(
                  xml, with_comments: with_comments, adapter: adapter_name
                ),
              ).to eq(expected), "#{adapter_name}/#{name} string (comments=#{with_comments})"

              expect(
                described_class.canonicalize(
                  StringIO.new(xml),
                  with_comments: with_comments, adapter: adapter_name,
                ),
              ).to eq(expected), "#{adapter_name}/#{name} StringIO (comments=#{with_comments})"

              chunks = xml.chars.each_slice(11).map(&:join)
              expect(
                described_class.canonicalize(
                  chunks.to_enum,
                  with_comments: with_comments, adapter: adapter_name,
                ),
              ).to eq(expected), "#{adapter_name}/#{name} Enumerator (comments=#{with_comments})"

              expect(
                described_class.digest(
                  xml, with_comments: with_comments, adapter: adapter_name
                ),
              ).to eq(expected_digest), "#{adapter_name}/#{name} digest (comments=#{with_comments})"

              expect(
                described_class.digest(
                  StringIO.new(xml),
                  with_comments: with_comments, adapter: adapter_name,
                ),
              ).to eq(expected_digest), "#{adapter_name}/#{name} StringIO digest (comments=#{with_comments})"
            end
          end
        end
      end
    end

    it "uses the configured default adapter and accepts an explicit context" do
      xml = %(<r b="2" a="1"/>)
      expected = Moxml::C14n.canonicalize(xml)

      expect(described_class.canonicalize(xml)).to eq(expected)
      expect(
        described_class.canonicalize(
          xml, context: Moxml::Context.new(:leptris)
        ),
      ).to eq(expected)
    end

    it "streams canonical bytes to a sink without accumulating output" do
      xml = %(<?pi x?><r b="2" a="1"><a/></r>)
      expected = Moxml::C14n.canonicalize(xml)

      buffer = +""
      bytes = described_class.canonicalize(xml, sink: buffer)
      expect(buffer).to eq(expected)
      expect(bytes).to eq(expected.bytesize)

      io = StringIO.new
      bytes_io = described_class.canonicalize(xml, sink: io)
      expect(io.string).to eq(expected)
      expect(bytes_io).to eq(expected.bytesize)
    end
  end

  describe "streaming behavior" do
    let(:item_xml) do
      %(<item id="00001"><name>record 00001</name><description>#{'x' * 150}</description></item>)
    end

    let(:large_xml) do
      %(<catalog>#{item_xml * 2000}</catalog>)
    end

    let(:chunks) { large_xml.scan(/.{1,4096}/m) }

    it "consumes lazy chunks incrementally and writes bounded output chunks" do
      expected = Moxml::C14n.canonicalize(large_xml)
      expected_digest = Digest::SHA256.hexdigest(expected)

      streaming_adapters.each do |adapter_name|
        pulled = 0
        sink_writes = []
        pulled_at_first_write = nil
        sink = Object.new
        sink.define_singleton_method(:write) do |chunk|
          pulled_at_first_write ||= pulled
          sink_writes << chunk
          chunk.bytesize
        end
        source = Enumerator.new do |yielder|
          chunks.each do |chunk|
            pulled += 1
            yielder << chunk
          end
        end

        bytes = described_class.canonicalize(
          source, sink: sink, adapter: adapter_name
        )

        expect(bytes).to eq(expected.bytesize), adapter_name.to_s
        expect(sink_writes.join).to eq(expected), adapter_name.to_s
        expect(sink_writes.length).to be > 5, adapter_name.to_s
        expect(sink_writes.map(&:bytesize).max).to be <= 16_384 + 1024,
                                                   adapter_name.to_s
        expect(pulled_at_first_write).to be_positive, adapter_name.to_s
        expect(pulled_at_first_write).to be < chunks.length,
                                         adapter_name.to_s
        expect(pulled).to eq(chunks.length), adapter_name.to_s

        digest_source = Enumerator.new do |yielder|
          chunks.each { |chunk| yielder << chunk }
        end
        expect(
          described_class.digest(digest_source, adapter: adapter_name),
        ).to eq(expected_digest), adapter_name.to_s
      end
    end

    it "does not retain canonical output in digest mode" do
      writer = Moxml::Streaming::C14nWriter.new(digest: true)
      expect(writer.output).to be_nil
      expect { writer.hexdigest }.not_to raise_error
      expect(writer.bytes_written).to eq(0)
    end
  end

  describe Moxml::Streaming::ChunkReader do
    it "reads chunks lazily with IO#read semantics" do
      chunks = Enumerator.new do |yielder|
        yielder << "abc"
        yielder << "def"
        yielder << "ghi"
      end
      reader = described_class.new(chunks)

      expect(reader.read(2)).to eq("ab")
      expect(reader.chunks_pulled).to eq(1)
      expect(reader.read(5)).to eq("cdefg")
      expect(reader.read(100)).to eq("hi")
      expect(reader.read(1)).to be_nil
      expect(reader.eof?).to be true
      expect(reader.read).to eq("")
    end

    it "reads lines through REXML's separator contract" do
      reader = described_class.new(["<r><a>1", "</a><b>2</b>", "</r>"].to_enum)
      expect(reader.readline(">")).to eq("<r>")
      expect(reader.readline(">")).to eq("<a>")
      expect(reader.readline(">")).to eq("1</a>")
      expect(reader.readline(">")).to eq("<b>")
      expect(reader.readline(">")).to eq("2</b>")
      expect(reader.readline(">")).to eq("</r>")
      expect(reader.readline(">")).to be_nil
    end

    it "does not split multi-byte characters across read boundaries" do
      reader = described_class.new(["café"].to_enum)
      expect(reader.read(4)).to eq("caf")
      expect(reader.read(2)).to eq("é")
      expect(reader.read(1)).to be_nil
    end
  end

  describe "error paths" do
    let(:malformed) { "<r><a></r>" }

    it "raises Moxml::ParseError for malformed XML in every input form" do
      streaming_adapters.each do |adapter_name|
        expect do
          described_class.canonicalize(malformed, adapter: adapter_name)
        end.to raise_error(Moxml::ParseError), "#{adapter_name} string"

        expect do
          described_class.canonicalize(
            StringIO.new(malformed), adapter: adapter_name
          )
        end.to raise_error(Moxml::ParseError), "#{adapter_name} IO"

        expect do
          described_class.digest(
            [malformed[0, 4], malformed[4..]].to_enum,
            adapter: adapter_name,
          )
        end.to raise_error(Moxml::ParseError), "#{adapter_name} Enumerator"
      end
    end

    it "rejects unsupported sources and sinks" do
      expect { described_class.digest(123) }
        .to raise_error(ArgumentError, /source must be/)
      expect { described_class.canonicalize("<r/>", sink: Object.new) }
        .to raise_error(ArgumentError, /sink must respond/)
    end

    it "does not emit trailing newline or wrap output after an error" do
      expect do
        described_class.canonicalize("<r><?pi x?></wrong>")
      end.to raise_error(Moxml::ParseError)
    end
  end
end
