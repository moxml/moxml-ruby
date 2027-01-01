# frozen_string_literal: true

module Moxml
  # The CBOR format face (moxml#1003) over the yeptris CBOR codec
  # (RFC 8949): the JSON data model in binary with the engine's
  # deterministic encoding mode (RFC 8949 §4.2.1 core deterministic
  # profile), CBOR Sequences (RFC 8742) and the retained document node
  # model carrying semantic tag chains.
  #
  # Value model (the engine's documented ledger): integers beyond
  # int64 materialize as their shortest-double Float; byte and text
  # strings both materialize as Ruby String; semantic tags fold into
  # their JSON data model value (tag 0 date-time text stays a String,
  # tag 1 epoch stays an Integer, bignum tags 2/3 stay their bytes as
  # text); undefined and unassigned simple values answer diagnostic
  # text ("undefined", "simple(32)"). The retained {Document} keeps
  # the semantic tag chain observable (`Node#tag` / `Node#tags`).
  #
  # Engine gaps are documented rather than shimmed: byte-string vs
  # text-string distinction and deterministic NaN/Infinity encoding
  # are engine follow-ups (leptris/yeptris#2018). The decoder's depth
  # guard (1000 levels) answers reason :depth_limit with the engine's
  # byte offset.
  module CBOR
    autoload :Document, "moxml/cbor/document"
    autoload :Node, "moxml/cbor/node"

    module_function

    # Whether the installed engine carries the CBOR codec.
    def available?
      engine::CBOR.available?
    end

    # Parses one CBOR data item to plain Ruby values (the JSON data
    # model). Raises Moxml::FormatParseError on malformed, truncated
    # or over-deep input. +strict: true+ refuses non-minimal argument
    # encodings and non-text map keys (the deterministic profile's
    # input side). Trailing bytes after the item are refused — CBOR
    # Sequences have {.parse_sequence}.
    def parse(input, strict: false)
      ensure_available!
      source = read_binary(input)
      engine::CBOR.load(source, strict: strict)
    rescue ::Yeptris::ParseError => e
      raise decode_error(source, strict, e)
    end

    # Parses a CBOR Sequence (RFC 8742: concatenated top-level items,
    # no framing) to an Array of plain Ruby values; [] for an empty
    # sequence. Raises Moxml::FormatParseError on a malformed or
    # truncated item anywhere in the sequence. +strict:+ is {.parse}'s
    # strict mode.
    #
    # The sequence is decoded through the engine's CBOR-sequence ABI
    # directly: the binding's value helper swallows a malformed
    # trailing item once one valid item was delivered, which would
    # read as a silent partial sequence (loud degradation is the model
    # rule); the status channel is checked here.
    def parse_sequence(input, strict: false)
      ensure_available!
      source = read_binary(input)
      return [] if source.empty?

      values = []
      pending = nil
      receiver = sequence_receiver(values) { |error| pending = error }
      status = ::FFI::MemoryPointer.new(:int)
      engine::FFI.yeptris_cbor_decode_sequence(
        source, source.bytesize, strict ? engine::CBOR::STRICT : 0,
        receiver, nil, status
      )
      raise pending if pending

      code = status.read_int
      unless code.zero?
        message = engine::FFI.last_error_message
        raise Formats.cbor_parse_error(message,
                                       reason: reason_for(message, code))
      end
      values
    end

    # Serializes a Ruby value to CBOR bytes. +canonical: true+ (the
    # default) emits the RFC 8949 §4.2.1 core deterministic profile —
    # minimal lengths, definite lengths, preferred float widths and
    # map keys sorted bytewise on their encoded forms; +canonical:
    # false+ keeps insertion order and the engine's shortest forms.
    def serialize(value, canonical: true)
      ensure_available!
      engine::CBOR.dump(value, canonical: canonical)
    rescue ::Yeptris::CBOR::UnencodableError, ::Yeptris::Error,
           ArgumentError, ::EncodingError => e
      raise Formats.serialization_error(:cbor, e)
    end

    # Serializes an Array as a CBOR Sequence (RFC 8742: the
    # concatenation of the encoded items; an empty sequence is zero
    # bytes). +canonical:+ is {.serialize}'s deterministic mode.
    def serialize_sequence(values, canonical: true)
      ensure_available!
      return "".b if values.empty?

      engine::CBOR.dump_sequence(values, canonical: canonical)
    rescue ::Yeptris::CBOR::UnencodableError, ::Yeptris::Error,
           ArgumentError, ::EncodingError => e
      raise Formats.serialization_error(:cbor, e)
    end

    # Decodes one CBOR data item into a retained {Moxml::CBOR::Document}
    # whose node model preserves the semantic tag chain, kinds and
    # item structure. +strict:+ is {.parse}'s strict mode.
    def document(input, strict: false)
      ensure_available!
      source = read_binary(input)
      status = ::FFI::MemoryPointer.new(:int)
      pointer = engine::FFI.yeptris_cbor_decode(
        source, source.bytesize, strict ? engine::CBOR::STRICT : 0, status
      )
      if pointer.null?
        message = engine::FFI.last_error_message
        raise Formats.cbor_parse_error(
          message, reason: reason_for(message, status.read_int)
        )
      end
      Document.new(source, engine::Document.new(pointer))
    end

    # The engine face (lazy: `require "moxml"` never loads it).
    def engine
      Formats.yeptris
    end

    def ensure_available!
      return if available?

      raise Moxml::NotImplementedError.new(
        "the installed yeptris build has no CBOR codec " \
        "(YEPTRIS_WITH_CBOR is disabled)",
        feature: :cbor,
      )
    end

    # Coerces CBOR input to its byte String: a String passes through
    # (its bytes are the item), an IO is read to completion; anything
    # else is an ArgumentError.
    def read_binary(input)
      case input
      when String then input
      when IO then input.read
      else
        raise ArgumentError,
              "expected a String or IO, got #{input.class}"
      end
    end

    # The FFI callback that materializes each decoded sequence item
    # through the binding's Document wrapper and frees it. A host
    # exception is captured and aborts the C iteration cleanly.
    def sequence_receiver(values)
      ::FFI::Function.new(:int, %i[pointer pointer size_t]) do |_ctx, item, _index|
        doc = nil
        begin
          doc = engine::Document.new(item)
          values << doc.root&.to_ruby
          0
        rescue ::Exception => e # rubocop:disable Lint/RescueException
          yield e
          1
        ensure
          doc&.free
        end
      end
    end

    # Builds the model error for a failed {.parse}. The binding's
    # native fast path reports a bare "native cbor decode failed";
    # re-reading the engine status recovers the failure class and the
    # byte offset the engine carries.
    def decode_error(source, strict, error)
      message = error.message
      status = nil
      unless RactorLocal.regexp(/at byte \d+/).match?(message)
        status, detail = decode_status(source, strict)
        message = detail if detail && !detail.empty?
      end
      Formats.cbor_parse_error(message,
                               reason: reason_for(message, status))
    end

    # Runs the engine's CBOR decode for its status class and message
    # (used only after a failure, to recover the detailed diagnosis).
    def decode_status(source, strict)
      status = ::FFI::MemoryPointer.new(:int)
      pointer = engine::FFI.yeptris_cbor_decode(
        source, source.bytesize, strict ? engine::CBOR::STRICT : 0, status
      )
      return [status.read_int, engine::FFI.last_error_message] if pointer.null?

      engine::Document.new(pointer).free
      [0, nil]
    end

    # Maps an engine CBOR failure to the model's stable reason code.
    def reason_for(message, status)
      ffi = engine::FFI
      return :depth_limit if status == ffi::ERROR_DEPTH ||
        message.include?("depth")
      return :invalid_utf8 if status == ffi::ERROR_ENCODING ||
        message.include?("UTF-8")

      :syntax
    end
  end
end
