# frozen_string_literal: true

module Moxml
  module XSLT2
    # Formats the number list produced by xsl:number with a picture
    # string ("1", "01", "a", "A", "i", "I", "w", "W", "1.1.1",
    # "(1)"), grouping separators and ordinals.
    module Numbering
      TOKEN_CHAR = /[0-9aAiIwW]/

      module_function

      def format(numbers, picture, grouping_separator: "", grouping_size: 0,
                 ordinal: false)
        prefix, tokens, separators, suffix = parse_picture(picture.to_s)
        formatted = numbers.each_with_index.map do |number, index|
          token = tokens[[index, tokens.length - 1].min]
          format_one(number.to_i, token,
                     grouping_separator: grouping_separator,
                     grouping_size: grouping_size.to_i,
                     ordinal: ordinal)
        end
        out = prefix.dup
        formatted.each_with_index do |text, index|
          out << separators[[index - 1, separators.length - 1].min].to_s if index.positive?
          out << text
        end
        out << suffix
        out
      end

      def parse_picture(picture)
        return ["", ["1"], [], ""] if picture.empty?

        matches = []
        index = 0
        while index < picture.length
          if picture[index].match?(Moxml::RactorLocal.regexp(TOKEN_CHAR))
            start = index
            index += 1 while index < picture.length &&
                picture[index].match?(Moxml::RactorLocal.regexp(TOKEN_CHAR))
            matches << [start, index]
          else
            index += 1
          end
        end
        return ["", ["1"], [], picture] if matches.empty?

        first = matches.first[0]
        last = matches.last[1]
        prefix = picture[0...first]
        suffix = picture[last..].to_s
        tokens = matches.map { |start, finish| picture[start...finish] }
        separators = []
        matches.each_cons(2) do |(_, previous_end), (next_start, _)|
          separators << picture[previous_end...next_start]
        end
        [prefix, tokens, separators, suffix]
      end

      def format_one(number, token, grouping_separator:, grouping_size:,
                     ordinal:)
        if token.match?(Moxml::RactorLocal.regexp(/\A[0-9]+\z/))
          decimal(number, token,
                  grouping_separator: grouping_separator,
                  grouping_size: grouping_size, ordinal: ordinal)
        else
          case token[0]
          when "a" then alpha(number)
          when "A" then alpha(number).upcase
          when "i" then roman(number)
          when "I" then roman(number).upcase
          when "w" then words(number)
          when "W" then words(number).upcase
          else decimal(number, token, grouping_separator: grouping_separator,
                                      grouping_size: grouping_size,
                                      ordinal: ordinal)
          end
        end
      end

      def decimal(number, token, grouping_separator:, grouping_size:, ordinal:)
        negative = number.negative?
        digits = number.abs.to_s
        min_width = token.include?("0") ? token.length : 0
        digits = digits.rjust(min_width, "0")
        if grouping_size.positive? && !grouping_separator.empty?
          groups = []
          position = digits.length
          while position.positive?
            start = [position - grouping_size, 0].max
            groups.unshift(digits[start...position])
            position = start
          end
          digits = groups.join(grouping_separator)
        end
        digits = "-#{digits}" if negative
        return digits unless ordinal && number.positive?

        "#{digits}#{ordinal_suffix(number)}"
      end

      def ordinal_suffix(number)
        return "th" if (11..13).cover?(number % 100)

        case number % 10
        when 1 then "st"
        when 2 then "nd"
        when 3 then "rd"
        else "th"
        end
      end

      def alpha(number)
        return number.to_s if number <= 0

        letters = +""
        value = number
        while value.positive?
          value -= 1
          letters.prepend((97 + (value % 26)).chr)
          value /= 26
        end
        letters
      end

      ROMAN_VALUES = [
        [1000, "m"], [900, "cm"], [500, "d"], [400, "cd"],
        [100, "c"], [90, "xc"], [50, "l"], [40, "xl"],
        [10, "x"], [9, "ix"], [5, "v"], [4, "iv"], [1, "i"]
      ].map(&:freeze).freeze

      def roman(number)
        return number.to_s if number <= 0 || number > 3999

        remaining = number
        out = +""
        ROMAN_VALUES.each do |value, letters|
          while remaining >= value
            out << letters
            remaining -= value
          end
        end
        out
      end

      ONES = %w[zero one two three four five six seven eight nine ten
                eleven twelve thirteen fourteen fifteen sixteen seventeen
                eighteen nineteen].freeze
      TENS = %w[zero ten twenty thirty forty fifty sixty seventy eighty
                ninety].freeze
      SCALES = [1_000_000_000, "billion", 1_000_000, "million", 1000, "thousand"].freeze

      def words(number)
        return "minus #{words(-number)}" if number.negative?
        return ONES[number] if number < 20
        return "#{TENS[number / 10]}-#{ONES[number % 10]}" if number < 100

        scale = SCALES.each_slice(2).find { |value, _| number >= value }
        if scale
          value, name = scale
          quotient = number / value
          remainder = number % value
          text = "#{words(quotient)} #{name}"
          return remainder.zero? ? text : "#{text} #{words(remainder)}"
        end
        "#{ONES[number / 100]} hundred" \
          "#{" #{words(number % 100)}" unless (number % 100).zero?}"
      end
    end
  end
end
