# frozen_string_literal: true

require "date"

module Moxml
  module XPath2
    # An XML Schema duration value (`xs:duration` and its two subtypes).
    #
    # Months and seconds are the two components XSD defines: durations
    # with a year/month part and a day/time part cannot be reduced to a
    # single number of seconds. Seconds is an exact Rational.
    class Duration
      attr_reader :months, :seconds

      def initialize(months: 0, seconds: 0)
        @months = months.to_i
        @seconds = seconds.is_a?(Rational) ? seconds : Rational(seconds)
        freeze
      end

      def self.parse(text)
        match = Moxml::RactorLocal.regexp(/\A(-?)P(?:(\d+)Y)?(?:(\d+)M)?(?:(\d+)D)?(?:(?:T)(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?)?\z/).match(text.to_s.strip)
        raise ArgumentError, "not a duration: #{text.inspect}" if match.nil?

        sign = match[1] == "-" ? -1 : 1
        years = match[2].to_i
        months = match[3].to_i
        days = match[4].to_i
        hours = match[5].to_i
        minutes = match[6].to_i
        seconds = Rational(match[7] || 0)

        if match[2].nil? && match[3].nil? && match[4].nil? &&
            match[5].nil? && match[6].nil? && match[7].nil?
          raise ArgumentError, "empty duration: #{text.inspect}"
        end

        if text.to_s.end_with?("T")
          raise ArgumentError, "duration T without time components"
        end

        total_months = sign * ((years * 12) + months)
        total_seconds = sign * ((days * 86_400) + (hours * 3600) +
          (minutes * 60) + seconds)
        new(months: total_months, seconds: total_seconds)
      end

      def negative?
        @months.negative? || @seconds.negative?
      end

      def to_s
        return "PT0S" if @months.zero? && @seconds.zero?

        sign = negative? ? "-" : ""
        months = @months.abs
        seconds = @seconds.abs
        years = months / 12
        rem_months = months % 12
        days = seconds.floor / 86_400
        rem_seconds = seconds - (days * 86_400)
        hours = rem_seconds.floor / 3600
        rem_seconds -= hours * 3600
        minutes = rem_seconds.floor / 60
        secs = rem_seconds - (minutes * 60)

        date_part = +""
        date_part << "#{years}Y" if years.positive?
        date_part << "#{rem_months}M" if rem_months.positive?
        date_part << "#{days}D" if days.positive?

        time_part = +""
        time_part << "#{hours}H" if hours.positive?
        time_part << "#{minutes}M" if minutes.positive?
        time_part << "#{format_seconds(secs)}S" if secs.positive?

        time_part = "T#{time_part}" unless time_part.empty?
        time_part = "T0S" if time_part.empty? && date_part.empty?
        "#{sign}P#{date_part}#{time_part}"
      end

      def ==(other)
        other.is_a?(Duration) && @months == other.months &&
          @seconds == other.seconds
      end
      alias eql? ==

      def hash
        [@months, @seconds].hash
      end

      private

      def format_seconds(secs)
        return secs.to_i.to_s if secs.denominator == 1

        rational_to_decimal(secs)
      end

      def rational_to_decimal(value)
        Atomic.rational_to_string(value)
      end
    end

    # An xs:QName value: prefix, local name, and resolved namespace URI.
    class QName
      attr_reader :prefix, :local, :uri

      def initialize(prefix, local, uri = nil)
        @prefix = prefix
        @local = local
        @uri = uri
        freeze
      end

      def to_s
        @prefix ? "#{@prefix}:#{@local}" : @local
      end

      def ==(other)
        other.is_a?(QName) && @local == other.local && @uri == other.uri
      end
      alias eql? ==

      def hash
        [@local, @uri].hash
      end
    end

    # An atomic value: a value tagged with its XML Schema type.
    #
    # Ruby has no built-in representation for most XSD types, and even
    # where it does (String, Integer, Float), XPath distinguishes
    # xs:string from xs:untypedAtomic and xs:integer from xs:decimal.
    # {Atomic} keeps the type tag and exposes the natural Ruby value.
    class Atomic
      XSD_NAMESPACE = "http://www.w3.org/2001/XMLSchema"
      XSI_NAMESPACE = "http://www.w3.org/2001/XMLSchema-instance"

      NUMERIC_TYPES = %i[integer decimal double float].freeze
      STRING_LIKE_TYPES = %i[string untypedAtomic anyURI].freeze
      DURATION_TYPES = %i[duration yearMonthDuration dayTimeDuration].freeze

      XSD_TYPE_NAMES = {
        "string" => :string,
        "boolean" => :boolean,
        "integer" => :integer,
        "decimal" => :decimal,
        "double" => :double,
        "float" => :float,
        "date" => :date,
        "dateTime" => :dateTime,
        "time" => :time,
        "duration" => :duration,
        "yearMonthDuration" => :yearMonthDuration,
        "dayTimeDuration" => :dayTimeDuration,
        "untypedAtomic" => :untypedAtomic,
        "anyURI" => :anyURI,
        "QName" => :QName,
        "normalizedString" => :string,
        "token" => :string,
        "lang" => :string,
        "NCName" => :string,
        "Name" => :string,
        "ID" => :string,
        "IDREF" => :string,
        "IDREFS" => :string,
        "NMTOKEN" => :string,
        "NMTOKENS" => :string,
        "nonNegativeInteger" => :integer,
        "positiveInteger" => :integer,
        "nonPositiveInteger" => :integer,
        "negativeInteger" => :integer,
        "long" => :integer,
        "int" => :integer,
        "short" => :integer,
        "byte" => :integer,
        "unsignedLong" => :integer,
        "unsignedInt" => :integer,
        "unsignedShort" => :integer,
        "unsignedByte" => :integer,
      }.freeze

      attr_reader :type, :value

      def initialize(type, value)
        @type = type
        @value = value
        freeze
      end

      def numeric?
        NUMERIC_TYPES.include?(@type)
      end

      def string_like?
        STRING_LIKE_TYPES.include?(@type)
      end

      def duration?
        DURATION_TYPES.include?(@type)
      end

      # Build an Atomic from a plain Ruby value (variables, literals).
      def self.from_ruby(value)
        case value
        when Atomic then value
        when Integer then new(:integer, value)
        when Rational then new(:decimal, value)
        when Float then new(:double, value)
        when String then new(:string, value)
        when true, false then new(:boolean, value)
        when ::DateTime then new(:dateTime, value)
        when ::Date
          new(:date, ::DateTime.new(value.year, value.month, value.day,
                                    0, 0, 0, "+00:00"))
        when Duration then new(:duration, value)
        when QName then new(:QName, value)
        else
          raise ArgumentError, "cannot convert #{value.class} to an atomic value"
        end
      end

      # Lexical representation (fn:string of the value).
      def to_s
        case @type
        when :boolean then @value ? "true" : "false"
        when :decimal then self.class.rational_to_string(@value)
        when :double, :float then self.class.format_double(@value)
        when :date then self.class.format_date(@value)
        when :dateTime then self.class.format_date_time(@value)
        when :time then self.class.format_time(@value)
        else @value.to_s
        end
      end

      def ==(other)
        other.is_a?(Atomic) && @type == other.type && @value == other.value
      end
      alias eql? ==

      def hash
        [@type, @value].hash
      end

      # --- Lexical helpers -------------------------------------------

      def self.rational_to_string(value, max_digits: 18)
        value.denominator == 1 ? value.numerator.to_s : plain_decimal(value, max_digits)
      end

      def self.plain_decimal(value, max_digits = 18)
        sign = value.negative? ? "-" : ""
        value = value.abs
        whole = value.numerator / value.denominator
        rem = value - whole
        return "#{sign}#{whole}" if rem.zero?

        digits = +""
        max_digits.times do
          rem *= 10
          digit = rem.numerator / rem.denominator
          digits << digit.to_s
          rem -= digit
          break if rem.zero?
        end
        if rem >= Rational(1, 2) && digits.length == max_digits
          digits = (digits.to_i + 1).to_s.rjust(max_digits, "0")
          if digits.length > max_digits
            whole += 1
            digits = digits[1..]
          end
        end
        digits = digits.sub(Moxml::RactorLocal.regexp(/0+\z/), "")
        digits = "0" if digits.empty?
        "#{sign}#{whole}.#{digits}"
      end

      def self.format_double(value)
        return "NaN" if value.nan?
        return "INF" if value == Float::INFINITY
        return "-INF" if value == -Float::INFINITY
        return "-0" if value.zero? && (1.0 / value).negative?
        return "0" if value.zero?

        if value.finite? && value == value.truncate && value.abs < 1e15
          value.truncate.to_s
        elsif value.finite? && value.abs < 1e15
          value.to_s.sub(Moxml::RactorLocal.regexp(/\.?0+\z/), "")
        else
          value.to_s.upcase.sub(Moxml::RactorLocal.regexp(/E([+-])0*(\d+)/), 'E\1\2')
            .sub(".0E", "E")
        end
      end

      def self.format_timezone(offset_string)
        return "Z" if ["+00:00", "+0000"].include?(offset_string)

        offset_string
      end

      def self.format_date(value)
        format_year(value.year) + value.strftime("-%m-%d") +
          (format_timezone(value.zone) unless value.zone == "+00:00").to_s
      end

      def self.format_date_time(value)
        base = format_year(value.year) + value.strftime("-%m-%dT%H:%M:")
        secs = value.sec + value.second_fraction
        base + format_seconds(secs) +
          (format_timezone(value.zone) unless value.zone == "+00:00").to_s
      end

      def self.format_time(value)
        secs = value.sec + value.second_fraction
        value.strftime("%H:%M:") + format_seconds(secs) +
          (format_timezone(value.zone) unless value.zone == "+00:00").to_s
      end

      def self.format_seconds(secs)
        if secs.denominator == 1
          secs.to_i.to_s.rjust(2, "0")
        else
          whole = secs.truncate
          frac = rational_to_string(secs - whole)
          "#{whole.to_s.rjust(2, '0')}#{frac.delete_prefix('0')}"
        end
      end

      def self.format_year(year)
        year >= 0 ? format("%04d", year) : "-#{format('%04d', -year)}"
      end

      # --- Type resolution -------------------------------------------

      def self.resolve_type_name(name, namespaces)
        return nil if name.nil?

        if name.include?(":")
          prefix, local = name.split(":", 2)
          return XSD_TYPE_NAMES[local] if %w[xs xsd].include?(prefix)
          return nil unless namespaces.key?(prefix) &&
            namespaces[prefix] == XSD_NAMESPACE

          return XSD_TYPE_NAMES[local]
        end

        XSD_TYPE_NAMES[name]
      end

      # --- Casting ---------------------------------------------------

      # Cast an atomic value to +target+ (an XSD type symbol). Raises an
      # XPath type/cast error on failure.
      def self.cast(atomic, target, implicit_timezone: "+00:00")
        raise XPath2.evaluation_error("XPTY0004", "cast requires an atomic value") unless atomic.is_a?(Atomic)
        return atomic if atomic.type == target

        value = cast_value(atomic, target, implicit_timezone)
        new(target, value)
      rescue ArgumentError => e
        raise XPath2.evaluation_error("FORG0001",
                                      "cannot cast #{atomic.type} " \
                                      "#{atomic.to_s.inspect} to xs:#{target}: #{e.message}")
      end

      def self.cast_value(atomic, target, implicit_timezone)
        case target
        when :string, :untypedAtomic
          atomic.to_s
        when :anyURI
          cast_to_string_like(atomic)
        when :boolean
          cast_to_boolean(atomic)
        when :integer
          cast_to_integer(atomic)
        when :decimal
          cast_to_decimal(atomic)
        when :double, :float
          cast_to_double(atomic).to_f
        when :date
          cast_to_date(atomic, implicit_timezone)
        when :dateTime
          cast_to_date_time(atomic, implicit_timezone)
        when :time
          cast_to_time(atomic, implicit_timezone)
        when :duration, :yearMonthDuration, :dayTimeDuration
          cast_to_duration(atomic, target)
        when :QName
          cast_to_qname(atomic)
        else
          raise ArgumentError, "unsupported target type xs:#{target}"
        end
      end

      def self.cast_to_string_like(atomic)
        return atomic.value.to_s if atomic.string_like?

        atomic.to_s
      end

      def self.cast_to_boolean(atomic)
        case atomic.type
        when :boolean then atomic.value
        when :string, :untypedAtomic, :anyURI
          case atomic.value.to_s.strip
          when "true", "1" then true
          when "false", "0" then false
          else raise ArgumentError, "invalid boolean lexical"
          end
        when :integer, :decimal, :double, :float
          value = atomic.value
          return false if value.is_a?(Float) && value.nan?

          !value.zero?
        else
          raise ArgumentError, "cannot cast #{atomic.type} to xs:boolean"
        end
      end

      def self.cast_to_integer(atomic)
        case atomic.type
        when :integer then atomic.value
        when :boolean then atomic.value ? 1 : 0
        when :decimal then atomic.value.truncate
        when :double, :float
          value = atomic.value
          raise ArgumentError, "NaN/INF cannot be cast to xs:integer" if value.nan? || value.infinite?

          value.truncate
        when :string, :untypedAtomic, :anyURI
          text = atomic.value.to_s.strip
          raise ArgumentError, "invalid integer lexical" unless text.match?(Moxml::RactorLocal.regexp(/\A[+-]?\d+\z/))

          text.to_i
        else
          raise ArgumentError, "cannot cast #{atomic.type} to xs:integer"
        end
      end

      def self.cast_to_decimal(atomic)
        case atomic.type
        when :decimal then atomic.value
        when :integer then Rational(atomic.value)
        when :boolean then atomic.value ? Rational(1) : Rational(0)
        when :double, :float
          value = atomic.value
          raise ArgumentError, "NaN/INF cannot be cast to xs:decimal" if value.nan? || value.infinite?

          Rational(value.to_s).limit_denominator(10**9)
        when :string, :untypedAtomic, :anyURI
          parse_decimal(atomic.value.to_s.strip)
        else
          raise ArgumentError, "cannot cast #{atomic.type} to xs:decimal"
        end
      end

      def self.parse_decimal(text)
        normalized = text.end_with?(".") ? "#{text}0" : text
        sign = if normalized.start_with?("-")
                 "-"
               elsif normalized.start_with?("+")
                 "+"
               else
                 ""
               end
        body = normalized.delete_prefix("+").delete_prefix("-")
        body = "0#{body}" if body.start_with?(".")
        unless body.match?(Moxml::RactorLocal.regexp(/\A(\d+(\.\d*)?|\.\d+)\z/))
          raise ArgumentError, "invalid decimal lexical"
        end

        Rational("#{sign}#{body}")
      end

      def self.cast_to_double(atomic)
        case atomic.type
        when :double, :float, :integer, :decimal then atomic.value.to_f
        when :boolean then atomic.value ? 1.0 : 0.0
        when :string, :untypedAtomic, :anyURI
          parse_double(atomic.value.to_s.strip)
        else
          raise ArgumentError, "cannot cast #{atomic.type} to xs:double"
        end
      end

      def self.parse_double(text)
        case text
        when "INF", "+INF" then Float::INFINITY
        when "-INF" then -Float::INFINITY
        when "NaN" then Float::NAN
        else
          unless text.match?(Moxml::RactorLocal.regexp(/\A[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?\z/))
            raise ArgumentError, "invalid double lexical"
          end

          text.to_f
        end
      end

      def self.parse_timezone_part(timezone, implicit_timezone)
        return implicit_timezone if timezone.nil?
        return "+00:00" if timezone == "Z"

        hours, minutes = timezone[1..].split(":").map(&:to_i)
        raise ArgumentError, "invalid timezone" if hours > 14 || minutes > 59

        timezone
      end

      def self.build_datetime(date_parts, time_parts, timezone,
                              implicit_timezone)
        date = ::Date.new(*date_parts)
        hour, minute, second = time_parts
        raise ArgumentError, "invalid hour" if hour > 24 || minute > 59
        raise ArgumentError, "invalid second" if second >= 60

        offset = parse_timezone_part(timezone, implicit_timezone)
        ::DateTime.new(date.year, date.month, date.day, hour, minute,
                       second, offset)
      rescue ::Date::Error
        raise ArgumentError, "invalid date"
      end

      def self.cast_to_date(atomic, implicit_timezone)
        case atomic.type
        when :date then atomic.value
        when :dateTime
          v = atomic.value
          ::DateTime.new(v.year, v.month, v.day, 0, 0, 0, v.zone)
        when :string, :untypedAtomic, :anyURI
          parse_date(atomic.value.to_s.strip, implicit_timezone)
        else
          raise ArgumentError, "cannot cast #{atomic.type} to xs:date"
        end
      end

      def self.parse_date(text, implicit_timezone)
        match = Moxml::RactorLocal.regexp(/\A(-?\d{4,})-(\d{2})-(\d{2})(Z|[+-]\d{2}:\d{2})?\z/).match(text)
        raise ArgumentError, "invalid date lexical" if match.nil?

        build_datetime([match[1].to_i, match[2].to_i, match[3].to_i],
                       [0, 0, Rational(0)], match[4], implicit_timezone)
      end

      def self.cast_to_date_time(atomic, implicit_timezone)
        case atomic.type
        when :dateTime then atomic.value
        when :date
          v = atomic.value
          ::DateTime.new(v.year, v.month, v.day, 0, 0, 0, v.zone)
        when :string, :untypedAtomic, :anyURI
          parse_date_time(atomic.value.to_s.strip, implicit_timezone)
        else
          raise ArgumentError, "cannot cast #{atomic.type} to xs:dateTime"
        end
      end

      def self.parse_date_time(text, implicit_timezone)
        match = Moxml::RactorLocal.regexp(/\A(-?\d{4,})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d+)?(Z|[+-]\d{2}:\d{2})?\z/).match(text)
        raise ArgumentError, "invalid dateTime lexical" if match.nil?

        seconds = Rational(match[6].to_i) +
          (match[7] ? Rational("0#{match[7]}") : Rational(0))
        build_datetime([match[1].to_i, match[2].to_i, match[3].to_i],
                       [match[4].to_i, match[5].to_i, seconds], match[8],
                       implicit_timezone)
      end

      def self.cast_to_time(atomic, implicit_timezone)
        case atomic.type
        when :time then atomic.value
        when :dateTime
          v = atomic.value
          ::DateTime.new(1972, 12, 31, v.hour, v.minute, v.sec + v.second_fraction, v.zone)
        when :string, :untypedAtomic, :anyURI
          parse_time(atomic.value.to_s.strip, implicit_timezone)
        else
          raise ArgumentError, "cannot cast #{atomic.type} to xs:time"
        end
      end

      def self.parse_time(text, implicit_timezone)
        match = Moxml::RactorLocal.regexp(/\A(\d{2}):(\d{2}):(\d{2})(\.\d+)?(Z|[+-]\d{2}:\d{2})?\z/).match(text)
        raise ArgumentError, "invalid time lexical" if match.nil?

        hour = match[1].to_i
        hour = 0 if hour == 24 && match[2].to_i.zero? && match[3].to_i.zero?
        seconds = Rational(match[3].to_i) +
          (match[4] ? Rational("0#{match[4]}") : Rational(0))
        build_datetime([1972, 12, 31], [hour, match[2].to_i, seconds],
                       match[5], implicit_timezone)
      end

      def self.cast_to_duration(atomic, target)
        duration = case atomic.type
                   when :duration, :yearMonthDuration, :dayTimeDuration
                     atomic.value
                   when :string, :untypedAtomic, :anyURI
                     Duration.parse(atomic.value.to_s)
                   else
                     raise ArgumentError, "cannot cast #{atomic.type} to xs:#{target}"
                   end
        case target
        when :yearMonthDuration
          raise ArgumentError, "day/time components in xs:yearMonthDuration" unless duration.seconds.zero?

          Duration.new(months: duration.months)
        when :dayTimeDuration
          raise ArgumentError, "year/month components in xs:dayTimeDuration" unless duration.months.zero?

          duration
        else
          duration
        end
      end

      def self.cast_to_qname(atomic)
        text = atomic.value.is_a?(QName) ? atomic.value.to_s : atomic.to_s.strip
        if text.include?(":")
          prefix, local = text.split(":", 2)
          QName.new(prefix, local, nil)
        else
          QName.new(nil, text, nil)
        end
      end

      # Cast for the constructor functions (`xs:integer(())` is the
      # empty sequence; a non-empty argument must be a single atomic).
      def self.constructor_cast(sequence, target, implicit_timezone: "+00:00")
        return [] if sequence.empty?
        if sequence.size > 1
          raise XPath2.evaluation_error("XPTY0004",
                                        "xs:#{target} constructor expects at " \
                                        "most one item, got #{sequence.size}")
        end

        item = sequence.first
        atomic = Values.atomize_item(item)
        [cast(atomic, target, implicit_timezone: implicit_timezone)]
      end

      # --- Value comparison helpers ----------------------------------

      def self.nan?(atomic)
        %i[double float].include?(atomic.type) && atomic.value.nan?
      end

      # Same-value equality used by maps, distinct-values and
      # deep-equal: NaN equals NaN; numeric cross-type equality follows
      # numeric promotion.
      def self.same_value?(left, right)
        return false unless left.is_a?(Atomic) && right.is_a?(Atomic)
        return true if nan?(left) && nan?(right)

        Values.compare_atomics(left, right, :eq)
      rescue Moxml::XPath::Error
        false
      end
    end
  end
end
