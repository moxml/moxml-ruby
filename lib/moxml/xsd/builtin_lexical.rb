# frozen_string_literal: true

module Moxml
  module XSD
    # Facade-owned lexical validation for the XSD built-in simple
    # types (Datatypes Part 2). One committed answer for every
    # adapter: engines with their own tables converge to this one,
    # never the reverse (#482). The check is lexical only — pattern,
    # enumeration and other constraining facets belong to the
    # schema, not to the built-in's own space.
    module BuiltinLexical
      module_function

      # Answers for the "xs:NAME" reference spelling. Unknown names
      # raise ArgumentError — the facade never guesses.
      def valid?(builtin, lexical)
        spec = CHECKERS.fetch(builtin) do
          raise ArgumentError, "unknown built-in type #{builtin.inspect}"
        end

        check(spec, lexical.to_s)
      end

      # XML 1.0 5th ed. name productions. NCName excludes ":";
      # xs:Name and xs:NMTOKEN admit it.
      NCNAME_START_CLASS =
        "A-Z_a-z\u{C0}-\u{D6}\u{D8}-\u{F6}\u{F8}-\u{2FF}\u{370}-\u{37D}" \
        "\u{37F}-\u{1FFF}\u{200C}-\u{200D}\u{2070}-\u{218F}\u{2C00}-\u{2FEF}" \
        "\u{3001}-\u{D7FF}\u{F900}-\u{FDCF}\u{FDF0}-\u{FFFD}"
      NCNAME_CHAR_CLASS =
        "#{NCNAME_START_CLASS}0-9.\\-\u{B7}\u{300}-\u{36F}\u{203F}-\u{2040}".freeze

      NCNAME = /\A[#{NCNAME_START_CLASS}][#{NCNAME_CHAR_CLASS}]*\z/
      NAME = /\A[:#{NCNAME_START_CLASS}][:#{NCNAME_CHAR_CLASS}]*\z/
      NMTOKEN = /\A[:#{NCNAME_CHAR_CLASS}]+\z/

      INTEGER_LEXICAL = /\A[+-]?[0-9]+\z/
      DECIMAL_LEXICAL = /\A[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)\z/
      FLOAT_LEXICAL = /\A(?:[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[Ee][+-]?[0-9]+)?|[+-]?INF|NaN)\z/
      BOOLEAN_LEXICAL = /\A(?:true|false|0|1)\z/
      LANGUAGE_LEXICAL = /\A[A-Za-z]{1,8}(?:-[A-Za-z0-9]{1,8})*\z/
      HEX_LEXICAL = /\A(?:[0-9A-Fa-f]{2})*\z/
      BASE64_LEXICAL = /\A(?:[A-Za-z0-9+\/]{4})*(?:[A-Za-z0-9+\/]{2}==|[A-Za-z0-9+\/]{3}=)?\z/

      DATE_PART = /-?(?:[1-9][0-9]{3,}|0[0-9]{3})-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12][0-9]|3[01])/
      TIME_PART = /(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]+)?/
      ZONE = /(?:Z|[+-](?:0[0-9]|1[0-3]):[0-5][0-9]|14:00)/
      DATE_LEXICAL = /\A#{DATE_PART}#{ZONE}?\z/
      TIME_LEXICAL = /\A#{TIME_PART}#{ZONE}?\z/
      DATE_TIME_LEXICAL = /\A#{DATE_PART}T#{TIME_PART}#{ZONE}?\z/
      DATE_TIME_STAMP_LEXICAL = /\A#{DATE_PART}T#{TIME_PART}#{ZONE}\z/
      G_YEAR_LEXICAL = /\A-?(?:[1-9][0-9]{3,}|0[0-9]{3})#{ZONE}?\z/
      G_YEAR_MONTH_LEXICAL = /\A-?(?:[1-9][0-9]{3,}|0[0-9]{3})-(?:0[1-9]|1[0-2])#{ZONE}?\z/
      G_MONTH_LEXICAL = /\A--(?:0[1-9]|1[0-2])#{ZONE}?\z/
      G_DAY_LEXICAL = /\A---(?:0[1-9]|[12][0-9]|3[01])#{ZONE}?\z/
      G_MONTH_DAY_LEXICAL = /\A--(?:0[1-9]|1[0-2])-(?:0[1-9]|[12][0-9]|3[01])#{ZONE}?\z/
      DURATION_LEXICAL = /\A-?P(?:[0-9]+Y)?(?:[0-9]+M)?(?:[0-9]+D)?(?:T(?:[0-9]+H)?(?:[0-9]+M)?(?:[0-9]+(?:\.[0-9]+)?S)?)?\z/

      MONTH_DAYS = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31].freeze

      private_constant :NCNAME_START_CLASS, :NCNAME_CHAR_CLASS, :NCNAME,
                       :NAME, :NMTOKEN, :INTEGER_LEXICAL, :DECIMAL_LEXICAL,
                       :FLOAT_LEXICAL, :BOOLEAN_LEXICAL, :LANGUAGE_LEXICAL,
                       :HEX_LEXICAL, :BASE64_LEXICAL, :DATE_PART,
                       :TIME_PART, :ZONE, :DATE_LEXICAL, :TIME_LEXICAL,
                       :DATE_TIME_LEXICAL, :DATE_TIME_STAMP_LEXICAL,
                       :G_YEAR_LEXICAL, :G_YEAR_MONTH_LEXICAL,
                       :G_MONTH_LEXICAL, :G_DAY_LEXICAL,
                       :G_MONTH_DAY_LEXICAL, :DURATION_LEXICAL, :MONTH_DAYS

      # whiteSpace=collapse, shared by token and its derivatives.
      def collapsed(lexical)
        lexical.gsub(Moxml::RactorLocal.regexp(/[ \t\r\n]+/), " ").strip
      end

      def ncname?(lexical)
        Moxml::RactorLocal.regexp(NCNAME).match?(lexical)
      end

      # A QName is an optional NCName prefix, a colon, and an NCName
      # local part. The "xmlns" prefix is reserved (Namespaces in
      # XML) and never a legal QName prefix.
      def qname?(lexical)
        prefix, colon, local = lexical.partition(":")
        return ncname?(lexical) if colon.empty?

        return false if prefix == "xmlns"

        ncname?(prefix) && ncname?(local)
      end

      # List lexical spaces are whitespace-separated items, at least
      # one; every item must be a valid item-type lexical.
      def list?(lexical, &block)
        items = lexical.split(Moxml::RactorLocal.regexp(/[ \t\r\n]+/)).reject(&:empty?)
        !items.empty? && items.all?(&block)
      end

      # The grammar admits a bare "T" and the empty body; the
      # lexical space requires at least one component, and a "T"
      # must be followed by one.
      def duration?(lexical)
        return false unless Moxml::RactorLocal.regexp(DURATION_LEXICAL).match?(lexical)

        body = lexical.sub(Moxml::RactorLocal.regexp(/\A-?P/), "")
        if (time_at = body.index("T"))
          Moxml::RactorLocal.regexp(/[0-9]/).match?(body[(time_at + 1)..].to_s)
        else
          Moxml::RactorLocal.regexp(/[0-9]/).match?(body)
        end
      end

      # [0-9](?=[X]) in place of [0-9]+[X]: a component's digits are
      # unbounded in xs:duration, and the quantified form is the
      # polynomial-ReDoS shape (CodeQL rb/polynomial-redos); the
      # lookahead tests each position once.
      def day_time_duration?(lexical)
        return false unless duration?(lexical)

        head = lexical.split("T", 2).first.to_s
        !head.match?(Moxml::RactorLocal.regexp(/[0-9](?=[YM])/))
      end

      def year_month_duration?(lexical)
        duration?(lexical) && !lexical.match?(Moxml::RactorLocal.regexp(/[0-9](?=D)/)) &&
          !lexical.include?("T")
      end

      def leap_year?(year)
        ((year % 4).zero? && !(year % 100).zero?) || (year % 400).zero?
      end

      # Dates carry calendar validity in their lexical space: the
      # day must exist for the month and year (Gregorian, leap
      # rules on the absolute year).
      def calendar_date?(year, month, day)
        return false unless month.between?(1, 12)

        limit = MONTH_DAYS[month - 1]
        limit += 1 if month == 2 && leap_year?(year.abs)
        day.between?(1, limit)
      end

      def date_fields(lexical)
        match = Moxml::RactorLocal.regexp(/\A(-?[0-9]{4,})-([0-9]{2})-([0-9]{2})/).match(lexical)
        return unless match

        match.captures.map { |field| Integer(field) }
      end

      # The answer is total: a lexical whose date part does not
      # parse is invalid (false), never nil — consumers pin strict
      # booleans on this face (#485 follow-up).
      def with_date_fields(lexical)
        year, month, day = date_fields(lexical)
        return false unless year

        yield(year, month, day)
      end

      # The supported "xs:NAME" spellings (the CHECKERS keys).
      def names
        CHECKERS.keys
      end

      def integer?(lexical)
        Moxml::RactorLocal.regexp(INTEGER_LEXICAL).match?(lexical)
      end

      def bounded?(value, min, max)
        (min.nil? || value >= min) && (max.nil? || value <= max)
      end

      private_class_method :collapsed, :ncname?, :qname?, :list?,
                           :duration?, :day_time_duration?,
                           :year_month_duration?, :leap_year?,
                           :calendar_date?, :date_fields,
                           :with_date_fields, :integer?, :bounded?

      # Each built-in maps to a shareable checker spec — [kind, *args] —
      # instead of a lambda: a Proc is never shareable, so a worker Ractor
      # could not read the table (#836). `check` is the single dispatch.
      CHECKERS = RactorLocal.shareable({
                                         "xs:anySimpleType" => [:always_true],
                                         "xs:anyAtomicType" => [:always_true],
                                         "xs:anyType" => [:always_true],
                                         "xs:string" => [:always_true],
                                         "xs:normalizedString" => [:always_true],
                                         "xs:token" => [:always_true],
                                         "xs:language" => [:match_collapsed, LANGUAGE_LEXICAL],
                                         "xs:Name" => [:match_collapsed, NAME],
                                         "xs:NCName" => [:ncname_collapsed],
                                         "xs:ID" => [:ncname_collapsed],
                                         "xs:IDREF" => [:ncname_collapsed],
                                         "xs:ENTITY" => [:ncname_collapsed],
                                         "xs:NMTOKEN" => [:match_collapsed, NMTOKEN],
                                         "xs:IDREFS" => [:list_ncname],
                                         "xs:ENTITIES" => [:list_ncname],
                                         "xs:NMTOKENS" => [:list_match, NMTOKEN],
                                         "xs:boolean" => [:match, BOOLEAN_LEXICAL],
                                         "xs:decimal" => [:match, DECIMAL_LEXICAL],
                                         "xs:precisionDecimal" => [:match, FLOAT_LEXICAL],
                                         "xs:float" => [:match, FLOAT_LEXICAL],
                                         "xs:double" => [:match, FLOAT_LEXICAL],
                                         "xs:integer" => [:integer],
                                         "xs:nonPositiveInteger" => [:bounded_integer, nil, 0],
                                         "xs:negativeInteger" => [:bounded_integer, nil, -1],
                                         "xs:long" => [:bounded_integer, -(2**63), (2**63) - 1],
                                         "xs:int" => [:bounded_integer, -(2**31), (2**31) - 1],
                                         "xs:short" => [:bounded_integer, -32_768, 32_767],
                                         "xs:byte" => [:bounded_integer, -128, 127],
                                         "xs:nonNegativeInteger" => [:bounded_integer, 0, nil],
                                         "xs:positiveInteger" => [:bounded_integer, 1, nil],
                                         "xs:unsignedLong" => [:bounded_integer, 0, (2**64) - 1],
                                         "xs:unsignedInt" => [:bounded_integer, 0, (2**32) - 1],
                                         "xs:unsignedShort" => [:bounded_integer, 0, 65_535],
                                         "xs:unsignedByte" => [:bounded_integer, 0, 255],
                                         "xs:duration" => [:duration],
                                         "xs:dayTimeDuration" => [:day_time_duration],
                                         "xs:yearMonthDuration" => [:year_month_duration],
                                         "xs:dateTime" => [:date_time],
                                         "xs:dateTimeStamp" => [:date_time_stamp],
                                         "xs:time" => [:match, TIME_LEXICAL],
                                         "xs:date" => [:date],
                                         "xs:gYear" => [:match, G_YEAR_LEXICAL],
                                         "xs:gYearMonth" => [:g_year_month],
                                         "xs:gMonth" => [:match, G_MONTH_LEXICAL],
                                         "xs:gDay" => [:match, G_DAY_LEXICAL],
                                         "xs:gMonthDay" => [:g_month_day],
                                         "xs:hexBinary" => [:match, HEX_LEXICAL],
                                         "xs:base64Binary" => [:base64],
                                         "xs:anyURI" => [:always_true],
                                         "xs:QName" => [:qname_collapsed],
                                         "xs:NOTATION" => [:qname_collapsed],
                                       })

      def check(spec, lexical)
        case spec[0]
        when :always_true then true
        when :match then Moxml::RactorLocal.regexp(spec[1]).match?(lexical)
        when :match_collapsed then Moxml::RactorLocal.regexp(spec[1]).match?(collapsed(lexical))
        when :ncname_collapsed then ncname?(collapsed(lexical))
        when :qname_collapsed then qname?(collapsed(lexical))
        when :list_ncname then list?(lexical) { |item| ncname?(item) }
        when :list_match then list?(lexical) { |item| Moxml::RactorLocal.regexp(spec[1]).match?(item) }
        when :integer then integer?(lexical)
        when :bounded_integer then integer?(lexical) && bounded?(Integer(lexical), spec[1], spec[2])
        when :duration then duration?(lexical)
        when :day_time_duration then day_time_duration?(lexical)
        when :year_month_duration then year_month_duration?(lexical)
        when :date then date?(lexical, DATE_LEXICAL)
        when :date_time then date?(lexical, DATE_TIME_LEXICAL)
        when :date_time_stamp then date?(lexical, DATE_TIME_STAMP_LEXICAL)
        when :g_year_month then g_year_month?(lexical)
        when :g_month_day then g_month_day?(lexical)
        when :base64 then Moxml::RactorLocal.regexp(BASE64_LEXICAL).match?(lexical.delete(" \t\r\n"))
        else raise ArgumentError, "unknown checker #{spec[0].inspect}"
        end
      end

      def date?(lexical, pattern)
        with_date_fields(lexical) do |y, m, d|
          Moxml::RactorLocal.regexp(pattern).match?(lexical) && calendar_date?(y, m, d)
        end
      end

      def g_year_month?(lexical)
        Moxml::RactorLocal.regexp(G_YEAR_MONTH_LEXICAL).match?(lexical) &&
          with_date_fields("#{lexical.sub(Moxml::RactorLocal.regexp(/(?:Z|[+-][0-9]{2}:[0-9]{2})\z/), '')}-01") do |y, m, d|
            calendar_date?(y, m, d)
          end
      end

      def g_month_day?(lexical)
        match = Moxml::RactorLocal.regexp(/\A--([0-9]{2})-([0-9]{2})/).match(lexical)
        return false unless match

        month = Integer(match[1])
        limit = MONTH_DAYS[month - 1]
        limit += 1 if month == 2
        Moxml::RactorLocal.regexp(G_MONTH_DAY_LEXICAL).match?(lexical) &&
          Integer(match[2]).between?(1, limit)
      end

      private_class_method :check, :date?, :g_year_month?, :g_month_day?

      # The cross-language conformance dataset (#496): the model's
      # builtin-lexical answers as data, pinned BY the Ruby suite
      # (spec/moxml/xsd_conformance_cases_spec.rb) and exported to
      # conformance/moxml-conformance.json by `rake conformance:export`
      # — moxml-rs and moxml-ts run the same rows. Each row:
      # [type, lexical, expected].
      CONFORMANCE_CASES = RactorLocal.shareable([
        # token family / collapse
        ["xs:token", "a  b", true],
        ["xs:ID", " id ", true],
        ["xs:NMTOKEN", "\tx ", true],
        ["xs:ID", "1d", false],
        # unbounded integers
        ["xs:integer", "1" * 29, true],
        ["xs:positiveInteger", "1" * 29, true],
        ["xs:nonNegativeInteger", "1" * 29, true],
        ["xs:negativeInteger", "-1#{'0' * 20}", true],
        ["xs:nonPositiveInteger", "0", true],
        ["xs:nonPositiveInteger", "-0", true],
        # bounded integers
        ["xs:long", "9223372036854775807", true],
        ["xs:long", "9223372036854775808", false],
        ["xs:unsignedLong", "18446744073709551615", true],
        ["xs:unsignedLong", "18446744073709551616", false],
        ["xs:byte", "128", false],
        ["xs:unsignedByte", "256", false],
        # float/decimal spellings
        ["xs:float", "+INF", true],
        ["xs:double", "-INF", true],
        ["xs:float", "NaN", true],
        ["xs:float", "1.5E-3", true],
        ["xs:decimal", "5.", true],
        ["xs:decimal", ".5", true],
        ["xs:decimal", "1e3", false],
        # calendar
        ["xs:date", "2024-02-29", true],
        ["xs:date", "1999-02-29", false],
        ["xs:date", "2024-04-31", false],
        ["xs:date", "2024-13-01", false],
        ["xs:date", "not-a-date", false],
        ["xs:dateTime", "2024-02-29T23:59:59Z", true],
        ["xs:dateTime", "1999-02-29T00:00:00", false],
        ["xs:dateTime", "not-a-date", false],
        ["xs:dateTimeStamp", "2024-02-29T00:00:00Z", true],
        ["xs:dateTimeStamp", "2024-02-29T00:00:00", false],
        ["xs:time", "23:59:59.999+05:30", true],
        ["xs:time", "24:00:00", false],
        ["xs:time", "25:20:00", false],
        ["xs:time", "13:20:60", false],
        ["xs:gYearMonth", "2024-02Z", true],
        ["xs:gYearMonth", "2024-13", false],
        ["xs:gMonthDay", "--02-29", true],
        ["xs:gMonthDay", "--02-30", false],
        ["xs:gDay", "---31", true],
        ["xs:gDay", "---32", false],
        # duration
        ["xs:duration", "P1Y2M3DT4H5M6.5S", true],
        ["xs:duration", "PT0S", true],
        ["xs:duration", "-P1D", true],
        ["xs:duration", "P", false],
        ["xs:duration", "PT", false],
        ["xs:duration", "P1Y2MT", false],
        ["xs:duration", "P200.5Y", false],
        ["xs:dayTimeDuration", "P1DT2H", true],
        ["xs:dayTimeDuration", "P1Y", false],
        ["xs:yearMonthDuration", "P1Y2M", true],
        ["xs:yearMonthDuration", "P1D", false],
        ["xs:yearMonthDuration", "P1YT1H", false],
        # binary
        ["xs:base64Binary", "aGVsbG8=", true],
        ["xs:base64Binary", "abcd", true],
        ["xs:base64Binary", "abcde", false],
        ["xs:base64Binary", "a b", false],
        ["xs:hexBinary", "0A", true],
        ["xs:hexBinary", "0AB", false],
        # QName family
        ["xs:QName", "foo", true],
        ["xs:QName", "ns:foo", true],
        ["xs:QName", "xmlns:xsi", false],
        ["xs:QName", ":foo", false],
        ["xs:QName", "a:b:c", false],
        ["xs:NOTATION", "foo", true],
        # lists: items, not characters
        ["xs:IDREFS", "a b", true],
        ["xs:IDREFS", "a", true],
        ["xs:IDREFS", "", false],
        ["xs:NMTOKENS", "a.b-c:d e", true],
        ["xs:ENTITIES", "a 1", false],
        # open lexical spaces
        ["xs:string", "anything <>&", true],
        ["xs:anyURI", "http://example.com/a b", true],
        ["xs:boolean", "true", true],
        ["xs:boolean", "0", true],
        ["xs:boolean", "TRUE", false],
        ["xs:language", "en-US", true],
        ["xs:language", "en_US", false],
        ["xs:Name", "a:b", true],
        ["xs:NCName", "a:b", false],
      ].map(&:freeze).freeze)

      private_constant :CHECKERS
    end
  end
end
