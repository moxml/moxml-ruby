# frozen_string_literal: true

module Moxml
  module XPath2
    # XPath 2.0/3.0/3.1 regular-expression translation to Ruby Regexp.
    #
    # The XPath regex dialect is the XML Schema dialect (plus the
    # XPath 3.0 anchors ^ and $ and the i/m/s/x flags). This module
    # translates the constructs Ruby spells differently:
    #
    # * `^` and `$` anchor the whole string unless the `m` flag is set
    #   (Ruby's ^ and $ are line anchors by default, so `\A`/`\z` are
    #   emitted);
    # * `.` excludes both CR and LF unless the `s` flag is set (Ruby's
    #   default `.` matches CR);
    # * the `x` flag strips whitespace outside character classes;
    # * `\p{IsBlock}` Unicode block names map through the XSD
    #   translator's alias table to Ruby's `\p{InBlock}` spelling.
    #
    # Supported dialect subset: character classes (no class
    # subtraction), quantifiers, alternation, grouping, `\p{...}` /
    # `\P{...}`, and the common escapes (n, r, t, d, D, w, W, s, S, i,
    # c, I, C). Character-class subtraction (`[a-z-[aeiou]]`) raises
    # FORX0002. Documented in the processing model.
    module Regex
      VALID_FLAGS = %w[i m s x].freeze

      module_function

      def compile(pattern, flags)
        flags = flags.to_s
        flags.each_char do |flag|
          unless VALID_FLAGS.include?(flag)
            XPath2.evaluation_error(
              "FORX0001", "invalid regular expression flag #{flag.inspect}"
            )
          end
        end

        translated = translate(pattern.to_s, flags)
        options = 0
        options |= ::Regexp::IGNORECASE if flags.include?("i")
        options |= ::Regexp::MULTILINE if flags.include?("s")
        ::Regexp.new(translated, options)
      rescue ::RegexpError => e
        XPath2.evaluation_error(
          "FORX0002", "invalid regular expression #{pattern.inspect}: #{e.message}"
        )
      end

      def translate(pattern, flags)
        out = +""
        index = 0
        in_class = false
        while index < pattern.length
          char = pattern[index]
          if char == "\\"
            index = translate_escape(pattern, index, out, in_class)
          elsif in_class
            if char == "-" && pattern[index + 1] == "["
              XPath2.evaluation_error(
                "FORX0002",
                "character class subtraction is not supported",
              )
            elsif char == "]"
              in_class = false
              out << char
              index += 1
            elsif flags.include?("x") && whitespace?(char)
              index += 1
            else
              out << char
              index += 1
            end
          else
            index = translate_outside_class(pattern, index, out, flags)
            in_class = true if char == "["
          end
        end
        out
      end

      def translate_outside_class(pattern, index, out, flags)
        char = pattern[index]
        if flags.include?("x") && whitespace?(char)
          # x flag strips whitespace outside character classes
        elsif char == "."
          out << (flags.include?("s") ? "." : "[^\\r\\n]")
        elsif char == "^"
          out << (flags.include?("m") ? "^" : "\\A")
        elsif char == "$"
          out << (flags.include?("m") ? "$" : "\\z")
        else
          out << char
        end
        index + 1
      end

      def translate_escape(pattern, index, out, in_class)
        kind = pattern[index + 1]
        if kind.nil?
          XPath2.evaluation_error("FORX0002", "dangling backslash in regex")
        end

        case kind
        when "p", "P"
          translate_property(pattern, index, out, in_class)
        when "i"
          out << (in_class ? "\\p{L}_:" : "[\\p{L}_:]")
          index + 2
        when "c"
          out << (in_class ? "\\p{L}\\p{N}_\\-.:" : "[\\p{L}\\p{N}_\\-.:]")
          index + 2
        when "I"
          out << (in_class ? "^\\p{L}_:" : "[^\\p{L}_:]")
          index + 2
        when "C"
          out << (in_class ? "^\\p{L}\\p{N}_\\-.:" : "[^\\p{L}\\p{N}_\\-.:]")
          index + 2
        when "n", "r", "t", "d", "D", "w", "W", "s", "S", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9"
          out << pattern[index, 2]
          index + 2
        else
          if kind.match?(Moxml::RactorLocal.regexp(/[A-Za-z]/))
            XPath2.evaluation_error(
              "FORX0002", "unsupported escape \\#{kind} in regex"
            )
          end
          out << pattern[index, 2]
          index + 2
        end
      end

      def translate_property(pattern, index, out, _in_class)
        close = pattern.index("}", index)
        if close.nil? || pattern[index + 2] != "{"
          XPath2.evaluation_error("FORX0002", "malformed Unicode property escape")
        end

        body = pattern[(index + 3)...close]
        if body.start_with?("Is")
          mapped = xsd_block_aliases.fetch(body.delete_prefix("Is"),
                                           body.delete_prefix("Is"))
          out << "\\#{pattern[index + 1]}{In#{mapped}}"
        else
          out << pattern[index...(close + 1)]
        end
        close + 1
      end

      def xsd_block_aliases
        Moxml::XSD::SchemaRules::XsdRegex::BLOCK_ALIASES
      rescue NameError, LoadError
        {}
      end

      def whitespace?(char)
        [" ", "\t", "\n", "\r"].include?(char)
      end

      # fn:matches
      def matches?(input, pattern, flags = "")
        regexp = compile(pattern, flags)
        regexp.match?(input)
      end

      # fn:replace: XPath replacement syntax ($N backrefs, \\ and \$)
      # translated to Ruby's gsub replacement string.
      def replace(input, pattern, replacement, flags = "")
        regexp = compile(pattern, flags)
        if regexp.match?("")
          XPath2.evaluation_error(
            "FORX0003", "replace pattern matches the zero-length string"
          )
        end

        converted = convert_replacement(replacement)
        input.gsub(regexp, converted)
      end

      # fn:tokenize
      def tokenize(input, pattern, flags = "")
        regexp = compile(pattern, flags)
        if regexp.match?("")
          XPath2.evaluation_error(
            "FORX0003", "tokenize pattern matches the zero-length string"
          )
        end
        return [] if input.empty?

        input.split(regexp, -1)
      end

      def convert_replacement(replacement)
        out = +""
        index = 0
        while index < replacement.length
          char = replacement[index]
          if char == "\\"
            following = replacement[index + 1]
            if following == "\\"
              out << "\\\\"
              index += 2
            elsif following == "$"
              out << "$"
              index += 2
            else
              XPath2.evaluation_error(
                "FORX0004", "invalid escape in replacement string"
              )
            end
          elsif char == "$"
            following = replacement[index + 1]
            unless following&.match?(Moxml::RactorLocal.regexp(/\d/))
              XPath2.evaluation_error(
                "FORX0004", "invalid backreference in replacement string"
              )
            end
            digits = replacement[(index + 1)..].match(Moxml::RactorLocal.regexp(/\A\d+/))[0]
            out << "\\#{digits}"
            index += 1 + digits.length
          else
            out << char
            index += 1
          end
        end
        out
      end
    end
  end
end
