# frozen_string_literal: true

module Moxml
  module XPath2
    # Formatting helpers backing fn:format-number and fn:format-date /
    # format-dateTime / format-time (XPath 2.0 F&O §4.7 and §4.8).
    #
    # The XSLT 2.0 lane supplies named decimal formats and the output
    # of xsl:number goes through {.format_number} as well, so the
    # picture-string semantics live in one place.
    module Format
      DEFAULT_DECIMAL_FORMAT = {
        decimal_separator: ".",
        grouping_separator: ",",
        infinity: "Infinity",
        nan: "NaN",
        minus_sign: "-",
        percent: "%",
        per_mille: "\u2030",
        zero_digit: "0",
        digit: "#",
        pattern_separator: ";",
      }.freeze

      MONTHS = %w[
        January February March April May June July August September
        October November December
      ].freeze

      DAYS = %w[
        Sunday Monday Tuesday Wednesday Thursday Friday Saturday
      ].freeze

      module_function

      # Format +value+ (a Ruby numeric or the string "NaN") with an
      # XSLT/DecimalFormat picture string.
      def format_number(value, picture, decimal_format = nil)
        fmt = DEFAULT_DECIMAL_FORMAT.merge(decimal_format || {})
        subpictures = split_subpictures(picture.to_s, fmt)
        negative = numeric_negative?(value)
        subpicture = negative ? (subpictures[1] || subpictures[0]) : subpictures[0]
        rendered = render_number(value, subpicture, fmt)
        rendered = "#{fmt[:minus_sign]}#{rendered}" if negative && subpictures[1].nil?
        rendered
      end

      def numeric_negative?(value)
        return false if value.respond_to?(:nan?) && value.nan?

        value.negative?
      end

      def split_subpictures(picture, fmt)
        separator = fmt[:pattern_separator]
        parts = picture.split(separator, 2)
        return parts if separator.empty?

        parts
      end

      def render_number(value, subpicture, fmt)
        zero_digit = fmt[:zero_digit]
        digit_char = fmt[:digit]
        percent = fmt[:percent]
        per_mille = fmt[:per_mille]

        prefix, body, suffix = split_affixes(subpicture, zero_digit, digit_char,
                                             fmt[:decimal_separator])
        multiplier = 1
        if prefix.include?(percent) || suffix.include?(percent)
          multiplier *= 100
        end
        if prefix.include?(per_mille) || suffix.include?(per_mille)
          multiplier *= 1000
        end

        abs_value = value.respond_to?(:nan?) && value.nan? ? value : value.abs
        if abs_value.respond_to?(:infinite?) && abs_value.infinite?
          return prefix + fmt[:infinity] + suffix
        end
        if abs_value.respond_to?(:nan?) && abs_value.nan?
          return prefix + fmt[:nan] + suffix
        end

        int_pattern, frac_pattern =
          split_mantissa(body, fmt[:decimal_separator], zero_digit, digit_char)
        min_int, grouping_size = analyze_integer_pattern(int_pattern,
                                                         zero_digit, digit_char,
                                                         fmt[:grouping_separator])
        min_frac, max_frac = analyze_fraction_pattern(frac_pattern,
                                                      zero_digit, digit_char)

        scaled = abs_value.to_r * multiplier
        digits = scaled_digits(scaled, max_frac)
        int_digits, frac_digits = digits
        int_digits = strip_leading_zeros(int_digits, min_int)
        frac_digits = pad_trailing_zeros(frac_digits, min_frac, max_frac)
        if grouping_size.positive?
          int_digits = group_digits(int_digits, grouping_size,
                                    fmt[:grouping_separator])
        end
        int_digits = zero_digit_substitute(int_digits, zero_digit)
        frac_digits = zero_digit_substitute(frac_digits, zero_digit)
        decimal_separator = fmt[:decimal_separator]

        number = if frac_digits.empty?
                   int_digits
                 elsif int_digits.empty?
                   "#{decimal_separator}#{frac_digits}"
                 else
                   "#{int_digits}#{decimal_separator}#{frac_digits}"
                 end
        number = zero_digit if number.empty?

        prefix + number + suffix
      end

      # Split a subpicture into the literal prefix, the digit pattern
      # body, and the literal suffix.
      def split_affixes(subpicture, zero_digit, digit_char, decimal_separator)
        pattern_chars = [zero_digit, digit_char, decimal_separator]
        first = nil
        last = nil
        subpicture.each_char.with_index do |char, index|
          next unless pattern_chars.include?(char)

          first ||= index
          last = index
        end
        return [subpicture, "", ""] if first.nil?

        [subpicture[0...first], subpicture[first..last],
         subpicture[(last + 1)..].to_s]
      end

      def split_mantissa(body, decimal_separator, zero_digit, digit_char)
        [zero_digit, digit_char]
        index = nil
        body.each_char.with_index do |char, i|
          if char == decimal_separator
            index = i
            break
          end
        end
        return [body, ""] if index.nil?

        [body[0...index], body[(index + 1)..].to_s]
      end

      def analyze_integer_pattern(pattern, zero_digit, digit_char, grouping)
        min_digits = 0
        max_digits = 0
        pattern.each_char do |char|
          if char == zero_digit
            min_digits += 1
            max_digits += 1
          elsif char == digit_char
            max_digits += 1
          end
        end
        grouping_size = 0
        if !grouping.empty? && pattern.include?(grouping)
          last = pattern.rindex(grouping)
          trailing = pattern[(last + 1)..].to_s
          grouping_size = trailing.each_char.count do |c|
            c == zero_digit || c == digit_char
          end
        end
        [min_digits, grouping_size]
      end

      def analyze_fraction_pattern(pattern, zero_digit, digit_char)
        min_digits = 0
        max_digits = 0
        pattern.each_char do |char|
          if char == zero_digit
            min_digits += 1
            max_digits += 1
          elsif char == digit_char
            max_digits += 1
          end
        end
        [min_digits, max_digits]
      end

      # Round +scaled+ (non-negative Rational) to max_frac digits and
      # return [integer_digits, fraction_digits].
      def scaled_digits(scaled, max_frac)
        factor = 10**max_frac
        rounded = (scaled * factor).round(half: :up)
        integer = rounded / factor
        fraction = rounded % factor
        [integer.to_s, fraction.to_s.rjust(max_frac, "0")]
      end

      def strip_leading_zeros(digits, min_digits)
        index = 0
        index += 1 while index < digits.length && digits[index] == "0"
        stripped = digits[index..].to_s
        stripped = stripped.rjust(min_digits, "0") if min_digits.positive?
        stripped
      end

      def pad_trailing_zeros(digits, min_digits, max_digits)
        digits = digits[0, max_digits] if digits.length > max_digits
        index = digits.length
        index -= 1 while index.positive? && digits[index - 1] == "0"
        digits = digits[0, index]
        digits = digits.ljust(min_digits, "0") if digits.length < min_digits
        digits
      end

      def group_digits(digits, size, separator)
        return digits if digits.length <= size

        groups = []
        index = digits.length
        while index.positive?
          start = [index - size, 0].max
          groups.unshift(digits[start...index])
          index = start
        end
        groups.join(separator)
      end

      def zero_digit_substitute(digits, zero_digit)
        return digits if zero_digit == "0"

        base = zero_digit.ord
        digits.each_char.map do |char|
          if char.between?("0", "9")
            (base + (char.ord - "0".ord)).chr(Encoding::UTF_8)
          else
            char
          end
        end.join
      end

      # --- Date / time formatting ------------------------------------

      # Format a Ruby DateTime-like value (or a time-only value whose
      # date part is ignored) with an XSLT picture string such as
      # "[Y0001]-[M01]-[D01]".
      def format_date(value, picture, kind = :date)
        out = +""
        index = 0
        text = picture.to_s
        while index < text.length
          char = text[index]
          if char == "["
            if text[index + 1] == "["
              out << "["
              index += 2
            else
              close = text.index("]", index)
              raise_format_error("unclosed date picture marker") if close.nil?

              marker = text[(index + 1)...close]
              out << format_marker(value, marker, kind)
              index = close + 1
            end
          elsif char == "]"
            if text[index + 1] == "]"
              out << "]"
              index += 2
            else
              raise_format_error("unmatched ']' in date picture")
            end
          else
            out << char
            index += 1
          end
        end
        out
      end

      def format_marker(value, marker, kind)
        component = marker.split(";").first
        return "" if component.nil? || component.empty?

        letter = component[0]
        rest = component[1..].to_s
        format_component(value, letter, parse_marker_spec(rest), kind)
      end

      def parse_marker_spec(rest)
        digit_part = rest[Moxml::RactorLocal.regexp(/\A[0-9]+/)].to_s
        notation = if rest.include?("Nn")
                     :title
                   elsif rest.include?("N")
                     :upper
                   elsif rest.include?("n")
                     :lower
                   end
        ordinal = rest.include?("o")
        modifier = rest[Moxml::RactorLocal.regexp(/,\s*([^,\]]+)/), 1]
        {
          digits: digit_part,
          min_width: digit_part.empty? ? nil : digit_part.length,
          notation: notation,
          ordinal: ordinal,
          raw: rest,
          modifier: modifier,
        }
      end

      def format_component(value, letter, spec, _kind)
        case letter
        when "Y" then numeric(value.year, spec)
        when "M" then month_component(value.month, spec)
        when "D" then numbered(value.day, spec, ordinal: spec[:ordinal])
        when "d" then numeric(value.yday, spec)
        when "F" then day_of_week_component(value.wday, spec)
        when "W" then numeric(week_of_year(value), spec)
        when "w" then numeric(week_of_month(value), spec)
        when "H" then numeric(value.hour, spec)
        when "h" then numeric(hour12(value.hour), spec)
        when "P" then am_pm(value.hour, spec)
        when "m" then numeric(value.minute, spec)
        when "s" then numeric(value.sec, spec)
        when "f" then fraction_seconds(value, spec)
        when "Z" then timezone(value, spec)
        when "z" then timezone_name(value)
        when "E" then era(value, spec)
        when "C" then calendar(value)
        else
          raise_format_error("unsupported date component #{letter.inspect}")
        end
      end

      def numeric(number, spec)
        if number.is_a?(Rational) || number.is_a?(Float)
          return integer_string(number, spec) if number.denominator == 1

          return decimal_seconds(number, spec)
        end

        integer_string(number, spec)
      end

      def integer_string(number, spec)
        negative = number.negative?
        digits = number.abs.to_i.to_s
        width = spec[:min_width] || spec[:digits].length
        digits = digits.rjust(width, "0") if width.positive?
        digits = "0" if digits.empty?
        negative ? "-#{digits}" : digits
      end

      def decimal_seconds(number, spec)
        whole = number.truncate
        fraction = number - whole
        frame = spec[:digits].length
        return integer_string(whole, spec) if frame.zero?

        frac = (fraction * (10**frame)).round
        whole_text = integer_string(whole, spec.merge(digits: "00", min_width: 2))
        "#{whole_text}.#{frac.to_s.rjust(frame, '0')}"
      end

      def numbered(number, spec, ordinal: false)
        digits = integer_string(number, spec)
        return digits unless ordinal

        "#{digits}#{english_ordinal(number.to_i)}"
      end

      def english_ordinal(number)
        return "th" if (11..13).cover?(number % 100)

        case number % 10
        when 1 then "st"
        when 2 then "nd"
        when 3 then "rd"
        else "th"
        end
      end

      def month_component(month, spec)
        return numbered(month, spec, ordinal: spec[:ordinal]) unless spec[:notation]

        name = MONTHS[month - 1] || month.to_s
        name_case(name, spec)
      end

      def day_of_week_component(wday, spec)
        return numbered(wday + 1, spec, ordinal: spec[:ordinal]) unless spec[:notation]

        name_case(DAYS[wday % 7], spec)
      end

      def name_case(name, spec)
        styled = case spec[:notation]
                 when :upper then name.upcase
                 when :lower then name.downcase
                 else name
                 end
        limit = width_limit(spec)
        limit ? styled[0, limit] : styled
      end

      def width_limit(spec)
        modifier = spec[:modifier]
        return nil if modifier.nil?

        parts = modifier.split("-").map(&:strip)
        value = parts.reverse.find { |part| part != "*" && !part.empty? }
        value&.to_i
      end

      def am_pm(hour, spec)
        text = hour < 12 ? "am" : "pm"
        spec[:notation] == :upper ? text.upcase : text
      end

      def fraction_seconds(value, spec)
        frame = spec[:digits].length
        frame = 1 if frame.zero?
        frac = value.second_fraction
        (frac * (10**frame)).round.to_s.rjust(frame, "0")
      end

      def timezone(value, _spec)
        zone = value.zone
        return "Z" if zone.nil? || zone == "+00:00" || zone == "Z"

        zone
      end

      def timezone_name(value)
        value.zone.to_s
      end

      def era(_value, _spec) = "AD"

      def calendar(_value) = "ISO"

      def week_of_year(value)
        value.strftime("%V").to_i
      end

      def week_of_month(value)
        ((value.day + 6) / 7)
      end

      def hour12(hour)
        (hour % 12).zero? ? 12 : hour % 12
      end

      def raise_format_error(message)
        XPath2.evaluation_error("FOFD1340", message)
      end
    end
  end
end
