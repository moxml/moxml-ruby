# frozen_string_literal: true

module Moxml
  module XPath2
    # XPath 2.0/3.1 tokenizer.
    #
    # Produces [type, value, position] tokens. Keywords (if, for,
    # return, div, eq, cast, ...) are lexed as :name tokens and the
    # parser gives them meaning by context — the same name is an element
    # name in a path step and an operator in operator position.
    class Lexer
      def initialize(expression)
        @expression = expression.to_s
        @position = 0
        @length = @expression.length
        @tokens = []
      end

      # @return [Array<Array>] [type, value, position] tokens
      def tokenize
        @tokens = []
        @position = 0

        while @position < @length
          skip_ignored
          break if @position >= @length

          scan_token
        end

        @tokens
      end

      private

      def current_char
        @expression[@position]
      end

      def peek_char(offset = 1)
        @expression[@position + offset]
      end

      def advance(count = 1)
        @position += count
      end

      def whitespace?(char)
        char&.match?(Moxml::RactorLocal.regexp(/\s/))
      end

      def digit?(char)
        char&.match?(Moxml::RactorLocal.regexp(/\d/))
      end

      def name_start?(char)
        char&.match?(Moxml::RactorLocal.regexp(/[A-Za-z_]/))
      end

      def name_char?(char)
        char&.match?(Moxml::RactorLocal.regexp(/[A-Za-z0-9_\-.]/))
      end

      def skip_ignored
        loop do
          advance while whitespace?(current_char)
          unless current_char == "(" && peek_char == ":"
            break
          end

          skip_comment
        end
      end

      def skip_comment
        start = @position
        advance(2)
        depth = 1
        while @position < @length && depth.positive?
          if current_char == "(" && peek_char == ":"
            depth += 1
            advance(2)
          elsif current_char == ":" && peek_char == ")"
            depth -= 1
            advance(2)
          else
            advance
          end
        end
        return if depth.zero?

        raise_syntax_error("Unterminated XPath comment", start)
      end

      def scan_token
        start = @position
        char = current_char

        case char
        when "/"
          if peek_char == "/"
            add_token(:dslash, "//", start)
            advance(2)
          else
            add_token(:slash, "/", start)
            advance
          end
        when "|"
          if peek_char == "|"
            add_token(:dpipe, "||", start)
            advance(2)
          else
            add_token(:pipe, "|", start)
            advance
          end
        when "+" then add_token(:plus, "+", start) && advance
        when "-" then add_token(:minus, "-", start) && advance
        when "*"
          if peek_char == ":" && name_start?(peek_char(2))
            scan_local_wildcard(start)
          else
            add_token(:star, "*", start)
            advance
          end
        when "="
          if peek_char == ">"
            add_token(:arrow, "=>", start)
            advance(2)
          else
            add_token(:eq, "=", start)
            advance
          end
        when "!"
          if peek_char == "="
            add_token(:neq, "!=", start)
            advance(2)
          else
            add_token(:bang, "!", start)
            advance
          end
        when "<"
          if peek_char == "="
            add_token(:lte, "<=", start)
            advance(2)
          elsif peek_char == "<"
            add_token(:lshift, "<<", start)
            advance(2)
          else
            add_token(:lt, "<", start)
            advance
          end
        when ">"
          if peek_char == "="
            add_token(:gte, ">=", start)
            advance(2)
          elsif peek_char == ">"
            add_token(:rshift, ">>", start)
            advance(2)
          else
            add_token(:gt, ">", start)
            advance
          end
        when "("
          add_token(:lparen, "(", start)
          advance
        when ")"
          add_token(:rparen, ")", start)
          advance
        when "["
          add_token(:lbracket, "[", start)
          advance
        when "]"
          add_token(:rbracket, "]", start)
          advance
        when "{"
          add_token(:lbrace, "{", start)
          advance
        when "}"
          add_token(:rbrace, "}", start)
          advance
        when ","
          add_token(:comma, ",", start)
          advance
        when "@"
          add_token(:at, "@", start)
          advance
        when "$"
          add_token(:dollar, "$", start)
          advance
        when "?"
          add_token(:qmark, "?", start)
          advance
        when ":"
          if peek_char == ":"
            add_token(:dcolon, "::", start)
            advance(2)
          elsif peek_char == "="
            add_token(:assign, ":=", start)
            advance(2)
          else
            add_token(:colon, ":", start)
            advance
          end
        when "."
          if peek_char == "."
            add_token(:ddot, "..", start)
            advance(2)
          elsif digit?(peek_char)
            scan_number(start)
          else
            add_token(:dot, ".", start)
            advance
          end
        when '"', "'"
          scan_string(start)
        else
          if digit?(char)
            scan_number(start)
          elsif name_start?(char)
            scan_name(start)
          else
            raise_syntax_error(
              "Unexpected character #{char.inspect} at position #{@position}",
              start,
            )
          end
        end
      end

      def add_token(type, value, position)
        @tokens << [type, value, position]
      end

      def scan_local_wildcard(start)
        advance(2) # "*:"
        local = scan_ncname
        add_token(:name, "*:#{local}", start)
      end

      def scan_ncname
        value = +""
        while name_char?(current_char)
          value << current_char
          advance
        end
        value
      end

      def scan_string(start)
        quote = current_char
        advance
        value = +""

        while @position < @length
          char = current_char
          if char == quote
            if peek_char == quote
              value << quote
              advance(2)
            else
              advance
              add_token(:string, value, start)
              return
            end
          else
            value << char
            advance
          end
        end

        raise_syntax_error("Unterminated string literal", start)
      end

      def scan_number(start)
        value = +""
        has_dot = false
        has_exponent = false

        while digit?(current_char)
          value << current_char
          advance
        end

        if current_char == "." && peek_char != "."
          has_dot = true
          value << "."
          advance
          while digit?(current_char)
            value << current_char
            advance
          end
        end

        if current_char&.match?(Moxml::RactorLocal.regexp(/[eE]/))
          next_char = peek_char
          sign_char = peek_char(2)
          if digit?(next_char) ||
              (["+", "-"].include?(next_char) && digit?(sign_char))
            has_exponent = true
            value << "E"
            advance
            if ["+", "-"].include?(current_char)
              value << current_char
              advance
            end
            while digit?(current_char)
              value << current_char
              advance
            end
          end
        end

        type = if has_exponent
                 :double
               elsif has_dot
                 :decimal
               else
                 :integer
               end
        add_token(type, value, start)
      end

      def scan_name(start)
        name = scan_ncname

        if current_char == ":" && peek_char != ":" && peek_char != "="
          if peek_char == "*"
            advance(2)
            name = "#{name}:*"
          elsif name_start?(peek_char)
            advance
            local = scan_ncname
            name = "#{name}:#{local}"
          end
        end

        add_token(:name, name, start)
      end

      def raise_syntax_error(message, position = @position)
        XPath2.syntax_error(message, expression: @expression,
                                     position: position)
      end
    end
  end
end
