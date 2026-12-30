# frozen_string_literal: true

require "digest"
require "securerandom"

module Moxml
  # Entity-reference round-trip pipeline.
  #
  # XML libraries split into two camps: those that preserve named
  # entity references natively (nokogiri) and those that expand or
  # reject them at parse (rexml, libxml, leptris). Moxml
  # bridges the camps with one pipeline, owned here and delegated to
  # by Adapter::Base:
  #
  # 1. Parse time — .preprocess_entities rewrites non-standard
  #    entity references to a two-character marker (see MARKER) so
  #    the reference survives native parsing verbatim. The five
  #    standard entities (&amp; &lt; &gt; &quot; &apos;) are NOT
  #    converted. In markup, `&` is literal inside CDATA sections,
  #    comments and processing instructions, so those stay verbatim.
  # 2. Read time — marker-bearing text is split into text and
  #    Entity::Reference nodes (adapters whose natives cannot hold
  #    references), or decoded in place (.decode_entities covers the
  #    five standard entities plus numeric character references).
  # 3. Serialize time — .restore_entities maps markers back to named
  #    references, including markers a native serializer already
  #    rendered as character references.
  #
  # How references are STORED between parse and serialize is
  # adapter-shaped (attachment sequences for rexml/libxml, text
  # markers for leptris); the
  # marker lifecycle and the Entity::Reference value type are the
  # shared, single-sourced parts.
  module Entity
    autoload :Reference, "moxml/entity/reference"
    autoload :Restorer, "moxml/entity/restorer"

    # Marker for adapters that resolve entities during parsing.
    # U+FFFC (Object Replacement Character) + U+FEFF (BOM) is a
    # two-character sentinel chosen because this exact sequence
    # followed by a valid entity name pattern is vanishingly unlikely
    # in real XML content.
    MARKER = "\u{FFFC}\u{FEFF}"
    NAME_PATTERN = "[a-zA-Z_][\\w.:-]*"
    NAME_RE = /&(#{NAME_PATTERN});/
    # The marker on its own is not a signal: untrusted text can carry
    # the same two characters, raw or as character references, and a
    # pattern-only restore would turn that data into a reference it
    # never contained (GHSA-rxc2-66gj-vrmx). Every minted marker
    # therefore carries a keyed tag over the entity name, computed
    # with a per-process secret; a marker that fails verification is
    # data and stays literal text.
    TAG_KEY = SecureRandom.random_bytes(32).freeze
    TAG_LENGTH = 12
    private_constant :TAG_KEY
    TAG_PATTERN = "[0-9a-f]{#{TAG_LENGTH}}".freeze
    MARKER_RE = /\u{FFFC}\u{FEFF}(#{TAG_PATTERN})(#{NAME_PATTERN});/
    SERIALIZED_MARKER_RE =
      /&#xFFFC;&#xFEFF;(#{TAG_PATTERN})(#{NAME_PATTERN});/
    STANDARD_ENTITIES = %w[amp lt gt quot apos].freeze

    # One regex pass, no allocations: true when a NON-standard named
    # entity exists somewhere. Documents carrying only the five
    # predefined entities (the overwhelmingly common case) skip the
    # marker gsub's full-buffer copy entirely.
    NON_STANDARD_ENTITY_RE = /&(?!amp;|lt;|gt;|quot;|apos;)(#{NAME_PATTERN});/

    # What follows the `<` of a construct where `&` is literal. Each
    # also ends at \z: an unterminated one runs to the end of input,
    # so no opener is ever rescanned (linear time).
    LITERAL_CONSTRUCT_PATTERN =
      "!\\[CDATA\\[.*?(?:\\]\\]>|\\z)|!--.*?(?:-->|\\z)|\\?.*?(?:\\?>|\\z)"
    QUOTED_PATTERN = "\"[^\"]*(?:\"|\\z)|'[^']*(?:'|\\z)"
    # A DOCTYPE is one token because a quoted value in its internal
    # subset may hold `<!--` without opening a comment.
    DOCTYPE_PATTERN =
      "!DOCTYPE(?:[^\\[>\"']|#{QUOTED_PATTERN})*+" \
      "(?:\\[(?:[^\\]<\"']|#{QUOTED_PATTERN}|<(?:#{LITERAL_CONSTRUCT_PATTERN})?)*+[^>]*)?" \
      "(?:>|\\z)".freeze
    MARKUP_ENTITY_RE =
      /#{NON_STANDARD_ENTITY_RE}|<(?=[!?])(?:#{LITERAL_CONSTRUCT_PATTERN}|#{DOCTYPE_PATTERN})/m
    private_constant :LITERAL_CONSTRUCT_PATTERN, :QUOTED_PATTERN,
                     :DOCTYPE_PATTERN, :MARKUP_ENTITY_RE

    C_ENTITY_PROBE_KEY = :__moxml_entity_c_entity_probe__

    # True when a NON-standard named entity exists somewhere (the
    # gsub would then be needed). The leptris binding's C probe
    # (leptris-ruby#124) answers in one pass at memcmp speed; it is
    # resolved lazily because adapters load on demand. Otherwise:
    # the cheap `&` pre-filter, then the Ruby regex.
    def nonstandard_entity?(str)
      probe = c_entity_probe
      if probe
        probe.call(str, str.bytesize) == 1
      else
        str.include?("&") && str.match?(Moxml::RactorLocal.regexp(NON_STANDARD_ENTITY_RE))
      end
    end

    def c_entity_probe
      if RactorLocal.available?
        cached = RactorLocal.get(C_ENTITY_PROBE_KEY)
        return cached[:probe] if cached

        probe = resolve_c_entity_probe
        RactorLocal.store(C_ENTITY_PROBE_KEY, { probe: probe })
        probe
      else
        if @c_entity_probe.nil?
          @c_entity_probe = resolve_c_entity_probe || false
        end
        @c_entity_probe || nil
      end
    end

    def resolve_c_entity_probe
      if defined?(::Leptris::XML::FFI) &&
          ::Leptris::XML::FFI.respond_to?(:leptris_str_has_nonstandard_entity)
        ::Leptris::XML::FFI.method(:leptris_str_has_nonstandard_entity)
      end
    end
    module_function :nonstandard_entity?, :c_entity_probe, :resolve_c_entity_probe

    NAMED_DECODE_MAP = {
      "amp" => "&", "lt" => "<", "gt" => ">",
      "quot" => '"', "apos" => "'"
    }.freeze
    private_constant :NAMED_DECODE_MAP

    DECODE_RE = /&(?:(amp|lt|gt|quot|apos)|#(?:(\d+)|[xX]([0-9a-fA-F]+)));/
    private_constant :DECODE_RE

    module_function

    # A per-document marker key (GHSA-rxc2-66gj-vrmx follow-up, #835):
    # each parse mints one and attaches it to its native document, so a
    # marker minted for one document does not verify in another (the
    # process-wide TAG_KEY stays the fallback for documents without a
    # key — built documents, module-level calls).
    def mint_key
      SecureRandom.hex(32).freeze
    end

    # The keyed tag over an entity name (see MARKER_RE), under the given
    # document key (nil: the process key).
    def tag(name, key = nil)
      Digest::SHA256.hexdigest("#{key || TAG_KEY}#{name}")[0, TAG_LENGTH]
    end

    # The in-band form of a named entity reference between parse and
    # serialize: the marker, its verification tag, the name.
    def reference_marker(name, key = nil)
      "#{MARKER}#{tag(name, key)}#{name};"
    end

    # True when +candidate+ is the tag of +name+ under +key+: a single
    # document key, nil (the process key), or an Array of accepted keys
    # (a document that adopted content moved in from other documents,
    # #835). The process-key tag is always accepted: markers minted
    # without a document context (Moxml.preprocess_entities, builder
    # faces) carry it, and TAG_KEY is a per-process secret.
    def tag_match?(name, candidate, key = nil)
      return true if candidate == tag(name)

      if key.is_a?(Array)
        key.any? { |one| candidate == tag(name, one) }
      elsif key
        candidate == tag(name, key)
      else
        false
      end
    end

    # Replace non-standard entity references with markers before
    # parsing. Always returns a UTF-8 encoded string, and reports
    # whether the result can contain markers: the flag rides the
    # same `&` scan, so callers needing it (leptris parse) avoid a
    # second full-buffer multibyte probe.
    #
    # rewrite_encoding: the declared-encoding rewrite is a
    # document-parse-entry protection only (#604) - the general
    # path serves text emitters whose payloads legitimately BEGIN
    # with an XML declaration (verbatim data), and rewriting them
    # is a content mutation.
    #
    # markup: false treats the input as character data, where a
    # `<!--` or `<![CDATA[` is text and hides no entity. key: the
    # document's marker key (#835); nil is the process key.
    def preprocess_with_marker_flag(xml, rewrite_encoding: false, markup: true, key: nil)
      return ["", false] if xml.nil?

      str = if xml.encoding == Encoding::BINARY
              # Binary strings are assumed to be UTF-8. If the bytes are
              # not valid UTF-8, fall back to encoding as UTF-8 with
              # replacement to avoid raising on gsub.
              dup = xml.dup.force_encoding("UTF-8")
              if dup.valid_encoding?
                dup
              else
                xml.dup.encode("UTF-8",
                               "ASCII-8BIT", invalid: :replace, undef: :replace)
              end
            elsif xml.encoding == Encoding::UTF_8
              xml
            else
              xml.encode("UTF-8")
            end
      str = rewrite_declared_encoding(str) if rewrite_encoding
      # Fast path: no `&` means no entity references to mark — skip
      # the regex scan and string allocation entirely. The vast
      # majority of XML payloads contain no entity references.
      # Second fast path: only predefined entities — the gsub would
      # pass every match through unchanged, so skip its full-buffer
      # copy too. When the leptris binding is loaded, its C probe
      # (leptris-ruby#124) answers in one memcmp-class pass; the
      # binding loads lazily, so the probe is resolved on first use.
      return [str, false] unless nonstandard_entity?(str)

      # A document key is only needed when a marker is actually minted:
      # callers that own a per-document key pass a block so entity-free
      # payloads (the vast majority of parses) do not read the OS
      # entropy pool for a key nothing uses.
      key = yield if key.nil? && block_given?
      processed = markup ? mark_markup_entities(str, key) : mark_entities(str, key)
      processed == str ? [str, false] : [processed, true]
    end

    def mark_entities(str, key = nil)
      str.gsub(Moxml::RactorLocal.regexp(NON_STANDARD_ENTITY_RE)) do
        reference_marker(::Regexp.last_match(1), key)
      end
    end

    def mark_markup_entities(str, key = nil)
      str.gsub(Moxml::RactorLocal.regexp(MARKUP_ENTITY_RE)) do |token|
        if token.start_with?("&")
          reference_marker(token[1...-1], key)
        elsif token.start_with?("<!DOCTYPE")
          mark_entities(token, key)
        else
          token
        end
      end
    end

    # The general path (#604): entity marking + UTF-8 normalization
    # WITHOUT the declared-encoding rewrite - payloads that begin
    # with an XML declaration are verbatim data here (text emitters),
    # not parse payloads.
    def preprocess_entities(xml, key = nil)
      preprocess_with_marker_flag(xml, markup: false, key: key)[0]
    end

    # The document-parse-entry path: everything preprocess_entities
    # does, plus the declared-encoding rewrite - moxml feeds engines
    # UTF-8 bytes, so a declaration naming another encoding must be
    # rewritten or the bytes decode twice into mojibake. Only the
    # adapter parse entries call this.
    def preprocess_for_parse(xml, key = nil)
      preprocess_with_marker_flag(xml, rewrite_encoding: true, key: key)[0]
    end

    # Engines honor the DECLARED encoding and re-decode the bytes they
    # are handed — moxml always feeds UTF-8 (see the normalization
    # above), so a declaration naming another encoding must be
    # rewritten to match, or the already-transcoded bytes decode a
    # second time into mojibake ("café" -> "cafÃ©"). The anchored match
    # fails on the first two bytes for documents without a declaration.
    DECLARED_ENCODING_RE = /\A(<\?xml[^>]*?encoding=)['"][^'"]*['"]/
    private_constant :DECLARED_ENCODING_RE

    def rewrite_declared_encoding(str)
      # The passthrough contract (Entity spec: plain text returns the
      # SAME object) requires no allocation when no declaration names
      # another encoding — both gates are allocation-free.
      return str unless str.start_with?("<?xml") && str.include?("encoding=")

      str.sub(Moxml::RactorLocal.regexp(DECLARED_ENCODING_RE)) { "#{Regexp.last_match(1)}\"UTF-8\"" }
    end

    # Resolve numeric (&#NN; / &#xNN;) and the five standard named
    # (&amp; &lt; &gt; &quot; &apos;) XML entity references in one
    # single pass. The resulting characters are data; no further
    # decoding is applied. Numeric refs producing invalid UTF-8
    # (NUL, surrogate halves, > U+10FFFF) are preserved verbatim
    # to avoid silently emitting malformed bytes.
    def decode_entities(text)
      return text unless text.is_a?(String) && text.include?("&")

      text.gsub(Moxml::RactorLocal.regexp(DECODE_RE)) do
        if (named = ::Regexp.last_match(1))
          NAMED_DECODE_MAP[named]
        else
          code = ::Regexp.last_match(2) ? ::Regexp.last_match(2).to_i : ::Regexp.last_match(3).to_i(16)
          if code.zero? || code.between?(0xD800, 0xDFFF) || code > 0x10FFFF
            ::Regexp.last_match(0)
          else
            [code].pack("U")
          end
        end
      end
    end

    # Restore entity markers back to named entity references. A marker
    # whose tag does not verify for its name — or that was minted for
    # another document (#835) — was never minted here: it is data
    # carrying the marker bytes, and stays literal text.
    def restore_entities(text, key = nil)
      return text unless text.is_a?(String)

      # Force UTF-8 encoding since markers are UTF-8 characters
      str = text.encoding == Encoding::UTF_8 ? text : text.dup.force_encoding("UTF-8")
      # Fast path: the vast majority of documents carry no entity
      # markers — two C-level scans beat two regex passes.
      return str unless str.include?(MARKER) ||
        str.include?("&#xFFFC;")

      result = str.gsub(Moxml::RactorLocal.regexp(MARKER_RE)) do
        verified_reference(::Regexp.last_match, key)
      end
      result.gsub(Moxml::RactorLocal.regexp(SERIALIZED_MARKER_RE)) do
        verified_reference(::Regexp.last_match, key)
      end
    end

    def verified_reference(match, key = nil)
      tag = match[1]
      name = match[2]
      tag_match?(name, tag, key) ? "&#{name};" : match[0]
    end
    private_class_method :verified_reference

    # Re-key the markers of a raw text copy to the process key
    # (Text#raw_content): a document's markers verify only in it
    # (#835), and a consumer placing the raw text in another document
    # through the builder faces has no document key to adopt — a built
    # document accepts the process key. A marker that does not verify
    # under +key+ is data and stays as it is.
    def rekey_entities(text, key = nil)
      return text unless text.is_a?(String)

      str = text.encoding == Encoding::UTF_8 ? text : text.dup.force_encoding("UTF-8")
      return str unless str.include?(MARKER)

      str.gsub(Moxml::RactorLocal.regexp(MARKER_RE)) do
        match = ::Regexp.last_match
        tag_match?(match[2], match[1], key) ? reference_marker(match[2]) : match[0]
      end
    end
  end
end
