# frozen_string_literal: true

module Moxml
  module Streaming
    # Lazy IO adapter over an Enumerator of XML chunks.
    #
    # Implements the read/readline/eof? surface the chunked SAX IO
    # lanes use (libxml2 via Nokogiri, the leptris binding, REXML's
    # IOSource), pulling chunks from the enumerator only as the parser
    # asks for bytes. No full-input buffer is allocated unless a
    # non-streaming adapter calls `read` without a length.
    class ChunkReader
      # Number of chunks pulled from the enumerator so far.
      attr_reader :chunks_pulled

      # @param chunks [Enumerator] lazy enumerator yielding XML String chunks
      def initialize(chunks)
        @enumerator = chunks.respond_to?(:next) ? chunks : chunks.to_enum
        @buffer = +""
        @eof = false
        @chunks_pulled = 0
      end

      # IO#read semantics; +length+ nil materializes the remaining
      # chunks (only hit by non-streaming adapters).
      def read(length = nil, outbuf = nil)
        if length.nil?
          pull_chunk until @eof
          result = @buffer
          @buffer = +""
          return outbuf ? outbuf.replace(result) : result
        end
        if length.zero?
          empty = +""
          return outbuf ? outbuf.replace(empty) : empty
        end

        fill_to(length)
        return nil if @buffer.empty? && @eof

        result = take_bytes(length)
        outbuf ? outbuf.replace(result) : result
      end

      # IO#readline semantics used by REXML's IOSource; reads through
      # the separator (defaults to the record separator).
      def readline(separator = $/)
        separator = $/ if separator.nil?
        if separator.is_a?(String)
          loop do
            index = @buffer.index(separator)
            return take_chars(index + separator.length) if index

            break if @eof

            pull_chunk
          end
        else
          pull_chunk until @eof
        end
        return nil if @buffer.empty?

        take_chars(@buffer.length)
      end

      def eof?
        @eof && @buffer.empty?
      end

      # The caller owns the underlying source; closing this wrapper is
      # a no-op.
      def close
        nil
      end

      def external_encoding
        Encoding::UTF_8
      end

      def binmode
        self
      end

      def set_encoding(*_args)
        self
      end

      # Minimal IO position surface for REXML's error line reporting
      # (IOSource#current_line); lazy chunks cannot be rewound, so the
      # reported line degrades to 0 without masking the parse error.
      def pos
        0
      end

      def lineno
        0
      end

      def rewind
        0
      end

      def seek(_offset, _whence = IO::SEEK_SET)
        0
      end

      private

      def fill_to(length)
        pull_chunk while @buffer.bytesize < length && !@eof
      end

      def pull_chunk
        loop do
          return false if @eof

          begin
            chunk = @enumerator.next
            @chunks_pulled += 1
            chunk = chunk.to_s
            next if chunk.empty?

            @buffer << chunk
            return true
          rescue StopIteration
            @eof = true
            return false
          end
        end
      end

      def take_bytes(length)
        if length >= @buffer.bytesize
          result = @buffer
          @buffer = +""
          return result
        end

        take = length
        take -= 1 while take.positive? && !@buffer.byteslice(0, take).valid_encoding?
        take = @buffer.each_char.first.bytesize if take.zero?
        result = @buffer.byteslice(0, take)
        @buffer = @buffer.byteslice(take..) || +""
        result
      end

      def take_chars(count)
        @buffer.slice!(0, count)
      end
    end
  end
end
