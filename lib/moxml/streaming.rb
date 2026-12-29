# frozen_string_literal: true

module Moxml
  # Bounded-memory streaming XML operations over the SAX event stream.
  #
  # `Moxml::C14n` canonicalizes a DOM (or an XML string through a DOM);
  # this module renders the same Inclusive C14N 1.0 canonical form and
  # its SHA-256 digest while consuming SAX events, holding only the
  # open-element namespace scope stack and a fixed-size output buffer.
  #
  # == Inputs
  #
  # A `source` may be:
  #
  # * a `String` of XML (already in memory);
  # * an IO-like object (`respond_to?(:read)`, e.g. `File`, `StringIO`) —
  #   streamed through the adapter's chunked SAX IO lane where one
  #   exists (see below);
  # * a lazy `Enumerator` of XML chunks — wrapped in {ChunkReader} and
  #   consumed chunk-by-chunk by the streaming adapter.
  #
  # == Adapter support
  #
  # * `:leptris` — `Leptris::XML::SAX::Parser#parse_io` (4096-byte
  #   chunks): bounded memory.
  # * `:nokogiri` — `Nokogiri::XML::SAX::Parser#parse_io` (libxml2 SAX
  #   IO callback, ~4000-byte chunks): bounded memory.
  # * `:rexml` — `REXML::Parsers::StreamParser` over the IO source
  #   (`readline(">")` chunks): bounded by the largest tag/text token,
  #   not the document size.
  # * `:libxml` (deprecated) — no IO SAX constructor in libxml-ruby;
  #   the base fallback reads the source whole before parsing
  #   (not bounded).
  #
  # Adapters without a chunked lane inherit `Adapter::Base#sax_parse_io`,
  # which reads the IO whole and delegates to `sax_parse`; only the
  # adapters above stream.
  #
  # == Example
  #
  #   Moxml::Streaming.digest(File.open("big.xml"))       # => hex SHA-256
  #   Moxml::Streaming.canonicalize(io, sink: File.open("out.xml", "w"))
  #
  #   chunks = Enumerator.new { |y| ... }                 # lazy chunks
  #   Moxml::Streaming.digest(chunks, adapter: :leptris)
  module Streaming
    autoload :C14nWriter, "moxml/streaming/c14n_writer"
    autoload :ChunkReader, "moxml/streaming/chunk_reader"

    class << self
      # Streams the Inclusive C14N 1.0 canonical form of `source`.
      #
      # Without a +sink+ the canonical form is accumulated in a String
      # and returned (the caller asked for the whole output). With
      # +sink+ (responding to #write or #<<) canonical bytes are
      # written incrementally and the number of bytes written is
      # returned; no full copy of the output is retained.
      #
      # @param source [String, IO, Enumerator] XML input
      # @param sink [#write, #<<, nil] canonical byte destination
      # @param with_comments [Boolean] include comment nodes
      # @param context [Moxml::Context, nil] explicit context
      # @param adapter [Symbol, String, nil] adapter name when no
      #   context is given
      # @return [String, Integer] canonical String, or bytes written
      def canonicalize(source, sink: nil, with_comments: false,
                       context: nil, adapter: nil)
        writer = C14nWriter.new(sink: sink, with_comments: with_comments)
        run(source, context || Moxml::Context.new(adapter), writer)
        writer.finish
        sink ? writer.bytes_written : writer.output
      end

      # Streams the Inclusive C14N 1.0 canonical form of `source` into an
      # incremental SHA-256 digest.
      #
      # @param source [String, IO, Enumerator] XML input
      # @param with_comments [Boolean] include comment nodes
      # @param context [Moxml::Context, nil] explicit context
      # @param adapter [Symbol, String, nil] adapter name when no
      #   context is given
      # @return [String] lowercase hex SHA-256 of the canonical form
      def digest(source, with_comments: false, context: nil, adapter: nil)
        writer = C14nWriter.new(digest: true, with_comments: with_comments)
        run(source, context || Moxml::Context.new(adapter), writer)
        writer.finish
        writer.hexdigest
      end

      private

      def run(source, context, writer)
        case source
        when String
          context.sax_parse(source, writer)
        when Enumerator
          context.sax_parse_io(ChunkReader.new(source), writer)
        else
          unless source.respond_to?(:read)
            raise ArgumentError,
                  "source must be a String, an IO-like object or a lazy " \
                  "Enumerator of chunks (got #{source.class})"
          end

          context.sax_parse_io(source, writer)
        end
      end
    end
  end
end
