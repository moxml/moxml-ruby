# frozen_string_literal: true

require "json"

module Moxml
  module XPath2
    # XPath 2.0/3.0/3.1 function library for the reference engine.
    #
    # Standard functions live in the default / `fn:` namespace,
    # constructors in `xs:`, maps in `map:`, arrays in `array:`.
    # Arguments arrive as evaluated sequences (Ruby Arrays of items);
    # the return value is always a sequence.
    module Functions
      XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"

      BUILTIN_FUNCTION_NAMES = %w[
        true false not boolean position last current-dateTime current-date
        current-time implicit-timezone exists empty count string data concat
        string-join string-length normalize-space upper-case lower-case
        translate contains starts-with ends-with substring-before
        substring-after substring matches replace tokenize number abs floor
        ceiling round round-half-to-even min max sum avg distinct-values
        index-of insert-before remove reverse subsequence unordered
        zero-or-one one-or-more exactly-one head tail deep-equal root
        base-uri document-uri name local-name namespace-uri node-name lang
        year-from-date month-from-date day-from-date timezone-from-date
        year-from-dateTime month-from-dateTime day-from-dateTime
        hours-from-dateTime minutes-from-dateTime seconds-from-dateTime
        timezone-from-dateTime hours-from-time minutes-from-time
        seconds-from-time timezone-from-time years-from-duration
        months-from-duration days-from-duration hours-from-duration
        minutes-from-duration seconds-from-duration local-name-from-QName
        namespace-uri-from-QName dateTime parse-json for-each filter
        fold-left fold-right function-arity apply error format-number
        format-date format-dateTime format-time compare codepoint-equal
        codepoints-to-string string-to-codepoints encode-for-uri iri-to-uri
        escape-html-uri resolve-uri static-base-uri default-collation
        in-scope-prefixes namespace-uri-for-prefix nilled
      ].freeze

      module_function

      def known_builtin?(local_name)
        BUILTIN_FUNCTION_NAMES.include?(local_name)
      end

      def call(name, args, ctx)
        prefix, local = split_name(name)
        case prefix
        when nil, "fn"
          call_builtin(local, args, ctx)
        when "xs", "xsd"
          call_constructor(local, args, ctx)
        when "map"
          call_map(local, args, ctx)
        when "array"
          call_array(local, args, ctx)
        else
          call_extension(name, args, ctx)
        end
      end

      def split_name(name)
        if name.include?(":")
          prefix, local = name.split(":", 2)
          [prefix, local]
        else
          [nil, name]
        end
      end

      def arity!(name, args, min, max = min)
        return if args.size.between?(min, max)

        expected = min == max ? min.to_s : "#{min}..#{max}"
        XPath2.function_error(
          name,
          "XPST0017: #{name}() expects #{expected} argument(s), " \
          "got #{args.size}",
        )
      end

      def call_builtin(name, args, ctx)
        case name
        when "true"
          arity!(name, args, 0)
          [Atomic.new(:boolean, true)]
        when "false"
          arity!(name, args, 0)
          [Atomic.new(:boolean, false)]
        when "not"
          arity!(name, args, 1)
          [Atomic.new(:boolean, !Values.ebv(args[0]))]
        when "boolean"
          arity!(name, args, 1)
          [Atomic.new(:boolean, Values.ebv(args[0]))]
        when "position"
          arity!(name, args, 0)
          position = ctx.position
          if position.nil?
            raise XPath2.evaluation_error("XPDY0002",
                                          "position() has no context position")
          end
          [Atomic.new(:integer, position)]
        when "last"
          arity!(name, args, 0)
          size = ctx.size
          if size.nil?
            raise XPath2.evaluation_error("XPDY0002",
                                          "last() has no context size")
          end
          [Atomic.new(:integer, size)]
        when "current-dateTime"
          arity!(name, args, 0)
          [Atomic.new(:dateTime, ctx.interpreter.current_datetime)]
        when "current-date"
          arity!(name, args, 0)
          dt = ctx.interpreter.current_datetime
          [Atomic.new(:date, ::DateTime.new(dt.year, dt.month, dt.day,
                                            0, 0, 0, dt.zone))]
        when "current-time"
          arity!(name, args, 0)
          dt = ctx.interpreter.current_datetime
          [Atomic.new(:time, ::DateTime.new(1972, 12, 31, dt.hour, dt.minute,
                                            dt.sec + dt.second_fraction,
                                            dt.zone))]
        when "implicit-timezone"
          arity!(name, args, 0)
          [implicit_timezone(ctx)]
        when "exists"
          arity!(name, args, 1)
          [Atomic.new(:boolean, !args[0].empty?)]
        when "empty"
          arity!(name, args, 1)
          [Atomic.new(:boolean, args[0].empty?)]
        when "count"
          arity!(name, args, 1)
          [Atomic.new(:integer, args[0].size)]
        when "string"
          fn_string(args, ctx)
        when "data"
          fn_data(args, ctx)
        when "concat"
          fn_concat(args)
        when "string-join"
          fn_string_join(args)
        when "string-length"
          arity!(name, args, 0, 1)
          text = args.empty? ? fn_string([], ctx).first.to_s : string_arg(args[0])
          [Atomic.new(:integer, text.length)]
        when "normalize-space"
          fn_normalize_space(args, ctx)
        when "upper-case"
          arity!(name, args, 1)
          [Atomic.new(:string, string_arg(args[0]).upcase)]
        when "lower-case"
          arity!(name, args, 1)
          [Atomic.new(:string, string_arg(args[0]).downcase)]
        when "translate"
          fn_translate(args)
        when "contains"
          arity!(name, args, 2)
          [Atomic.new(:boolean,
                      string_arg(args[0]).include?(string_arg(args[1])))]
        when "starts-with"
          arity!(name, args, 2)
          [Atomic.new(:boolean,
                      string_arg(args[0]).start_with?(string_arg(args[1])))]
        when "ends-with"
          arity!(name, args, 2)
          [Atomic.new(:boolean,
                      string_arg(args[0]).end_with?(string_arg(args[1])))]
        when "substring-before"
          fn_substring_before(args)
        when "substring-after"
          fn_substring_after(args)
        when "substring"
          fn_substring(args)
        when "matches"
          fn_matches(args)
        when "replace"
          fn_replace(args)
        when "tokenize"
          fn_tokenize(args)
        when "number"
          fn_number(args, ctx)
        when "abs"
          fn_abs(args)
        when "floor"
          fn_rounding(args, :floor)
        when "ceiling"
          fn_rounding(args, :ceiling)
        when "round"
          fn_round(args, half_even: false)
        when "round-half-to-even"
          fn_round(args, half_even: true)
        when "min"
          fn_min_max(args, :min)
        when "max"
          fn_min_max(args, :max)
        when "sum"
          fn_sum(args)
        when "avg"
          fn_avg(args)
        when "distinct-values"
          fn_distinct_values(args)
        when "index-of"
          fn_index_of(args)
        when "insert-before"
          fn_insert_before(args)
        when "remove"
          fn_remove(args)
        when "reverse"
          arity!(name, args, 1)
          args[0].reverse
        when "subsequence"
          fn_subsequence(args)
        when "unordered"
          arity!(name, args, 1)
          args[0]
        when "zero-or-one"
          arity!(name, args, 1)
          cardinality(args[0], :zero_or_one)
        when "one-or-more"
          arity!(name, args, 1)
          cardinality(args[0], :one_or_more)
        when "exactly-one"
          arity!(name, args, 1)
          cardinality(args[0], :exactly_one)
        when "head"
          arity!(name, args, 1)
          args[0].first ? [args[0].first] : []
        when "tail"
          arity!(name, args, 1)
          args[0][1..] || []
        when "deep-equal"
          fn_deep_equal(args)
        when "root"
          fn_root(args, ctx)
        when "base-uri"
          fn_base_uri(args, ctx)
        when "document-uri"
          fn_document_uri(args, ctx)
        when "name"
          fn_name(args, ctx)
        when "local-name"
          fn_local_name(args, ctx)
        when "namespace-uri"
          fn_namespace_uri(args, ctx)
        when "node-name"
          fn_node_name(args, ctx)
        when "lang"
          fn_lang(args, ctx)
        when "year-from-date"
          fn_temporal(args, :date, :year)
        when "month-from-date"
          fn_temporal(args, :date, :month)
        when "day-from-date"
          fn_temporal(args, :date, :day)
        when "timezone-from-date"
          fn_temporal(args, :date, :timezone)
        when "year-from-dateTime"
          fn_temporal(args, :dateTime, :year)
        when "month-from-dateTime"
          fn_temporal(args, :dateTime, :month)
        when "day-from-dateTime"
          fn_temporal(args, :dateTime, :day)
        when "hours-from-dateTime"
          fn_temporal(args, :dateTime, :hours)
        when "minutes-from-dateTime"
          fn_temporal(args, :dateTime, :minutes)
        when "seconds-from-dateTime"
          fn_temporal(args, :dateTime, :seconds)
        when "timezone-from-dateTime"
          fn_temporal(args, :dateTime, :timezone)
        when "hours-from-time"
          fn_temporal(args, :time, :hours)
        when "minutes-from-time"
          fn_temporal(args, :time, :minutes)
        when "seconds-from-time"
          fn_temporal(args, :time, :seconds)
        when "timezone-from-time"
          fn_temporal(args, :time, :timezone)
        when "years-from-duration"
          fn_duration_part(args, :years)
        when "months-from-duration"
          fn_duration_part(args, :months)
        when "days-from-duration"
          fn_duration_part(args, :days)
        when "hours-from-duration"
          fn_duration_part(args, :hours)
        when "minutes-from-duration"
          fn_duration_part(args, :minutes)
        when "seconds-from-duration"
          fn_duration_part(args, :seconds)
        when "local-name-from-QName"
          fn_qname_part(args, :local)
        when "namespace-uri-from-QName"
          fn_qname_part(args, :namespace)
        when "dateTime"
          fn_date_time_constructor(args)
        when "parse-json"
          fn_parse_json(args)
        when "for-each"
          fn_for_each(args, ctx)
        when "filter"
          fn_filter(args, ctx)
        when "fold-left"
          fn_fold_left(args, ctx)
        when "fold-right"
          fn_fold_right(args, ctx)
        when "function-arity"
          arity!("function-arity", args, 1)
          [Atomic.new(:integer, function_arg(args[0], "function-arity").arity)]
        when "apply"
          fn_apply(args, ctx)
        when "error"
          fn_error(args)
        when "format-number"
          fn_format_number(args, ctx)
        when "format-date"
          fn_format_date(args, ctx, :date)
        when "format-dateTime"
          fn_format_date(args, ctx, :dateTime)
        when "format-time"
          fn_format_date(args, ctx, :time)
        when "compare"
          fn_compare(args)
        when "codepoint-equal"
          fn_codepoint_equal(args)
        when "codepoints-to-string"
          fn_codepoints_to_string(args)
        when "string-to-codepoints"
          fn_string_to_codepoints(args)
        when "encode-for-uri"
          fn_encode_uri(args, :uri)
        when "iri-to-uri"
          fn_encode_uri(args, :iri)
        when "escape-html-uri"
          fn_encode_uri(args, :html)
        when "resolve-uri"
          fn_resolve_uri(args, ctx)
        when "static-base-uri"
          fn_static_base_uri(args, ctx)
        when "default-collation"
          arity!("default-collation", args, 0)
          [Atomic.new(:string, DEFAULT_COLLATION)]
        when "in-scope-prefixes"
          fn_in_scope_prefixes(args)
        when "namespace-uri-for-prefix"
          fn_namespace_uri_for_prefix(args)
        when "nilled"
          fn_nilled(args)
        else
          call_extension(name, args, ctx)
        end
      end

      # Dispatch a function outside the built-in library to the host
      # language's resolver (XSLT functions, xsl:function), raising the
      # standard unknown-function error when nothing resolves it.
      def call_extension(name, args, ctx)
        result = ctx.interpreter.call_extension_function(name, args, ctx)
        return result unless result.nil?

        XPath2.function_error(
          name, "XPST0017: unknown function #{name}()"
        )
      end

      # --- Argument helpers ------------------------------------------

      def string_arg(sequence, what = "argument")
        item = Values.single_item(sequence, what)
        return "" if item.nil?

        atomic = Values.atomize_item(item)
        unless atomic.string_like?
          raise XPath2.evaluation_error(
            "XPTY0004",
            "#{what} must be a string, got xs:#{atomic.type}",
          )
        end
        atomic.to_s
      end

      def required_string(sequence, what = "argument")
        item = Values.single_item(sequence, what)
        if item.nil?
          raise XPath2.evaluation_error("XPTY0004", "#{what} is required")
        end

        string_arg(sequence, what)
      end

      def string_like_item(item)
        atomic = Values.atomize_item(item)
        unless atomic.string_like?
          raise XPath2.evaluation_error(
            "XPTY0004",
            "expected xs:string, got xs:#{atomic.type}",
          )
        end
        atomic.to_s
      end

      def numeric_arg(sequence, what = "argument")
        atomic = Values.as_optional_atomic(sequence, what)
        return nil if atomic.nil?

        atomic = Atomic.cast(atomic, :double) if atomic.type == :untypedAtomic
        unless atomic.numeric?
          raise XPath2.evaluation_error(
            "XPTY0004",
            "#{what} must be numeric, got xs:#{atomic.type}",
          )
        end
        atomic
      end

      def to_float(atomic)
        atomic.value.to_f
      end

      def context_item(ctx)
        item = ctx.item
        if item.nil?
          raise XPath2.evaluation_error("XPDY0002",
                                        "the context item is absent")
        end
        item
      end

      def node_or_empty_arg(args, ctx)
        if args.empty?
          item = context_item(ctx)
          unless item.is_a?(Moxml::Node)
            raise XPath2.evaluation_error(
              "XPTY0004", "context item is not a node"
            )
          end
          return item
        end

        sequence = args[0]
        return nil if sequence.empty?
        if sequence.size > 1 || !sequence.first.is_a?(Moxml::Node)
          raise XPath2.evaluation_error(
            "XPTY0004", "argument must be a node"
          )
        end

        sequence.first
      end

      # --- String functions ------------------------------------------

      def fn_string(args, ctx)
        arity!("string", args, 0, 1)
        item = if args.empty?
                 context_item(ctx)
               else
                 Values.single_item(args[0], "string argument")
               end
        return [Atomic.new(:string, "")] if item.nil?

        [Atomic.new(:string, Values.string_value(item))]
      end

      def fn_normalize_space(args, ctx)
        arity!("normalize-space", args, 0, 1)
        text = if args.empty?
                 Values.string_value(context_item(ctx))
               else
                 string_arg(args[0])
               end
        normalized = text.gsub(Moxml::RactorLocal.regexp(/[ \t\r\n]+/), " ")
          .delete_prefix(" ").delete_suffix(" ")
        [Atomic.new(:string, normalized)]
      end

      def fn_data(args, ctx)
        arity!("data", args, 0, 1)
        if args.empty?
          [Values.atomize_item(context_item(ctx))]
        else
          Values.atomize(args[0])
        end
      end

      def fn_concat(args)
        arity!("concat", args, 2, Float::INFINITY)
        parts = args.map do |sequence|
          item = Values.single_item(sequence, "concat argument")
          item.nil? ? "" : Values.atomize_item(item).to_s
        end
        [Atomic.new(:string, parts.join)]
      end

      def fn_string_join(args)
        arity!("string-join", args, 1, 2)
        parts = Values.as_string_sequence(args[0], "string-join sequence")
        separator = args.size == 2 ? string_arg(args[1], "separator") : ""
        [Atomic.new(:string, parts.join(separator))]
      end

      def fn_translate(args)
        arity!("translate", args, 3)
        source = string_arg(args[0])
        map_string = string_arg(args[1])
        replacement = string_arg(args[2])
        mapping = {}
        map_string.each_char.with_index do |char, index|
          mapping[char] ||= replacement[index]
        end
        result = source.each_char.map do |char|
          if mapping.key?(char)
            mapping[char].to_s
          else
            char
          end
        end.join
        [Atomic.new(:string, result)]
      end

      def fn_substring_before(args)
        arity!("substring-before", args, 2)
        haystack = string_arg(args[0])
        needle = string_arg(args[1])
        return [Atomic.new(:string, "")] if needle.empty?

        index = haystack.index(needle)
        [Atomic.new(:string, index ? haystack[0...index] : "")]
      end

      def fn_substring_after(args)
        arity!("substring-after", args, 2)
        haystack = string_arg(args[0])
        needle = string_arg(args[1])
        return [Atomic.new(:string, haystack)] if needle.empty?

        index = haystack.index(needle)
        [Atomic.new(:string, index ? haystack[(index + needle.length)..] : "")]
      end

      def fn_substring(args)
        arity!("substring", args, 2, 3)
        source = string_arg(args[0])
        start_atomic = numeric_arg(args[1], "substring start")
        return [Atomic.new(:string, "")] if start_atomic.nil?

        start = to_float(start_atomic)
        return [Atomic.new(:string, "")] if start.nan?

        start_rounded = Values.round_toward_positive_infinity(start)
        length_rounded = nil
        if args.size == 3
          length_atomic = numeric_arg(args[2], "substring length")
          return [Atomic.new(:string, "")] if length_atomic.nil?

          length = to_float(length_atomic)
          return [Atomic.new(:string, "")] if length.nan?

          length_rounded = Values.round_toward_positive_infinity(length)
        end

        result = source.chars.each_with_index.filter_map do |char, index|
          position = index + 1
          next unless position >= start_rounded
          if length_rounded &&
              position >= start_rounded + length_rounded
            next
          end

          char
        end.join
        [Atomic.new(:string, result)]
      end

      def fn_matches(args)
        arity!("matches", args, 2, 3)
        input = string_arg(args[0], "matches input")
        pattern = required_string(args[1], "matches pattern")
        flags = args.size == 3 ? string_arg(args[2], "matches flags") : ""
        [Atomic.new(:boolean, Regex.matches?(input, pattern, flags))]
      end

      def fn_replace(args)
        arity!("replace", args, 3, 4)
        input = string_arg(args[0], "replace input")
        pattern = required_string(args[1], "replace pattern")
        replacement = required_string(args[2], "replace replacement")
        flags = args.size == 4 ? string_arg(args[3], "replace flags") : ""
        result = Regex.replace(input, pattern, replacement, flags)
        [Atomic.new(:string, result)]
      end

      def fn_tokenize(args)
        arity!("tokenize", args, 2, 3)
        input = string_arg(args[0], "tokenize input")
        pattern = required_string(args[1], "tokenize pattern")
        flags = args.size == 3 ? string_arg(args[2], "tokenize flags") : ""
        Regex.tokenize(input, pattern, flags).map do |piece|
          Atomic.new(:string, piece)
        end
      end

      # --- Numeric functions -----------------------------------------

      def fn_number(args, ctx)
        arity!("number", args, 0, 1)
        atomic = if args.empty?
                   Values.atomize_item(context_item(ctx))
                 else
                   Values.as_optional_atomic(args[0], "number argument")
                 end
        return [Atomic.new(:double, Float::NAN)] if atomic.nil?

        value = case atomic.type
                when :boolean then atomic.value ? 1.0 : 0.0
                when :integer, :decimal, :double, :float then atomic.value.to_f
                when :string, :untypedAtomic, :anyURI
                  parse_number_string(atomic.value.to_s)
                else
                  Float::NAN
                end
        [Atomic.new(:double, value)]
      end

      def parse_number_string(text)
        Atomic.parse_double(text.strip)
      rescue ArgumentError
        Float::NAN
      end

      def fn_abs(args)
        arity!("abs", args, 1)
        atomic = numeric_arg(args[0], "abs argument")
        return [] if atomic.nil?

        [Atomic.new(atomic.type, atomic.value.abs)]
      end

      def fn_rounding(args, mode)
        arity!(mode.to_s, args, 1)
        atomic = numeric_arg(args[0], "#{mode} argument")
        return [] if atomic.nil?

        value = atomic.value
        method = mode == :floor ? :floor : :ceil
        result = case atomic.type
                 when :integer then value
                 when :decimal then value.public_send(method).to_r
                 when :double, :float
                   if value.nan? || value.infinite?
                     value
                   else
                     value.public_send(method).to_f
                   end
                 end
        [Atomic.new(atomic.type, result)]
      end

      def fn_round(args, half_even:)
        name = half_even ? "round-half-to-even" : "round"
        arity!(name, args, 1, 2)
        atomic = numeric_arg(args[0], "#{name} argument")
        return [] if atomic.nil?

        precision_atomic = args.size == 2 ? Values.as_integer(args[1], "precision") : nil
        precision = precision_atomic&.value || 0
        [round_atomic(atomic, precision, half_even: half_even)]
      end

      def round_atomic(atomic, precision, half_even:)
        value = atomic.value
        case atomic.type
        when :integer
          return atomic if precision >= 0

          scale = 10**(-precision)
          quotient = Rational(value, scale)
          rounded = round_rational(quotient, half_even)
          Atomic.new(:integer, rounded * scale)
        when :decimal
          scale = 10**precision
          scaled = value * scale
          rounded = round_rational(scaled, half_even)
          Atomic.new(:decimal, rounded.to_r / scale.to_r)
        when :double, :float
          return atomic if value.nan? || value.infinite?

          if half_even
            Atomic.new(atomic.type, value.round(precision, half: :even).to_f)
          else
            scale = 10.0**precision
            scaled = value * scale
            Atomic.new(atomic.type, (scaled + 0.5).floor.to_f / scale)
          end
        end
      end

      def round_rational(value, half_even)
        if half_even
          value.round(0, half: :even).to_i
        else
          (value + Rational(1, 2)).floor
        end
      end

      def fn_min_max(args, mode)
        arity!(mode.to_s, args, 1)
        atoms = Values.atomize(args[0])
        return [] if atoms.empty?

        atoms = atoms.map do |atomic|
          atomic.type == :untypedAtomic ? Atomic.cast(atomic, :double) : atomic
        end
        numeric_types = atoms.select(&:numeric?).map(&:type)
        if numeric_types.any? && numeric_types.size == atoms.size
          target = Values.promote_type(*numeric_types)
          atoms = atoms.map { |atomic| Atomic.cast(atomic, target) }
        end

        atoms.each_cons(2) do |left, right|
          Values.compare_atomics(left, right, :eq)
        end

        best = atoms.first
        atoms[1..].each do |candidate|
          operator = mode == :min ? :lt : :gt
          best = candidate if Values.compare_atomics(candidate, best, operator)
        end
        [best]
      end

      def fn_sum(args)
        arity!("sum", args, 1, 2)
        atoms = Values.atomize(args[0])
        if atoms.empty?
          return args.size == 2 ? args[1] : [Atomic.new(:integer, 0)]
        end

        atoms = atoms.map do |atomic|
          atomic.type == :untypedAtomic ? Atomic.cast(atomic, :double) : atomic
        end
        unless atoms.all?(&:numeric?)
          raise XPath2.evaluation_error(
            "XPTY0004", "sum() requires numeric values"
          )
        end

        total = atoms.first
        atoms[1..].each do |atomic|
          total = Values.arithmetic([total], [atomic], :add).first
        end
        [total]
      end

      def fn_avg(args)
        arity!("avg", args, 1)
        atoms = Values.atomize(args[0])
        return [] if atoms.empty?

        total = fn_sum([args[0]]).first
        Values.arithmetic([total], [Atomic.new(:integer, atoms.size)], :div)
      end

      # --- Sequence functions ----------------------------------------

      def fn_distinct_values(args)
        arity!("distinct-values", args, 1, 2)
        seen = []
        Values.atomize(args[0]).each do |atomic|
          atomic = Atomic.cast(atomic, :string) if atomic.type == :untypedAtomic
          next if seen.any? { |other| Atomic.same_value?(other, atomic) }

          seen << atomic
        end
        seen
      end

      def fn_index_of(args)
        arity!("index-of", args, 2, 3)
        search = Values.single_item(args[1], "search value")
        if search.nil?
          raise XPath2.evaluation_error("XPTY0004",
                                        "index-of search value is required")
        end
        search = Values.atomize_item(search)
        search = Atomic.cast(search, :string) if search.type == :untypedAtomic

        result = []
        Values.atomize(args[0]).each_with_index do |atomic, index|
          atomic = Atomic.cast(atomic, :string) if atomic.type == :untypedAtomic
          result << Atomic.new(:integer, index + 1) if Atomic.same_value?(atomic, search)
        end
        result
      end

      def fn_insert_before(args)
        arity!("insert-before", args, 3)
        sequence = args[0]
        position = Values.as_integer(args[1], "insert-before position")
        if position.nil?
          raise XPath2.evaluation_error("XPTY0004",
                                        "insert-before position is required")
        end

        pos = position.value
        insertion = args[2]
        index = if pos < 1
                  0
                elsif pos > sequence.size
                  sequence.size
                else
                  pos - 1
                end
        sequence[0...index] + insertion + sequence[index..]
      end

      def fn_remove(args)
        arity!("remove", args, 2)
        sequence = args[0]
        position = Values.as_integer(args[1], "remove position")
        if position.nil?
          raise XPath2.evaluation_error("XPTY0004",
                                        "remove position is required")
        end

        index = position.value
        return sequence if index < 1 || index > sequence.size

        sequence[0...(index - 1)] + sequence[index..]
      end

      def fn_subsequence(args)
        arity!("subsequence", args, 2, 3)
        sequence = args[0]
        start_atomic = numeric_arg(args[1], "subsequence start")
        return [] if start_atomic.nil?

        start = to_float(start_atomic)
        return [] if start.nan?

        start_rounded = Values.round_toward_positive_infinity(start)
        length_rounded = nil
        if args.size == 3
          length_atomic = numeric_arg(args[2], "subsequence length")
          return [] if length_atomic.nil?

          length = to_float(length_atomic)
          return [] if length.nan?

          length_rounded = Values.round_toward_positive_infinity(length)
        end

        sequence.each_with_index.filter_map do |item, index|
          position = index + 1
          next unless position >= start_rounded
          if length_rounded &&
              position >= start_rounded + length_rounded
            next
          end

          item
        end
      end

      def cardinality(sequence, mode)
        case mode
        when :zero_or_one
          if sequence.size > 1
            raise XPath2.evaluation_error("FORG0003", "zero-or-one() received more than one item")
          end
        when :one_or_more
          if sequence.empty?
            raise XPath2.evaluation_error("FORG0004", "one-or-more() received an empty sequence")
          end
        when :exactly_one
          if sequence.size != 1
            raise XPath2.evaluation_error("FORG0005", "exactly-one() requires exactly one item")
          end
        end
        sequence
      end

      def fn_deep_equal(args)
        arity!("deep-equal", args, 2, 3)
        [Atomic.new(:boolean, Values.deep_equal(args[0], args[1]))]
      end

      # --- Node functions --------------------------------------------

      def fn_root(args, ctx)
        arity!("root", args, 0, 1)
        node = node_or_empty_arg(args, ctx)
        return [] if node.nil?

        [Values.node_document(node)]
      end

      def fn_base_uri(args, ctx)
        arity!("base-uri", args, 0, 1)
        node = node_or_empty_arg(args, ctx)
        return [] if node.nil?

        document = node.is_a?(Moxml::Document) ? node : node.document
        uri = document.base_uri
        uri.nil? || uri.to_s.empty? ? [] : [Atomic.new(:anyURI, uri.to_s)]
      end

      def fn_document_uri(args, ctx)
        arity!("document-uri", args, 0, 1)
        node = node_or_empty_arg(args, ctx)
        return [] if node.nil? || !node.is_a?(Moxml::Document)

        uri = node.base_uri
        uri.nil? || uri.to_s.empty? ? [] : [Atomic.new(:anyURI, uri.to_s)]
      end

      def fn_name(args, ctx)
        arity!("name", args, 0, 1)
        node = node_or_empty_arg(args, ctx)
        return [Atomic.new(:string, "")] if node.nil?

        [Atomic.new(:string, Values.node_qname(node))]
      end

      def fn_local_name(args, ctx)
        arity!("local-name", args, 0, 1)
        node = node_or_empty_arg(args, ctx)
        return [Atomic.new(:string, "")] if node.nil?

        [Atomic.new(:string, Values.node_local_name(node))]
      end

      def fn_namespace_uri(args, ctx)
        arity!("namespace-uri", args, 0, 1)
        node = node_or_empty_arg(args, ctx)
        return [Atomic.new(:string, "")] if node.nil?

        [Atomic.new(:string, Values.node_namespace_uri(node).to_s)]
      end

      def fn_node_name(args, ctx)
        arity!("node-name", args, 0, 1)
        node = node_or_empty_arg(args, ctx)
        return [] if node.nil?

        qname = case node
                when Moxml::Element, Moxml::Attribute
                  namespace = node.namespace
                  prefix = namespace&.prefix
                  prefix = nil if prefix.to_s.empty?
                  uri = namespace&.uri
                  uri = nil if uri.to_s.empty?
                  QName.new(prefix, Values.node_local_name(node), uri)
                when Moxml::ProcessingInstruction
                  QName.new(nil, node.target.to_s, nil)
                when Moxml::Namespace
                  QName.new(nil, node.prefix.to_s, nil)
                end
        qname ? [Atomic.new(:QName, qname)] : []
      end

      def fn_lang(args, ctx)
        arity!("lang", args, 1, 2)
        test = string_arg(args[0], "lang test language").downcase
        node = if args.size == 2
                 node_or_empty_arg([args[1]], ctx)
               else
                 item = context_item(ctx)
                 unless item.is_a?(Moxml::Node)
                   raise XPath2.evaluation_error("XPTY0004",
                                                 "lang() context item is not a node")
                 end
                 item
               end
        return [Atomic.new(:boolean, false)] if node.nil?

        current = node
        while current
          if current.is_a?(Moxml::Element)
            attribute = current.attributes.find do |candidate|
              Values.node_local_name(candidate) == "lang" &&
                Values.node_namespace_uri(candidate) == XML_NAMESPACE
            end
            if attribute
              value = attribute.value.to_s.downcase
              matched = value == test || value.start_with?("#{test}-")
              return [Atomic.new(:boolean, matched)]
            end
          end
          break if current.is_a?(Moxml::Document)

          current = current.parent
        end
        [Atomic.new(:boolean, false)]
      end

      # --- Date/time/duration ----------------------------------------

      def implicit_timezone(ctx)
        offset = ctx.interpreter.implicit_timezone
        sign = offset.start_with?("-") ? -1 : 1
        hours, minutes = offset[1..].split(":").map(&:to_i)
        seconds = sign * ((hours * 3600) + (minutes * 60))
        Atomic.new(:dayTimeDuration, Duration.new(seconds: Rational(seconds)))
      end

      def fn_temporal(args, expected, part)
        arity!(part.to_s, args, 1)
        atomic = Values.as_optional_atomic(args[0], "date/time argument")
        return [] if atomic.nil?

        atomic = Atomic.cast(atomic, expected) if atomic.type == :untypedAtomic
        unless atomic.type == expected
          raise XPath2.evaluation_error(
            "XPTY0004",
            "expected xs:#{expected}, got xs:#{atomic.type}",
          )
        end

        value = atomic.value
        case part
        when :year then [Atomic.new(:integer, value.year)]
        when :month then [Atomic.new(:integer, value.month)]
        when :day then [Atomic.new(:integer, value.day)]
        when :hours then [Atomic.new(:integer, value.hour)]
        when :minutes then [Atomic.new(:integer, value.minute)]
        when :seconds
          [Atomic.new(:decimal, Rational(value.sec) + value.second_fraction)]
        when :timezone
          [timezone_duration(value)]
        end
      end

      def timezone_duration(datetime)
        offset = datetime.zone
        sign = offset.start_with?("-") ? -1 : 1
        hours, minutes = offset[1..].split(":").map(&:to_i)
        seconds = sign * ((hours * 3600) + (minutes * 60))
        Atomic.new(:dayTimeDuration, Duration.new(seconds: Rational(seconds)))
      end

      def fn_duration_part(args, part)
        arity!(part.to_s, args, 1)
        atomic = Values.as_optional_atomic(args[0], "duration argument")
        return [] if atomic.nil?

        unless atomic.duration?
          raise XPath2.evaluation_error(
            "XPTY0004", "expected a duration, got xs:#{atomic.type}"
          )
        end

        duration = atomic.value
        months = duration.months
        seconds = duration.seconds

        case part
        when :years
          [Atomic.new(:integer, (months.abs / 12) * sign_of(months))]
        when :months
          [Atomic.new(:integer, (months.abs % 12) * sign_of(months))]
        when :days
          [Atomic.new(:integer, (seconds.abs.floor / 86_400) * sign_of(seconds))]
        when :hours
          [Atomic.new(:integer,
                      ((seconds.abs % 86_400).floor / 3600) * sign_of(seconds))]
        when :minutes
          [Atomic.new(:integer,
                      ((seconds.abs % 3600).floor / 60) * sign_of(seconds))]
        when :seconds
          [Atomic.new(:decimal, (seconds.abs % 60) * sign_of(seconds))]
        end
      end

      def sign_of(value)
        value.negative? ? -1 : 1
      end

      def fn_qname_part(args, part)
        arity!(part.to_s, args, 1)
        atomic = Values.as_optional_atomic(args[0], "QName argument")
        return [] if atomic.nil?

        unless atomic.type == :QName
          raise XPath2.evaluation_error(
            "XPTY0004", "expected xs:QName, got xs:#{atomic.type}"
          )
        end

        qname = atomic.value
        case part
        when :local then [Atomic.new(:string, qname.local)]
        when :namespace then [Atomic.new(:anyURI, qname.uri.to_s)]
        end
      end

      def fn_date_time_constructor(args)
        arity!("dateTime", args, 2)
        date = Values.as_optional_atomic(args[0], "date argument")
        time = Values.as_optional_atomic(args[1], "time argument")
        if date.nil? || time.nil?
          raise XPath2.evaluation_error("XPTY0004",
                                        "dateTime() requires date and time")
        end

        date = Atomic.cast(date, :date) unless date.type == :date
        time = Atomic.cast(time, :time) unless time.type == :time
        dv = date.value
        tv = time.value
        result = ::DateTime.new(dv.year, dv.month, dv.day, tv.hour, tv.minute,
                                tv.sec + tv.second_fraction, dv.zone)
        [Atomic.new(:dateTime, result)]
      end

      # --- JSON -------------------------------------------------------

      def fn_parse_json(args)
        arity!("parse-json", args, 1, 2)
        text = required_string(args[0], "parse-json input")
        begin
          parsed = ::JSON.parse(text)
        rescue ::JSON::ParserError => e
          raise XPath2.evaluation_error("FOJS0001",
                                        "invalid JSON: #{e.message}")
        end
        json_value_to_sequence(parsed)
      end

      def json_value_to_sequence(value)
        return [] if value.nil?

        [json_value_to_item(value)]
      end

      def json_value_to_item(value)
        case value
        when Hash
          entries = value.map do |key, member|
            [Atomic.new(:string, key.to_s), json_value_to_sequence(member)]
          end
          Map.new(entries)
        when ::Array
          ArrayValue.new(value.map { |member| json_value_to_sequence(member) })
        when ::String then Atomic.new(:string, value)
        when Integer, Float then Atomic.new(:double, value.to_f)
        when true, false then Atomic.new(:boolean, value)
        else Atomic.new(:string, value.to_s)
        end
      end

      def fn_for_each(args, ctx)
        arity!("for-each", args, 2)
        function = function_arg(args[1], "for-each action")
        results = []
        args[0].each do |item|
          results.concat(ctx.interpreter.invoke_function(function, [[item]], ctx))
        end
        results
      end

      def fn_filter(args, ctx)
        arity!("filter", args, 2)
        function = function_arg(args[1], "filter predicate")
        args[0].select do |item|
          result = ctx.interpreter.invoke_function(function, [[item]], ctx)
          Values.ebv(result)
        end
      end

      def fn_fold_left(args, ctx)
        arity!("fold-left", args, 3)
        function = function_arg(args[2], "fold-left action")
        args[0].reduce(args[1]) do |accumulator, item|
          ctx.interpreter.invoke_function(function, [accumulator, [item]], ctx)
        end
      end

      def fn_fold_right(args, ctx)
        arity!("fold-right", args, 3)
        function = function_arg(args[2], "fold-right action")
        args[0].reverse.reduce(args[1]) do |accumulator, item|
          ctx.interpreter.invoke_function(function, [[item], accumulator], ctx)
        end
      end

      def fn_apply(args, ctx)
        arity!("apply", args, 2)
        function = function_arg(args[0], "apply function")
        array = array_arg(args[1], "apply arguments")
        ctx.interpreter.invoke_function(function, array.raw_members, ctx)
      end

      DEFAULT_COLLATION =
        "http://www.w3.org/2005/xpath-functions/collation/codepoint"

      def fn_compare(args)
        arity!("compare", args, 2, 3)
        left = Values.single_item(args[0], "compare first argument")
        right = Values.single_item(args[1], "compare second argument")
        if left.nil? || right.nil?
          return [] if left.nil? && right.nil?

          result = left.nil? ? -1 : 1
          return [Atomic.new(:integer, result)]
        end
        left = Values.atomize_item(left)
        right = Values.atomize_item(right)
        left = Atomic.cast(left, :string) if left.type == :untypedAtomic
        right = Atomic.cast(right, :string) if right.type == :untypedAtomic
        unless left.string_like? && right.string_like?
          raise XPath2.evaluation_error("XPTY0004",
                                        "compare expects string arguments")
        end
        [Atomic.new(:integer, left.to_s <=> right.to_s)]
      end

      def fn_codepoint_equal(args)
        arity!("codepoint-equal", args, 2)
        left = Values.single_item(args[0], "codepoint-equal first argument")
        right = Values.single_item(args[1], "codepoint-equal second argument")
        return [] if left.nil? || right.nil?

        [Atomic.new(:boolean, string_arg([left]) == string_arg([right]))]
      end

      def fn_codepoints_to_string(args)
        arity!("codepoints-to-string", args, 1)
        values = Values.atomize(args[0]).map do |atomic|
          atomic = Atomic.cast(atomic, :integer) if atomic.type == :untypedAtomic
          unless atomic.type == :integer
            raise XPath2.evaluation_error("XPTY0004",
                                          "codepoints-to-string expects integers")
          end
          atomic.value
        end
        [Atomic.new(:string, values.pack("U*"))]
      rescue RangeError, ArgumentError => e
        raise XPath2.evaluation_error("FOCH0001",
                                      "invalid codepoint: #{e.message}")
      end

      def fn_string_to_codepoints(args)
        arity!("string-to-codepoints", args, 1)
        text = string_arg(args[0])
        text.each_char.map { |char| Atomic.new(:integer, char.ord) }
      end

      UNRESERVED_URI = /[A-Za-z0-9\-_.~]/

      def fn_encode_uri(args, mode)
        arity!("encode-#{mode}", args, 1)
        text = string_arg(args[0])
        out = +""
        text.each_char do |char|
          byte = char.b
          out << if mode == :uri
                   if char.match?(Moxml::RactorLocal.regexp(UNRESERVED_URI))
                     char
                   else
                     percent_encode(char)
                   end
                 elsif mode == :iri
                   if char.ord.between?(33, 126) && !'<>"{}|\\^`'.include?(char)
                     char
                   else
                     percent_encode(char)
                   end
                 elsif char.ord.between?(32, 126)
                   char
                 else
                   percent_encode(char)
                 end
          byte
        end
        [Atomic.new(:string, out)]
      end

      def percent_encode(char)
        char.bytes.map { |byte| format("%%%02X", byte) }.join
      end

      def fn_resolve_uri(args, ctx)
        arity!("resolve-uri", args, 1, 2)
        relative = string_arg(args[0], "resolve-uri relative")
        base = if args.size == 2
                 string_arg(args[1], "resolve-uri base")
               else
                 ctx.interpreter.base_uri.to_s
               end
        if base.empty?
          raise XPath2.evaluation_error("FONS0005",
                                        "resolve-uri has no base URI")
        end
        [Atomic.new(:anyURI, join_uri(base, relative))]
      end

      def join_uri(base, relative)
        return relative if relative.match?(Moxml::RactorLocal.regexp(/\A[a-z][a-z0-9+.-]*:/i))

        if base.match?(Moxml::RactorLocal.regexp(/\A[a-z][a-z0-9+.-]*:/i))
          require "uri"
          begin
            ::URI.join(base, relative).to_s
          rescue ::URI::Error
            slash = base.rindex("/")
            prefix = slash ? base[0..slash] : ""
            "#{prefix}#{relative}"
          end
        else
          resolve_relative_path(base, relative)
        end
      end

      def resolve_relative_path(base, relative)
        return relative if relative.start_with?("/")

        slash = base.rindex("/")
        directory = slash ? base[0...slash] : ""
        root_slash = directory.start_with?("/") || slash&.zero?
        segments = directory.split("/").reject(&:empty?)
        relative.split("/").each do |segment|
          case segment
          when "", "." then next
          when ".." then segments.pop
          else segments << segment
          end
        end
        prefix = root_slash ? "/" : ""
        "#{prefix}#{segments.join('/')}"
      end

      def fn_static_base_uri(args, ctx)
        arity!("static-base-uri", args, 0)
        base = ctx.interpreter.base_uri
        base ? [Atomic.new(:anyURI, base.to_s)] : []
      end

      def fn_in_scope_prefixes(args)
        arity!("in-scope-prefixes", args, 1)
        item = Values.single_item(args[0], "in-scope-prefixes element")
        return [] if item.nil?
        unless item.is_a?(Moxml::Element)
          raise XPath2.evaluation_error("XPTY0004",
                                        "in-scope-prefixes expects an element")
        end

        prefixes = item.namespaces.map do |namespace|
          prefix = namespace.prefix.to_s
          prefix = "" if namespace.default?
          Atomic.new(:string, prefix)
        end
        prefixes << Atomic.new(:string, "xml") unless prefixes.any? { |p| p.value == "xml" }
        prefixes
      end

      def fn_namespace_uri_for_prefix(args)
        arity!("namespace-uri-for-prefix", args, 2)
        prefix = args[0].empty? ? "" : string_arg(args[0], "prefix")
        item = Values.single_item(args[1], "namespace-uri-for-prefix element")
        return [] if item.nil?
        unless item.is_a?(Moxml::Element)
          raise XPath2.evaluation_error(
            "XPTY0004", "namespace-uri-for-prefix expects an element"
          )
        end

        found = item.namespaces.find do |namespace|
          namespace_prefix = namespace.default? ? "" : namespace.prefix.to_s
          namespace_prefix == prefix
        end
        found ? [Atomic.new(:anyURI, found.uri.to_s)] : []
      end

      def fn_nilled(args)
        arity!("nilled", args, 1)
        item = Values.single_item(args[0], "nilled argument")
        return [] if item.nil?
        unless item.is_a?(Moxml::Element)
          raise XPath2.evaluation_error("XPTY0004", "nilled expects an element")
        end

        [Atomic.new(:boolean, false)]
      end

      def fn_format_number(args, ctx)
        arity!("format-number", args, 2, 3)
        item = Values.single_item(args[0], "format-number value")
        value = item.nil? ? Float::NAN : format_number_value(Values.atomize_item(item))
        picture = required_string(args[1], "format-number picture")
        format = if args.size == 3
                   name = required_string(args[2], "decimal format name")
                   found = ctx.interpreter.decimal_format(name)
                   if found.nil?
                     XPath2.function_error(
                       "format-number",
                       "FODF1280: unknown decimal format #{name.inspect}",
                     )
                   end
                   found
                 else
                   ctx.interpreter.decimal_format("")
                 end
        [Atomic.new(:string, Format.format_number(value, picture, format))]
      end

      def format_number_value(atomic)
        case atomic.type
        when :integer, :decimal then atomic.value.to_r
        when :double, :float then atomic.value
        when :boolean then atomic.value ? Rational(1) : Rational(0)
        when :string, :untypedAtomic, :anyURI
          parse_format_number_string(atomic.value.to_s.strip)
        else Float::NAN
        end
      end

      def parse_format_number_string(text)
        return Float::NAN if text.empty?

        Rational(text)
      rescue ArgumentError, ZeroDivisionError
        begin
          Float(text)
        rescue ArgumentError
          Float::NAN
        end
      end

      def fn_format_date(args, _ctx, kind)
        arity!("format-date", args, 2, 5)
        atomic = Values.as_optional_atomic(args[0], "format-date argument")
        return [] if atomic.nil?

        expected = case kind
                   when :date then :date
                   when :time then :time
                   else :dateTime
                   end
        atomic = Atomic.cast(atomic, expected) if %i[untypedAtomic string].include?(atomic.type)
        unless atomic.type == expected ||
            (expected == :dateTime && atomic.type == :date) ||
            (expected == :date && atomic.type == :dateTime) ||
            (expected == :time && atomic.type == :dateTime)
          raise XPath2.evaluation_error(
            "XPTY0004",
            "format-#{kind} expects xs:#{expected}, got xs:#{atomic.type}",
          )
        end
        picture = required_string(args[1], "format-#{kind} picture")
        [Atomic.new(:string,
                    Format.format_date(atomic.value, picture, kind))]
      end

      def fn_error(args)
        arity!("error", args, 0, 3)
        message = if args[1]&.first
                    Values.string_value(args[1].first)
                  else
                    "error() called"
                  end
        code = if args[0]&.first
                 Values.string_value(args[0].first)
               else
                 "FOER0000"
               end
        raise XPath2.evaluation_error(code, message)
      end

      # --- Constructors (xs:) ----------------------------------------

      def call_constructor(type_name, args, ctx)
        arity!("xs:#{type_name}", args, 1)
        type = if type_name == "anyAtomicType"
                 :anyAtomicType
               else
                 Atomic::XSD_TYPE_NAMES[type_name]
               end
        if type.nil? || type == :anyAtomicType
          XPath2.function_error(
            "xs:#{type_name}",
            "XPST0017: unknown constructor function xs:#{type_name}()",
          )
        end

        Atomic.constructor_cast(args[0], type,
                                implicit_timezone: ctx.interpreter.implicit_timezone)
      end

      # --- Map functions (map:) --------------------------------------

      def call_map(local, args, ctx)
        case local
        when "get"
          arity!("map:get", args, 2)
          map = map_arg(args[0])
          key = map_key(args[1])
          map.raw_lookup(key) || []
        when "keys"
          arity!("map:keys", args, 1)
          map_arg(args[0]).raw_entries.map(&:first)
        when "size"
          arity!("map:size", args, 1)
          [Atomic.new(:integer, map_arg(args[0]).size)]
        when "contains"
          arity!("map:contains", args, 2)
          map = map_arg(args[0])
          [Atomic.new(:boolean, !map.raw_lookup(map_key(args[1])).nil?)]
        when "put"
          arity!("map:put", args, 3)
          map = map_arg(args[0])
          key = map_key(args[1])
          [map.raw_put(key, args[2])]
        when "entry"
          arity!("map:entry", args, 2)
          [Map.new([[map_key(args[0]), args[1]]])]
        when "merge"
          fn_map_merge(args)
        when "remove"
          arity!("map:remove", args, 2)
          map = map_arg(args[0])
          keys = Values.atomize(args[1]).map do |atomic|
            atomic.type == :untypedAtomic ? Atomic.cast(atomic, :string) : atomic
          end
          [map.raw_remove(keys)]
        when "for-each"
          fn_map_for_each(args, ctx)
        else
          XPath2.function_error("map:#{local}",
                                "XPST0017: unknown function map:#{local}()")
        end
      end

      def map_arg(sequence, what = "map")
        item = Values.single_item(sequence, what)
        unless item.is_a?(Map)
          raise XPath2.evaluation_error(
            "XPTY0004", "#{what} argument must be a map"
          )
        end
        item
      end

      def map_key(sequence)
        item = Values.single_item(sequence, "map key")
        if item.nil?
          raise XPath2.evaluation_error("XPTY0004", "map key is required")
        end

        atomic = Values.atomize_item(item)
        atomic.type == :untypedAtomic ? Atomic.cast(atomic, :string) : atomic
      end

      def fn_map_merge(args)
        arity!("map:merge", args, 1, 2)
        maps = args[0].map do |item|
          unless item.is_a?(Map)
            raise XPath2.evaluation_error("XPTY0004",
                                          "map:merge expects a sequence of maps")
          end
          item
        end

        duplicates = "use-first"
        if args.size == 2
          options = map_arg(args[1], "map:merge options")
          option = options.raw_lookup(Atomic.new(:string, "duplicates"))
          if option && option.size == 1
            duplicates = Values.string_value(option.first)
          end
        end
        unless %w[reject use-first use-last combine use-any].include?(duplicates)
          raise XPath2.evaluation_error(
            "FOJS0005", "invalid duplicates option #{duplicates.inspect}"
          )
        end

        entries = []
        maps.each do |map|
          map.raw_entries.each do |key, value|
            index = entries.index { |existing, _| Atomic.same_value?(existing, key) }
            if index.nil?
              entries << [key, value]
              next
            end

            case duplicates
            when "reject"
              raise XPath2.evaluation_error(
                "FOJS0003", "duplicate key in map:merge: #{key.to_s.inspect}"
              )
            when "use-last"
              entries[index] = [key, value]
            when "combine"
              entries[index] = [entries[index][0], entries[index][1] + value]
            end
          end
        end
        [Map.new(entries)]
      end

      def fn_map_for_each(args, ctx)
        map = map_arg(args[0])
        function = function_arg(args[1], "map:for-each action")
        results = []
        map.raw_entries.each do |key, value|
          results.concat(
            ctx.interpreter.invoke_function(function, [[key], value], ctx),
          )
        end
        results
      end

      # --- Array functions (array:) ----------------------------------

      def call_array(local, args, ctx)
        case local
        when "size"
          arity!("array:size", args, 1)
          [Atomic.new(:integer, array_arg(args[0]).size)]
        when "get"
          arity!("array:get", args, 2)
          array = array_arg(args[0])
          position = array_position(args[1], "array:get")
          member = array.raw_member(position)
          if member.nil?
            raise XPath2.evaluation_error("FOAY0001",
                                          "array position out of bounds")
          end
          member
        when "flatten"
          arity!("array:flatten", args, 1)
          flatten_sequence(args[0])
        when "append"
          arity!("array:append", args, 2)
          [array_arg(args[0]).raw_append(args[1])]
        when "put"
          arity!("array:put", args, 3)
          array = array_arg(args[0])
          position = array_position(args[1], "array:put")
          if position < 1 || position > array.size
            raise XPath2.evaluation_error("FOAY0001",
                                          "array position out of bounds")
          end
          [array.raw_put(position, args[2])]
        when "remove"
          [fn_array_remove(args)]
        when "join"
          arity!("array:join", args, 1)
          members = []
          args[0].each do |item|
            unless item.is_a?(ArrayValue)
              raise XPath2.evaluation_error("XPTY0004",
                                            "array:join expects arrays")
            end
            members.concat(item.raw_members)
          end
          [ArrayValue.new(members)]
        when "head"
          arity!("array:head", args, 1)
          array = array_arg(args[0])
          member = array.raw_member(1)
          if member.nil?
            raise XPath2.evaluation_error("FOAY0001", "array is empty")
          end

          member
        when "tail"
          arity!("array:tail", args, 1)
          array = array_arg(args[0])
          if array.empty?
            raise XPath2.evaluation_error("FOAY0001", "array is empty")
          end

          [ArrayValue.new(array.raw_members[1..])]
        when "reverse"
          arity!("array:reverse", args, 1)
          [ArrayValue.new(array_arg(args[0]).raw_members.reverse)]
        when "subarray"
          [fn_array_subarray(args)]
        when "insert-before"
          [fn_array_insert_before(args)]
        when "for-each"
          [fn_array_for_each(args, ctx)]
        when "filter"
          [fn_array_filter(args, ctx)]
        else
          XPath2.function_error("array:#{local}",
                                "XPST0017: unknown function array:#{local}()")
        end
      end

      def array_arg(sequence, what = "array")
        item = Values.single_item(sequence, what)
        unless item.is_a?(ArrayValue)
          raise XPath2.evaluation_error(
            "XPTY0004", "#{what} argument must be an array"
          )
        end
        item
      end

      def array_position(sequence, what)
        position = Values.as_integer(sequence, "#{what} position")
        if position.nil?
          raise XPath2.evaluation_error("XPTY0004",
                                        "#{what} position is required")
        end
        position.value
      end

      def flatten_sequence(sequence)
        results = []
        sequence.each do |item|
          if item.is_a?(ArrayValue)
            item.raw_members.each do |member|
              results.concat(flatten_sequence(member))
            end
          else
            results << item
          end
        end
        results
      end

      def fn_array_remove(args)
        array = array_arg(args[0])
        positions = Values.atomize(args[1]).map do |atomic|
          Atomic.cast(atomic, :integer).value
        end
        positions.each do |position|
          if position < 1 || position > array.size
            raise XPath2.evaluation_error("FOAY0001",
                                          "array position out of bounds")
          end
        end
        members = []
        array.raw_members.each_with_index do |member, index|
          members << member unless positions.include?(index + 1)
        end
        ArrayValue.new(members)
      end

      def fn_array_subarray(args)
        arity!("array:subarray", args, 2, 3)
        array = array_arg(args[0])
        start = array_position(args[1], "array:subarray")
        if start < 1 || start > array.size + 1
          raise XPath2.evaluation_error("FOAY0001",
                                        "array:subarray start out of bounds")
        end

        length = if args.size == 3
                   length_atomic = Values.as_integer(args[2],
                                                     "array:subarray length")
                   length_value = length_atomic ? length_atomic.value : 0
                   if length_value.negative? || start + length_value - 1 > array.size
                     raise XPath2.evaluation_error("FOAY0002",
                                                   "array:subarray length invalid")
                   end
                   length_value
                 else
                   array.size - start + 1
                 end
        members = array.raw_members[(start - 1), length] || []
        ArrayValue.new(members)
      end

      def fn_array_insert_before(args)
        arity!("array:insert-before", args, 3)
        array = array_arg(args[0])
        position = array_position(args[1], "array:insert-before")
        if position < 1 || position > array.size + 1
          raise XPath2.evaluation_error("FOAY0001",
                                        "array:insert-before position out of bounds")
        end

        members = array.raw_members.dup
        members.insert(position - 1, args[2])
        ArrayValue.new(members)
      end

      def function_arg(sequence, what)
        item = Values.single_item(sequence, what)
        unless item.is_a?(Function)
          raise XPath2.evaluation_error(
            "XPTY0004", "#{what} must be a function"
          )
        end
        item
      end

      def fn_array_for_each(args, ctx)
        array = array_arg(args[0])
        function = function_arg(args[1], "array:for-each action")
        members = array.raw_members.map do |member|
          ctx.interpreter.invoke_function(function, [member], ctx)
        end
        ArrayValue.new(members)
      end

      def fn_array_filter(args, ctx)
        array = array_arg(args[0])
        function = function_arg(args[1], "array:filter predicate")
        members = array.raw_members.select do |member|
          result = ctx.interpreter.invoke_function(function, [member], ctx)
          Values.ebv(result)
        end
        ArrayValue.new(members)
      end
    end
  end
end
