# frozen_string_literal: true

module Moxml
  module DTD
    # Character stream over a stack of DTD entities. Each frame is one
    # markup entity (internal subset, external subset, or an expanded
    # parameter entity). Reads expose the frame a character came from so
    # the parser can enforce the PE-nesting constraints.
    class Reader
      Frame = Struct.new(:text, :pos, :line, :column, :id, :external,
                         :base_uri, :file, :kind, :name, keyword_init: true)

      attr_reader :frames

      def initialize
        @frames = []
        @next_id = 0
      end

      def push(text, external:, base_uri: nil, file: nil, line: 1, column: 1,
               kind: :dtd, name: nil) # rubocop:disable Metrics/ParameterLists
        @next_id += 1
        frame = Frame.new(
          text: text.to_s, pos: 0, line: line, column: column,
          id: @next_id, external: external, base_uri: base_uri,
          file: file, kind: kind, name: name
        )
        @frames.push(frame)
        frame.id
      end

      def active_frame
        while (frame = @frames.last)
          return frame if frame.pos < frame.text.length

          @frames.pop
        end
        nil
      end

      def current_frame
        active_frame
      end

      def eof?
        active_frame.nil?
      end

      def frame_ids
        @frames.map(&:id)
      end

      def peek_raw
        frame = active_frame
        frame&.text&.[](frame.pos)
      end

      def peek_raw_string(length)
        return "" unless active_frame

        out = +""
        @frames.reverse_each do |frame|
          next if frame.pos >= frame.text.length

          take = [frame.text.length - frame.pos, length - out.length].min
          out << frame.text[frame.pos, take]
          break if out.length >= length
        end
        out
      end

      def starts_with_raw?(text)
        peek_raw_string(text.length) == text
      end

      def read_raw
        frame = active_frame
        return nil unless frame

        char = frame.text[frame.pos]
        frame.pos += 1
        if char == "\n"
          frame.line += 1
          frame.column = 1
        else
          frame.column += 1
        end
        [char, frame]
      end

      def consume_raw_chars(count)
        first = active_frame
        count.times { read_raw }
        first
      end

      def read_raw_string(text) # rubocop:disable Naming/PredicateMethod
        return false unless starts_with_raw?(text)

        consume_raw_chars(text.length)
        true
      end

      def location
        frame = active_frame
        unless frame
          return Location.new(line: nil, column: nil, file: nil)
        end

        Location.new(line: frame.line, column: frame.column, file: frame.file)
      end

      def frame_location(frame)
        return Location.new(line: nil, column: nil, file: nil) unless frame

        Location.new(line: frame.line, column: frame.column, file: frame.file)
      end
    end
  end
end
