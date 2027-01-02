# frozen_string_literal: true

module Moxml
  # The JSON format face (moxml#941, moxml#1002) over the yeptris
  # engine, the sibling of YAML (JSON is a YAML 1.2 subset). Mirrors
  # moxml-rs `moxml::json` (parse, serialize, serialize_with) and
  # moxml-ts (parseJson, serializeJson), and carries the model's
  # strict-mode primitives:
  #
  # * `parse` takes `strict: true` — deterministic duplicate-key
  #   rejection independent of the resolved `json` gem version — and
  #   `allow_duplicate_key: true` (last value wins: the boundary
  #   escape hatch for third-party feeds; it wins when both are
  #   given).
  # * `tokenize` exposes the lossless token stream: every scalar
  #   token's raw lexeme (`raw`) and byte span (`offset`, `length`),
  #   plus the decoded Ruby `value`.
  # * `serialize` / `serialize_with` take `non_finite:` — `:error`
  #   (default) refuses NaN/Infinity with a located error, `:null`
  #   emits `null` (the JSON.stringify / serde_json answer), `:engine`
  #   skips the Ruby tree scan and delegates to the engine's writer.
  # * `serialize_pretty` (and `serialize_with(pretty: :document)`)
  #   drives the engine's native pretty document writer — ~5x faster
  #   and ~20x fewer allocations than the per-node `pretty: true`
  #   walk, byte-identical output, with the per-node walk as the
  #   depth-limit / missing-API fallback (moxml-ruby#1034).
  # * `parse_lines` (JSON Lines multi-document streams) is blocked on
  #   the engine reader and raises the model's named error.
  module JSON
    # One JSON token from {.tokenize}. +kind+ is a model kind
    # (:document, :object_start, :object_end, :array_start, :array_end,
    # :string, :integer, :float, :true, :false, :null). +offset+ and
    # +length+ locate the raw lexeme in the input bytes (nil for the
    # structure tokens, which carry no text); +raw+ is the original
    # token text — string tokens carry the source bytes inside the
    # quotes with escapes untouched, number tokens the exact lexeme;
    # +value+ is the decoded Ruby scalar (nil for structure tokens).
    # rubocop:disable-next Lint/StructNewOverride -- byte length is the model name
    Token = Struct.new(:kind, :offset, :length, :raw, :value,
                       keyword_init: true) do
      # Half-open end byte offset of the token's lexeme, or nil for a
      # structure token.
      def end_offset
        offset && (offset + length)
      end
    end

    # Engine tape record kinds to model token kinds. The `:close`
    # record is resolved by its matching open record (object_end vs
    # array_end); `:num` is the lenient route's deferred number.
    TOKEN_KINDS = {
      doc: :document,
      map_open: :object_start,
      seq_open: :array_start,
      str: :string,
      int: :integer,
      float: :float,
      num: :number,
      true: :true, # rubocop:disable Lint/BooleanSymbol -- JSON literal kind
      false: :false, # rubocop:disable Lint/BooleanSymbol -- JSON literal kind
      null: :null,
    }.freeze

    # Serialization policies for non-finite floats (NaN, ±Infinity):
    # :error refuses the value with FormatSerializationError; :null
    # emits JSON null for it; :engine skips the Ruby pre-scan and lets
    # the engine's JSON writer render the float (its scalar fallback
    # quotes non-finite floats as "NaN"/"Infinity"/"-Infinity").
    NON_FINITE_POLICIES = %i[error null engine].freeze

    # JSONPath-style identifier segment (Ractor-safe, cached pattern).
    IDENTIFIER_KEY = /\A[A-Za-z_][A-Za-z0-9_]*\z/

    module_function

    # Parses strict RFC 8259 JSON to plain Ruby values. Raises
    # Moxml::FormatParseError on invalid JSON, carrying the engine's
    # byte offset and the line/column derived from it, plus a
    # machine-readable +reason+ (:duplicate_key, :syntax or
    # :invalid_utf8). Ill-formed UTF-8 is rejected before the engine
    # sees it (the conformance runners' gate; RFC 8259 JSON is UTF-8).
    #
    # Duplicate object keys: the default follows the resolved `json`
    # gem's strictness (json 3.x rejects them by default). `strict:
    # true` commits to rejection regardless of the gem; +reason+
    # answers :duplicate_key. `allow_duplicate_key: true` selects
    # last-value-wins (it wins when both keywords are given).
    def parse(input, strict: false, allow_duplicate_key: false)
      source = Formats.read_source(input)
      Formats.ensure_utf8!(source, :json)
      engine = Formats.yeptris
      begin
        if allow_duplicate_key
          engine::JSON.load(source, allow_duplicate_key: true)
        elsif strict
          engine::JSON.load(source, strict_duplicate_keys: true)
        else
          engine::JSON.load(source)
        end
      rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError => e
        raise Formats.json_parse_error(e, source)
      end
    end

    # Scans strict JSON to the lossless token stream: an Array of
    # {Token} in document order (the first is the :document
    # boundary). Scalar tokens carry the exact source lexeme (+raw+)
    # and byte span, so a caller can inspect number lexemes or
    # canonicalize without re-scanning the input. Raises the same
    # Moxml::FormatParseError as {.parse} on invalid input.
    def tokenize(input)
      source = Formats.read_source(input)
      Formats.ensure_utf8!(source, :json)
      engine = Formats.yeptris
      tape = begin
        engine::JSON::Tape.parse(source)
      rescue ::Yeptris::JSON::ParseError, ::Yeptris::ParseError => e
        raise Formats.json_parse_error(e, source)
      end
      begin
        kinds = tape.kinds
        Array.new(tape.count) do |index|
          token_at(tape, kinds, index, source)
        end
      ensure
        tape.free
      end
    end

    # Materializes one tape record as a model {Token}.
    def token_at(tape, kinds, index, source)
      record = kinds[index]
      kind =
        if record == :close
          open = kinds[tape.match(index)]
          open == :map_open ? :object_end : :array_end
        else
          TOKEN_KINDS.fetch(record, record)
        end
      span = tape.span(index)
      if span
        offset, length = span
        raw = source.byteslice(offset, length)
        raw = raw.force_encoding(Encoding::UTF_8)
        Token.new(kind: kind, offset: offset, length: length,
                  raw: raw, value: tape.value(index))
      else
        Token.new(kind: kind, offset: nil, length: nil, raw: nil,
                  value: tape.value(index))
      end
    end

    # Serializes a Ruby value to compact JSON. `non_finite:` selects
    # the NaN/Infinity policy: :error (default) raises
    # FormatSerializationError naming the value's path; :null emits
    # JSON null for each non-finite number; :engine delegates non-finite
    # floats to the engine writer without scanning the tree.
    def serialize(value, non_finite: :error)
      value = apply_non_finite_policy(value, non_finite)
      dump_value(value)
    end

    # Serializes a Ruby value with the engine's options (mirrors
    # moxml-rs `json::serialize_with`): +pretty: true+ emits indented
    # JSON with +indent+ per level; `pretty: :document` selects the
    # native pretty-document lane of {.serialize_pretty}; `non_finite:`
    # is {.serialize}'s NaN/Infinity policy.
    def serialize_with(value, pretty: false, indent: "  ",
                       non_finite: :error)
      value = apply_non_finite_policy(value, non_finite)
      if pretty == :document
        return pretty_document(value, indent: indent)
      end

      dump_value(value, pretty: pretty, indent: indent)
    end

    # Serializes a Ruby value to pretty-printed JSON through the
    # engine's native document writer (moxml-ruby#1034): compact
    # serialization, native document parse and the document pretty
    # emitter. The output is byte-identical to
    # `serialize_with(value, pretty: true, indent:)` (the document
    # writer's single trailing newline is stripped, matching canon's
    # pretty form), ~5x faster and ~20x fewer allocations than the
    # per-node walk. Falls back to the per-node walk when the document
    # parser refuses the document (its nesting-depth limit is lower
    # than the strict JSON load's) or the engine lacks the document
    # API. `non_finite:` is {.serialize}'s NaN/Infinity policy.
    def serialize_pretty(value, indent: "  ", non_finite: :error)
      value = apply_non_finite_policy(value, non_finite)
      pretty_document(value, indent: indent)
    end

    # The native pretty-document lane behind {.serialize_pretty} and
    # `serialize_with(pretty: :document)`; +value+ has already passed
    # the non-finite policy. The engine document is released in
    # +ensure+.
    def pretty_document(value, indent:)
      engine = Formats.yeptris
      unless document_pretty_api?(engine)
        return dump_value(value, pretty: true, indent: indent)
      end

      compact = dump_value(value)
      document = nil
      begin
        document = engine::Document.parse_json(compact)
        out = document.serialize_json_pretty(indent)
        out.end_with?("\n") ? out.byteslice(0, out.bytesize - 1) : out
      rescue ::Yeptris::ParseError
        # The document parser enforces a nesting-depth limit the strict
        # JSON load does not: fall back to the per-node pretty walk.
        dump_value(value, pretty: true, indent: indent)
      rescue ::Yeptris::Error, ArgumentError, ::EncodingError => e
        raise Formats.serialization_error(:json, e)
      ensure
        document&.free
      end
    end

    # true when the engine exposes the native JSON document surfaces
    # the pretty lane needs ({.serialize_pretty} falls back to the
    # per-node walk otherwise).
    def document_pretty_api?(engine)
      engine.const_defined?(:Document) &&
        engine::Document.respond_to?(:parse_json) &&
        engine::Document.method_defined?(:serialize_json_pretty)
    end

    # The engine dump call shared by {.serialize} and
    # {.serialize_with}.
    def dump_value(value, **options)
      engine = Formats.yeptris
      begin
        engine::JSON.dump(value, **options)
      rescue ::Yeptris::Error, ArgumentError, ::EncodingError => e
        raise Formats.serialization_error(:json, e)
      end
    end

    # JSON Lines (newline-delimited JSON) multi-document parsing is
    # an engine face: line numbers, per-document spans, blank/
    # compound-line policy and hazard limits belong to the engine's
    # JSON Lines reader (leptris/yeptris#2032). Until it ships the
    # capability is reported false (`Moxml::Formats.capabilities
    # [:json_lines]`) and this entry raises the model's named error —
    # never a partial hand-rolled split.
    def parse_lines(_input)
      raise Moxml::NotImplementedError.new(
        "JSON Lines multi-document parsing requires the engine's " \
        "line-delimited JSON reader (leptris/yeptris#2032: line " \
        "numbers, spans and hazard limits); Moxml::JSON.parse handles " \
        "single documents only",
        feature: :json_lines,
      )
    end

    # Validates the policy and applies it to the value tree. `:engine`
    # returns the value untouched so the engine's writer handles
    # non-finite floats with no Ruby tree walk (the fast path). The
    # common case (no non-finite number) returns the original object
    # after one iterative scan; `non_finite: :error` raises with the
    # first non-finite value's JSONPath; `:null` copies the tree with
    # nil in its place (shared containers keep the copy shared).
    def apply_non_finite_policy(value, policy)
      unless NON_FINITE_POLICIES.include?(policy)
        raise ArgumentError,
              "non_finite: must be one of " \
              "#{NON_FINITE_POLICIES.join(', ')} (got #{policy.inspect})"
      end
      return value if policy == :engine
      return value unless contains_non_finite?(value)

      if policy == :error
        raise_non_finite(value)
      else
        normalize_non_finite(value, [], {}.compare_by_identity,
                             {}.compare_by_identity)
      end
    end

    # The fast scan behind {.apply_non_finite_policy}: an iterative
    # walk over the Hash/Array shapes the engine dumps, cycle-safe by
    # container identity. Floats outside Hash/Array are checked by the
    # root case too.
    def contains_non_finite?(root)
      stack = [root]
      seen = {}.compare_by_identity
      until stack.empty?
        value = stack.pop
        case value
        when Float
          return true unless value.finite?
        when Hash
          next if seen[value]

          seen[value] = true
          value.each_value { |item| stack.push(item) }
        when Array
          next if seen[value]

          seen[value] = true
          stack.concat(value)
        end
      end
      false
    end

    # Locates the first non-finite float and raises the located error
    # (the slow path: reached only when the value contains one).
    def raise_non_finite(root)
      path_parts, value = find_non_finite(root, [], {}.compare_by_identity)
      path = json_path(path_parts)
      raise Moxml::FormatSerializationError.new(
        "non-finite number (#{value}) cannot be serialized to JSON " \
        "at #{path}; use non_finite: :null to emit null",
        format: :json,
        path: path,
      )
    end

    def find_non_finite(value, path, active)
      case value
      when Float
        value.finite? ? nil : [path.dup, value]
      when Hash
        return nil if active[value]

        active[value] = true
        value.each do |key, item|
          path.push(key)
          hit = find_non_finite(item, path, active)
          path.pop
          return hit if hit
        end
        active.delete(value)
        nil
      when Array
        return nil if active[value]

        active[value] = true
        value.each_with_index do |item, index|
          path.push(index)
          hit = find_non_finite(item, path, active)
          path.pop
          return hit if hit
        end
        active.delete(value)
        nil
      end
    end

    # The recursive copy walk behind `non_finite: :null`. Only Hash
    # (values) and Array recurse — the shapes the engine dumps; other
    # objects are the engine's to accept or refuse. +memo+ keeps a
    # shared container's normalized copy shared, and +active+ stops
    # at a cycle (the engine's own refusal).
    def normalize_non_finite(value, path, memo, active)
      case value
      when Float
        value.finite? ? value : nil
      when Hash
        normalize_hash(value, path, memo, active)
      when Array
        normalize_array(value, path, memo, active)
      else
        value
      end
    end

    def normalize_hash(value, path, memo, active)
      return memo[value] if memo.key?(value)
      return value if active[value]

      active[value] = true
      copy = nil
      value.each do |key, item|
        path.push(key)
        normalized = normalize_non_finite(item, path, memo, active)
        path.pop
        next if normalized.equal?(item)

        copy ||= value.dup
        copy[key] = normalized
      end
      active.delete(value)
      memo[value] = copy || value
    end

    def normalize_array(value, path, memo, active)
      return memo[value] if memo.key?(value)
      return value if active[value]

      active[value] = true
      copy = nil
      value.each_with_index do |item, index|
        path.push(index)
        normalized = normalize_non_finite(item, path, memo, active)
        path.pop
        next if normalized.equal?(item)

        copy ||= value.dup
        copy[index] = normalized
      end
      active.delete(value)
      memo[value] = copy || value
    end

    # The JSONPath-style location of a non-finite value:
    # `$`, `$.key`, `$.key[0]`, `$["non identifier"]`.
    def json_path(path)
      path.reduce("$") do |location, part|
        if part.is_a?(Integer)
          "#{location}[#{part}]"
        elsif RactorLocal.regexp(IDENTIFIER_KEY).match?(part.to_s)
          "#{location}.#{part}"
        else
          "#{location}[#{part.inspect}]"
        end
      end
    end
  end
end
