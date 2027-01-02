# frozen_string_literal: true

require "strscan"

module Moxml
  # Strict-lane XML well-formedness pre-validator.
  #
  # A pure-Ruby single-pass validator over the XML 1.0 (5th edition) /
  # XML 1.1 grammar and Namespaces in XML 1.0 / 1.1 constraints, run by
  # engines whose own strict parser admits well-formedness errors
  # (the leptris lane). It answers the well-formedness question the
  # engine leaves open:
  #
  #   * document structure: XML declaration, prolog Misc, DOCTYPE,
  #     single root element, epilog Misc
  #   * Name / NCName / Nmtoken / QName character classes (XML 1.0
  #     5th edition == XML 1.1)
  #   * character and entity references, including the XML 1.0 vs
  #     1.1 character ranges and the XML 1.1 restricted characters
  #   * comment, processing-instruction, CDATA and character-data
  #     grammar
  #   * DOCTYPE and internal-subset grammar: ELEMENT content models,
  #     ATTLIST declarations, ENTITY and NOTATION declarations,
  #     parameter-entity references
  #   * entity rules: declared, parsed, no recursion, replacement text
  #     matches the content production, attribute-value normalization,
  #     no external entity references and no literal `<` in attribute
  #     values
  #   * Namespaces 1.0 (and 1.1 prefix undeclaration): QName syntax,
  #     prefix declared, reserved xml/xmlns prefixes and namespaces,
  #     attribute uniqueness by expanded name
  #   * encoding and byte validity, line-end normalization
  #
  # The class is also the strict lane's preparation step for engines
  # that cannot read every legal encoding (UTF-16, Japanese encodings)
  # or XML 1.1 restricted characters: {check!} returns the original
  # string untouched when no preparation is needed, and otherwise a
  # UTF-8 copy with the declaration's encoding (and an implausible
  # version) rewritten and XML 1.1 restricted character references
  # materialized so the engine can build the same tree.
  #
  #   Moxml::StrictWF.validate!(xml)   # raises Moxml::ParseError
  #   text = Moxml::StrictWF.check!(xml) # validates, returns engine text
  #
  # Recover-mode parsing (strict: false) does not call this class.
  class StrictWF
    XML_NS = "http://www.w3.org/XML/1998/namespace"
    XMLNS_NS = "http://www.w3.org/2000/xmlns/"

    # [4] NameStartChar (XML 1.0 5th edition; XML 1.1 uses the same
    # ranges). The colon is added for the XML Name production and
    # excluded for NCName.
    NCSTART_RANGES = "A-Za-z_" \
                     "\u00C0-\u00D6\u00D8-\u00F6\u00F8-\u02FF" \
                     "\u0370-\u037D\u037F-\u1FFF\u200C-\u200D" \
                     "\u2070-\u218F\u2C00-\u2FEF" \
                     "\u3001-\uD7FF\uF900-\uFDCF\uFDF0-\uFFFD" \
                     "\u{10000}-\u{EFFFF}"
    NCCHAR_RANGES = "#{NCSTART_RANGES}\\-.0-9\u00B7" \
                    "\u0300-\u036F\u203F-\u2040".freeze

    NAME_START_CLASS = "#{NCSTART_RANGES}:".freeze
    NAME_CHAR_CLASS = "#{NCCHAR_RANGES}:".freeze

    # Pattern sources, not Regexp objects: a Regexp constant is not
    # shareable across Ractors on older Rubies, and routing the source
    # through RactorLocal.regexp gives each Ractor its own compiled
    # object (#781/#914). Every source is frozen so the constants stay
    # Ractor-shareable on Ruby 3.4/4.0+.
    NAME_SCAN_SOURCE = "[#{NAME_START_CLASS}][#{NAME_CHAR_CLASS}]*".freeze
    NMTOKEN_SCAN_SOURCE = "[#{NAME_CHAR_CLASS}]+".freeze
    NCNAME_SOURCE = "\\A[#{NCSTART_RANGES}][#{NCCHAR_RANGES}]*\\z".freeze
    QNAME_SOURCE =
      "\\A[#{NCSTART_RANGES}][#{NCCHAR_RANGES}]*" \
      "(?::[#{NCSTART_RANGES}][#{NCCHAR_RANGES}]*)?\\z".freeze
    QNAME_SCAN_SOURCE =
      "[#{NCSTART_RANGES}][#{NCCHAR_RANGES}]*" \
      "(?::[#{NCSTART_RANGES}][#{NCCHAR_RANGES}]*)?".freeze
    # ASCII NCName scan for the byte fast path (same grammar as the
    # ASCII subset of NCSTART_RANGES / NCCHAR_RANGES).
    ASCII_NCNAME_SCAN_SOURCE = "[A-Za-z_][A-Za-z0-9_.-]*"

    # XML 1.0 [2] Char and XML 1.1 Char minus the literal restricted
    # characters (#x1-#x8, #xB, #xC, #xE-#x1F, #x7F-#x84, #x86-#x9F).
    # CR is already line-end normalized; #x85 NEL and #x2028 LS are
    # normalized too in XML 1.1, so the legal literal set below is the
    # same shape with the XML 1.1 control ranges excluded.
    ILLEGAL_CHAR_10_SOURCE =
      "[^\\u0009\\u000A\\u000D\\u0020-\\uD7FF\\uE000-\\uFFFD" \
      "\\u{10000}-\\u{10FFFF}]"
    ILLEGAL_CHAR_11_SOURCE =
      "[^\\u0009\\u000A\\u000D\\u0020-\\u007E\\u00A0-\\uD7FF" \
      "\\uE000-\\uFFFD\\u{10000}-\\u{10FFFF}]"

    S_SOURCE = "[ \\t\\r\\n]+"
    ENCODING_NAME_SOURCE = "\\A[A-Za-z][A-Za-z0-9._-]*\\z"
    VERSION_NUM_SOURCE = "\\A\\d+\\.\\d+\\z"
    PUBID_SOURCE =
      %q{\A[ \r\na-zA-Z0-9'()+,.\/:=?;!*#@$_%-]*\z}

    BINARY_ENCODING_SNIFF_SOURCE =
      %q{<\?xml[^>]*?\bencoding\s*=\s*(["'])([^"']*)\1}
    VERSION_SNIFF_SOURCE =
      %q{\A<\?xml\s+version\s*=\s*(?:"([^"]*)"|'([^']*)')}

    BUILTIN_ENTITIES = {
      "amp" => "&", "lt" => "<", "gt" => ">", "quot" => "\"",
      "apos" => "'"
    }.freeze

    XML_DECL_S_BYTES = [9, 10, 13, 32].freeze
    FAST_DECL_10 = %(<?xml version="1.0"?>)
    FAST_DECL_10_SQ = %(<?xml version='1.0'?>)
    FAST_DECL_ANY_SOURCE =
      "\\A<\\?xml[ \\t\\n]+version[ \\t\\n]*=[ \\t\\n]*" \
      "(?:\"1\\.0\"|'1\\.0')" \
      "(?:[ \\t\\n]+encoding[ \\t\\n]*=[ \\t\\n]*" \
      "(?i:\"utf-8\"|'utf-8'))?" \
      "(?:[ \\t\\n]+standalone[ \\t\\n]*=[ \\t\\n]*" \
      "(?:\"(?:yes|no)\"|'(?:yes|no)'))?" \
      "[ \\t\\n]*\\?>"
    NON_BUILTIN_REF_SOURCE = "&(?!(?:amp|lt|gt|quot|apos);)"
    CDATA_OR_PI_BYTES = [33, 63].freeze
    QUOTE_BYTES = [34, 39].freeze
    STANDALONE_VALUES = %w[yes no].freeze
    VALUE_DEFAULT_KINDS = %i[default fixed].freeze
    EMPTY_ENTITIES = [].freeze

    Entity = Struct.new(:name, :kind, :external, :unparsed, :value, :seq,
                        :notation)
    Attr = Struct.new(:name, :value, :default)

    attr_accessor :version11, :standalone_yes, :has_external_subset,
                  :pe_refs_in_internal_subset, :doctype_seen,
                  :declared_version

    def general_entities
      @general_entities ||= {}
    end

    def parameter_entities
      @parameter_entities ||= {}
    end

    def notations
      @notations ||= {}
    end

    def att_types
      @att_types ||= {}
    end

    def att_defaults
      @att_defaults ||= {}
    end

    def rewrites
      @rewrites ||= []
    end

    def att_defaults_for(element)
      @att_defaults && @att_defaults[element]
    end

    ROUTED_REGEXPS_KEY = :__moxml_strict_wf_regexps__

    class << self
      # Validates +xml+ against the strict well-formedness rules and
      # raises Moxml::ParseError on the first violation. Returns nil.
      def validate!(xml, **options)
        check!(xml, **options)
        nil
      end

      # Validates +xml+ and returns the string to hand to the engine:
      # the original object when no preparation is needed, otherwise a
      # UTF-8 copy decoded according to the BOM / encoding declaration,
      # line-end normalized, with the declaration rewritten and XML 1.1
      # restricted character references materialized.
      def check!(xml, **options)
        new(xml, **options).check!
      end

      # Adapter entry point for the strict engine lane. Simple ASCII
      # UTF-8 documents whose strict-engine parser already enforces the
      # full element/attribute grammar (and whose constructs the engine
      # does not validate are absent) pass without the Ruby grammar
      # walk; everything else runs {check!}. The caller's engine strict
      # parse answers structural and duplicate-attribute errors for the
      # admitted subset.
      def engine_text!(xml, **options)
        raw = xml.is_a?(String) ? xml : xml.to_s
        unless options[:require_declared_entities]
          return raw if engine_fast_admit?(raw)
          return raw if namespace_fast_admit?(raw)
        end

        check!(raw, **options)
      end

      # Per-Ractor Regexp table (#781/#914): every pattern the validator
      # runs is compiled through Moxml::RactorLocal.regexp from a frozen
      # source String, so a worker Ractor never reads a shared Regexp
      # constant and every Regexp is its own copy on Ruby < 4.0. The
      # table is built inside RactorLocal.fetch and made shareable so a
      # worker built under concurrent Ractors safely owns its copy.
      def routed_regexps
        if Moxml::RactorLocal.available?
          Moxml::RactorLocal.fetch(ROUTED_REGEXPS_KEY) do
            Moxml::RactorLocal.shareable(build_routed_regexps)
          end
        else
          @routed_regexps ||=
            Moxml::RactorLocal.shareable(build_routed_regexps)
        end
      end

      private

      # True for the subset the leptris strict engine already checks
      # completely: ASCII UTF-8, no prefixes (colon names), DTDs,
      # comments, PIs, CDATA, or CR; default-namespace declarations are
      # allowed unless they bind the reserved XML or xmlns namespaces,
      # and only builtin entity references are admitted. Any other
      # document runs the extended namespace scan or the full validator.
      def engine_fast_admit?(raw)
        return false unless raw.encoding == Encoding::UTF_8 && raw.valid_encoding?
        return false unless raw.ascii_only?
        return false unless raw.count("^\t\n\r -~").zero?
        return false if raw.include?(":") || raw.include?("<!") ||
          raw.include?("\r") || raw.include?("xmlns")

        r = routed_regexps
        return false if r[:non_builtin_ref].match?(raw)

        pos = if raw.start_with?(FAST_DECL_10)
                FAST_DECL_10.bytesize
              elsif raw.start_with?(FAST_DECL_10_SQ)
                FAST_DECL_10_SQ.bytesize
              elsif raw.start_with?("<?xml")
                m = r[:fast_decl_any].match(raw)
                return false unless m

                m.end(0)
              else
                0
              end
        raw.index("<?", pos).nil?
      end

      # Extended fast admit for common namespaced XML 1.0 documents: the
      # strict engine validates the element/attribute grammar, references
      # and structural rules for this subset, while the fast scan checks
      # QName syntax, namespace bindings/reserved declarations, duplicate
      # expanded-name attributes and illegal XML 1.0 characters. Anything
      # outside the subset (DTDs, comments, CDATA, PIs, CR/BOM/non-UTF-8,
      # non-builtin references, XML 1.1 declarations) falls back to the
      # full validator.
      def namespace_fast_admit?(raw)
        return false unless raw.encoding == Encoding::UTF_8 &&
          raw.valid_encoding?
        return false if raw.start_with?("\uFEFF") || raw.include?("\r") ||
          raw.include?("<!")

        r = routed_regexps
        pos = 0
        if raw.start_with?("<?xml")
          m = r[:fast_decl_any].match(raw)
          return false unless m

          pos = m.end(0)
        end
        return false if raw.index("<?", pos)
        return false if r[:non_builtin_ref].match?(raw)

        if raw.ascii_only?
          return false unless raw.count("^\t\n\r -~").zero?

          return fast_namespace_scan_ascii(
            raw, pos, r[:ascii_ncname_scan]
          )
        elsif r[:illegal10].match?(raw)
          return false
        end

        fast_namespace_scan(raw, pos, r)
      end

      def fast_skip?(scanner, regex)
        return false unless scanner.match?(regex)

        scanner.pos += scanner.matched_size
        true
      end

      # Returns the index of the first colon inside raw[start, len] or nil.
      # Bounded to the matched name so a name without a colon never scans
      # the rest of the document (the old index(":") scan was quadratic).
      def fast_colon_position(raw, start, len)
        stop = start + len
        i = start
        while i < stop
          return i if raw.getbyte(i) == 58

          i += 1
        end
        nil
      end

      # rubocop:disable Style/InfiniteLoop -- Kernel#loop allocates a
      #   block environment per iteration (one object per XML element)
      # rubocop:disable Style/MultipleComparison -- direct byte compares
      #   keep the hot scan allocation- and method-call-free
      # Zero-allocation ASCII byte scanner for {namespace_fast_admit?}.
      # Mirrors {fast_namespace_scan} acceptance exactly (same QName
      # grammar, whitespace sets, attribute value rules, namespace
      # bindings and duplicate expanded-name checks) without
      # per-element/per-attribute Ruby String allocations. QName tokens
      # use StringScanner#skip (a length-only C match); punctuation,
      # whitespace and delimiters are byte checks. Non-ASCII documents
      # keep the StringScanner path below.
      def fast_namespace_scan_ascii(raw, pos, ncname_scan)
        limit = raw.bytesize
        scanner = StringScanner.new(raw)
        i = pos
        depth = 0
        seen_root = false
        frame_depths = nil
        frame_hashes = nil
        frames_len = 0
        # Scratch storage for one element's prefixed attributes,
        # interleaved as [prefix_start, prefix_len, local_start,
        # local_len, resolved_uri] per attribute. Reused across all
        # elements so the scan allocates nothing per tag.
        prefixed = []
        prefixed_count = 0

        while true
          lt = raw.byteindex("<", i)
          if lt.nil?
            return false unless depth.zero? && seen_root

            return fast_ascii_ws_only?(raw, i, limit)
          end
          if lt > i && depth.zero? && !fast_ascii_ws_only?(raw, i, lt)
            return false
          end

          i = lt
          first = raw.getbyte(i + 1)
          if first == 47 # "/"
            name_start = i + 2
            scanner.pos = name_start
            first_len = scanner.skip(ncname_scan)
            return false unless first_len

            name_end = name_start + first_len
            if raw.getbyte(name_end) == 58 # ":"
              scanner.pos = name_end + 1
              local_len = scanner.skip(ncname_scan)
              name_end += 1 + local_len if local_len
            end
            i = name_end
            b = raw.getbyte(i)
            while b == 32 || b == 9 || b == 10 || b == 13
              i += 1
              b = raw.getbyte(i)
            end
            return false unless b == 62 && depth.positive? # ">"

            i += 1
            frames_len -= 1 while frames_len.positive? &&
                frame_depths[frames_len - 1] >= depth
            depth -= 1
          elsif first == 33 || first == 63 # "!" or "?"
            return false
          else
            name_start = i + 1
            scanner.pos = name_start
            first_len = scanner.skip(ncname_scan)
            return false unless first_len

            name_end = name_start + first_len
            ecolon = nil
            if raw.getbyte(name_end) == 58 # ":"
              scanner.pos = name_end + 1
              local_len = scanner.skip(ncname_scan)
              if local_len
                ecolon = name_end
                name_end += 1 + local_len
              end
            end
            i = name_end
            return false if depth.zero? && seen_root

            seen_root = true
            frame = nil
            prefixed_count = 0
            self_closing = false
            while true
              ws_start = i
              b = raw.getbyte(i)
              while b == 32 || b == 9 || b == 10 || b == 13
                i += 1
                b = raw.getbyte(i)
              end
              had_s = i > ws_start
              if b == 47 && raw.getbyte(i + 1) == 62 # "/>"
                i += 2
                self_closing = true
                break
              elsif b == 62 # ">"
                i += 1
                break
              end
              return false unless had_s

              astart = i
              scanner.pos = astart
              first_len = scanner.skip(ncname_scan)
              return false unless first_len

              aend = astart + first_len
              acolon = nil
              if raw.getbyte(aend) == 58 # ":"
                scanner.pos = aend + 1
                local_len = scanner.skip(ncname_scan)
                if local_len
                  acolon = aend
                  aend += 1 + local_len
                end
              end
              i = aend
              b = raw.getbyte(i)
              while b == 32 || b == 9 || b == 10 || b == 13
                i += 1
                b = raw.getbyte(i)
              end
              return false unless b == 61 # "="

              i += 1
              b = raw.getbyte(i)
              while b == 32 || b == 9 || b == 10 || b == 13
                i += 1
                b = raw.getbyte(i)
              end
              return false unless b == 34 || b == 39 # quote

              vstart = i + 1
              vend = raw.byteindex(b == 34 ? '"' : "'", vstart)
              return false if vend.nil?

              i = vend + 1
              alen = aend - astart
              xmlns_attr = if acolon
                             acolon == astart + 5 &&
                               fast_range_eq_ascii?(
                                 raw, astart, 5, "xmlns"
                               )
                           else
                             alen == 5 &&
                               fast_range_eq_ascii?(
                                 raw, astart, 5, "xmlns"
                               )
                           end
              if xmlns_attr
                frame = fast_declare_namespace_ascii(
                  raw, frame, astart, aend, acolon, vstart, vend
                )
                return false if frame == false
              elsif acolon
                base = prefixed_count * 5
                prefixed[base] = astart
                prefixed[base + 1] = acolon - astart
                prefixed[base + 2] = acolon + 1
                prefixed[base + 3] = aend - acolon - 1
                prefixed_count += 1
              end
            end

            elem_depth = depth + 1
            has_frame = !frame.nil?
            if has_frame
              frame_depths ||= []
              frame_hashes ||= []
              frame_depths[frames_len] = elem_depth
              frame_hashes[frames_len] = frame
              frames_len += 1
            end

            unless ecolon.nil?
              eplen = ecolon - name_start
              return false if fast_range_eq_ascii?(
                raw, name_start, eplen, "xmlns"
              )

              unless fast_range_eq_ascii?(raw, name_start, eplen, "xml")
                uri = fast_lookup_prefix_ascii(
                  raw, frame_hashes, frames_len, name_start, eplen
                )
                return false if uri.nil? || uri == :unbound
              end
            end

            k = 0
            while k < prefixed_count
              base = k * 5
              pstart = prefixed[base]
              plen = prefixed[base + 1]
              uri = if fast_range_eq_ascii?(raw, pstart, plen, "xml")
                      XML_NS
                    else
                      fast_lookup_prefix_ascii(
                        raw, frame_hashes, frames_len, pstart, plen
                      )
                    end
              return false if uri.nil? || uri == :unbound

              lstart = prefixed[base + 2]
              llen = prefixed[base + 3]
              j = 0
              while j < k
                jbase = j * 5
                if prefixed[jbase + 4] == uri &&
                    fast_ranges_eq_ascii?(
                      raw, prefixed[jbase + 2], prefixed[jbase + 3],
                      lstart, llen
                    )
                  return false
                end

                j += 1
              end
              prefixed[base + 4] = uri
              k += 1
            end

            if self_closing
              if has_frame
                frames_len -= 1
                frame_hashes[frames_len] = nil
              end
            else
              depth = elem_depth
            end
          end
        end
      end

      # True when raw[from, to) contains only space, tab or LF (the
      # fast-path whitespace set outside tags; CR is rejected earlier).
      def fast_ascii_ws_only?(raw, from, to)
        i = from
        while i < to
          b = raw.getbyte(i)
          return false unless b == 32 || b == 9 || b == 10

          i += 1
        end
        true
      end
      # rubocop:enable Style/MultipleComparison
      # rubocop:enable Style/InfiniteLoop

      def fast_range_eq_ascii?(raw, start, len, str)
        return false unless str.bytesize == len

        j = 0
        while j < len
          return false unless raw.getbyte(start + j) == str.getbyte(j)

          j += 1
        end
        true
      end

      def fast_ranges_eq_ascii?(raw, start1, len1, start2, len2)
        return false unless len1 == len2

        j = 0
        while j < len1
          return false if raw.getbyte(start1 + j) != raw.getbyte(start2 + j)

          j += 1
        end
        true
      end

      # Topmost namespace frame binding for the prefix range, or nil.
      # Frames are flat [key, value, ...] arrays; keys are declaration
      # prefix Strings and values are URI Strings (or :unbound).
      def fast_lookup_prefix_ascii(raw, frame_hashes, frames_len, pstart, plen)
        fi = frames_len - 1
        while fi >= 0
          frame = frame_hashes[fi]
          fk = 0
          flen = frame.length
          while fk < flen
            key = frame[fk]
            if key.bytesize == plen
              j = 0
              while j < plen && raw.getbyte(pstart + j) == key.getbyte(j)
                j += 1
              end
              return frame[fk + 1] if j == plen
            end
            fk += 2
          end
          fi -= 1
        end
        nil
      end

      # Applies one xmlns declaration's reserved-namespace checks and
      # returns the updated frame (flat [prefix, uri, ...] array), or
      # false when the declaration must fall back. Declarations are rare
      # so this cold helper keeps the hot scan readable.
      def fast_declare_namespace_ascii(raw, frame, astart, aend, acolon,
                                       vstart, vend)
        vlen = vend - vstart
        if acolon.nil?
          # Default namespace declarations only need the reserved-
          # namespace validation: the fast scan never resolves an
          # unprefixed name, and default undeclaration is legal.
          return false if fast_range_eq_ascii?(raw, vstart, vlen, XML_NS) ||
            fast_range_eq_ascii?(raw, vstart, vlen, XMLNS_NS)

          return frame
        end

        dstart = astart + 6
        dlen = aend - dstart
        if fast_range_eq_ascii?(raw, dstart, dlen, "xml")
          return false unless fast_range_eq_ascii?(
            raw, vstart, vlen, XML_NS
          )

          return frame
        end
        if fast_range_eq_ascii?(raw, dstart, dlen, "xmlns") ||
            vlen.zero? ||
            fast_range_eq_ascii?(raw, vstart, vlen, XML_NS) ||
            fast_range_eq_ascii?(raw, vstart, vlen, XMLNS_NS)
          return false
        end

        frame ||= []
        key = raw.byteslice(dstart, dlen)
        val = raw.byteslice(vstart, vlen)
        fk = 0
        flen = frame.length
        while fk < flen
          if frame[fk] == key
            frame[fk + 1] = val
            break
          end
          fk += 2
        end
        frame << key << val if fk == flen
        frame
      end

      def fast_namespace_scan(raw, pos, regexps)
        scanner = StringScanner.new(raw)
        scanner.pos = pos
        depth = 0
        seen_root = false
        frames = []
        loop do
          distance = scanner.exist?(regexps[:lt])
          if distance.nil?
            return false unless depth.zero? && seen_root

            tail = raw.byteslice(scanner.pos, raw.bytesize - scanner.pos)
            return tail.count("^ \t\n").zero?
          end
          # exist? counts bytes through the matching "<".
          lt = scanner.pos + distance - 1
          if lt > scanner.pos && depth.zero?
            text = raw.byteslice(scanner.pos, lt - scanner.pos)
            return false unless text.count("^ \t\n").zero?
          end
          scanner.pos = lt
          first = raw.getbyte(lt + 1)
          if first == 47 # "/"
            scanner.pos = lt + 2
            start = scanner.pos
            return false unless scanner.match?(regexps[:qname_scan])

            scanner.pos = start + scanner.matched_size
            fast_skip?(scanner, regexps[:s])
            return false unless fast_skip?(scanner, regexps[:gt]) && depth.positive?

            frames.pop while !frames.empty? && frames.last[0] >= depth
            depth -= 1
          elsif CDATA_OR_PI_BYTES.include?(first)
            return false
          else
            scanner.pos = lt + 1
            start = scanner.pos
            return false unless scanner.match?(regexps[:qname_scan])

            len = scanner.matched_size
            colon = fast_colon_position(raw, start, len)
            prefix = colon ? raw.byteslice(start, colon - start) : nil
            scanner.pos = start + len
            return false if depth.zero? && seen_root

            seen_root = true
            frame = scan_fast_start_tag(raw, scanner, regexps)
            return false unless frame

            elem_depth = depth + 1
            frames << [elem_depth, frame[0]] if frame[0]
            return false unless fast_prefixes_ok?(prefix, frame[1], frames)

            if frame[2]
              frames.pop if frame[0]
            else
              depth = elem_depth
            end
          end
        end
      end

      # Scans a start tag's attributes; returns [namespace_frame,
      # prefixed_attrs, self_closing] or nil on fallback.
      def scan_fast_start_tag(raw, scanner, regexps)
        frame = nil
        prefixed = nil
        loop do
          had_s = fast_skip?(scanner, regexps[:s])
          if fast_skip?(scanner, regexps[:selfclose])
            return [frame, prefixed, true]
          elsif fast_skip?(scanner, regexps[:gt])
            return [frame, prefixed, false]
          end
          return nil unless had_s

          astart = scanner.pos
          return nil unless scanner.match?(regexps[:qname_scan])

          alen = scanner.matched_size
          acolon = fast_colon_position(raw, astart, alen)
          scanner.pos = astart + alen
          prefix = acolon ? raw.byteslice(astart, acolon - astart) : nil

          fast_skip?(scanner, regexps[:s])
          return nil unless fast_skip?(scanner, regexps[:eq])

          fast_skip?(scanner, regexps[:s])
          quote = raw.getbyte(scanner.pos)
          return nil unless QUOTE_BYTES.include?(quote)

          scanner.pos += 1
          value_re = quote == 34 ? regexps[:not_dq] : regexps[:not_sq]
          xmlns_attr = prefix == "xmlns" ||
            (prefix.nil? && alen == 5 &&
             raw.byteslice(astart, 5) == "xmlns")
          if xmlns_attr
            val = scanner.scan(value_re)
            return nil unless val && raw.getbyte(scanner.pos) == quote

            scanner.pos += 1
            frame ||= {}
            if prefix.nil?
              return nil if [XML_NS, XMLNS_NS].include?(val)

              frame[nil] = val.empty? ? :unbound : val
            else
              decl_prefix = raw.byteslice(astart + 6, alen - 6)
              if decl_prefix == "xml"
                return nil unless val == XML_NS
              elsif decl_prefix == "xmlns" ||
                  [XML_NS, XMLNS_NS].include?(val) || val.empty?
                return nil
              else
                frame[decl_prefix] = val
              end
            end
          else
            fast_skip?(scanner, value_re)
            return nil unless raw.getbyte(scanner.pos) == quote

            scanner.pos += 1
            if prefix
              local = raw.byteslice(acolon + 1, astart + alen - acolon - 1)
              (prefixed ||= []) << prefix << local
            end
          end
        end
      end

      def fast_prefixes_ok?(prefix, prefixed, frames)
        if prefix
          return false if prefix == "xmlns"

          if prefix != "xml"
            uri = fast_lookup_prefix(frames, prefix)
            return false if uri.nil? || uri == :unbound
          end
        end
        return true unless prefixed

        count = prefixed.length / 2
        expanded = Array.new(count * 2)
        i = 0
        while i < count
          attr_prefix = prefixed[i * 2]
          local = prefixed[(i * 2) + 1]
          uri = if attr_prefix == "xml"
                  XML_NS
                else
                  fast_lookup_prefix(frames, attr_prefix)
                end
          return false if uri.nil? || uri == :unbound

          j = 0
          while j < i
            return false if expanded[j * 2] == uri &&
              expanded[(j * 2) + 1] == local

            j += 1
          end
          expanded[i * 2] = uri
          expanded[(i * 2) + 1] = local
          i += 1
        end
        true
      end

      def fast_lookup_prefix(frames, prefix)
        i = frames.length - 1
        while i >= 0
          frame = frames[i][1]
          return frame[prefix] if frame.key?(prefix)

          i -= 1
        end
        nil
      end

      def build_routed_regexps
        {
          name_scan: Moxml::RactorLocal.regexp(NAME_SCAN_SOURCE),
          nmtoken_scan: Moxml::RactorLocal.regexp(NMTOKEN_SCAN_SOURCE),
          ncname: Moxml::RactorLocal.regexp(NCNAME_SOURCE),
          qname: Moxml::RactorLocal.regexp(QNAME_SOURCE),
          qname_scan: Moxml::RactorLocal.regexp(QNAME_SCAN_SOURCE),
          ascii_ncname_scan: Moxml::RactorLocal.regexp(
            ASCII_NCNAME_SCAN_SOURCE,
          ),
          illegal10: Moxml::RactorLocal.regexp(ILLEGAL_CHAR_10_SOURCE),
          illegal11: Moxml::RactorLocal.regexp(ILLEGAL_CHAR_11_SOURCE),
          s: Moxml::RactorLocal.regexp(S_SOURCE),
          encoding_name: Moxml::RactorLocal.regexp(ENCODING_NAME_SOURCE),
          version_num: Moxml::RactorLocal.regexp(VERSION_NUM_SOURCE),
          pubid: Moxml::RactorLocal.regexp(PUBID_SOURCE),
          binary_encoding_sniff: Moxml::RactorLocal.regexp(
            BINARY_ENCODING_SNIFF_SOURCE, Regexp::NOENCODING
          ),
          version_sniff: Moxml::RactorLocal.regexp(VERSION_SNIFF_SOURCE),
          nel_ls: Moxml::RactorLocal.regexp("[\\u0085\\u2028]"),
          line_end11: Moxml::RactorLocal.regexp(
            "\\r\\n?|\\u0085|\\u2028",
          ),
          line_end10: Moxml::RactorLocal.regexp("\\r\\n?"),
          simple_version: Moxml::RactorLocal.regexp("\\A1\\.\\d+\\z"),
          attval_dq_chunk: Moxml::RactorLocal.regexp("[^<&\"]+"),
          attval_sq_chunk: Moxml::RactorLocal.regexp("[^<&']+"),
          attr_text_chunk: Moxml::RactorLocal.regexp("[^<&]+"),
          eval_dq_chunk: Moxml::RactorLocal.regexp("[^%&\"]+"),
          eval_sq_chunk: Moxml::RactorLocal.regexp("[^%&']+"),
          text_chunk: Moxml::RactorLocal.regexp("[^<&\\]]+"),
          tokenized_type: Moxml::RactorLocal.regexp(
            "CDATA|IDREFS|IDREF|ID|ENTITIES|ENTITY|NMTOKENS|NMTOKEN|" \
            "NOTATION",
          ),
          lt: Moxml::RactorLocal.regexp("<"),
          percent: Moxml::RactorLocal.regexp("%"),
          pi_end: Moxml::RactorLocal.regexp("\\?>"),
          quote: Moxml::RactorLocal.regexp("[\"']"),
          not_dq: Moxml::RactorLocal.regexp("[^\"]*"),
          not_sq: Moxml::RactorLocal.regexp("[^']*"),
          eq: Moxml::RactorLocal.regexp("="),
          comment_marker: Moxml::RactorLocal.regexp("--"),
          gt: Moxml::RactorLocal.regexp(">"),
          cdata_end: Moxml::RactorLocal.regexp("\\]\\]>"),
          selfclose: Moxml::RactorLocal.regexp("/>"),
          amp: Moxml::RactorLocal.regexp("&"),
          hash: Moxml::RactorLocal.regexp("#"),
          collapse_spaces: Moxml::RactorLocal.regexp(" +"),
          leading_space: Moxml::RactorLocal.regexp("\\A "),
          trailing_space: Moxml::RactorLocal.regexp(" \\z"),
          hex_prefix: Moxml::RactorLocal.regexp("x"),
          hex_digits: Moxml::RactorLocal.regexp("[0-9a-fA-F]+"),
          digits: Moxml::RactorLocal.regexp("[0-9]+"),
          semicolon: Moxml::RactorLocal.regexp(";"),
          lbracket: Moxml::RactorLocal.regexp("\\["),
          rbracket: Moxml::RactorLocal.regexp("\\]"),
          system_kw: Moxml::RactorLocal.regexp("SYSTEM"),
          public_kw: Moxml::RactorLocal.regexp("PUBLIC"),
          empty_kw: Moxml::RactorLocal.regexp("EMPTY"),
          any_kw: Moxml::RactorLocal.regexp("ANY"),
          lparen: Moxml::RactorLocal.regexp("\\("),
          rparen: Moxml::RactorLocal.regexp("\\)"),
          bar: Moxml::RactorLocal.regexp("\\|"),
          star: Moxml::RactorLocal.regexp("\\*"),
          comma: Moxml::RactorLocal.regexp(","),
          occurrence: Moxml::RactorLocal.regexp("[?*+]"),
          required_kw: Moxml::RactorLocal.regexp("#REQUIRED"),
          implied_kw: Moxml::RactorLocal.regexp("#IMPLIED"),
          fixed_kw: Moxml::RactorLocal.regexp("#FIXED"),
          ndata_kw: Moxml::RactorLocal.regexp("NDATA"),
          builtin_ref: Moxml::RactorLocal.regexp(
            "(?:amp|lt|gt|quot|apos);",
          ),
          fast_decl_any: Moxml::RactorLocal.regexp(FAST_DECL_ANY_SOURCE),
          non_builtin_ref: Moxml::RactorLocal.regexp(NON_BUILTIN_REF_SOURCE),
        }.freeze
      end
    end

    def initialize(xml, skip_dup_detection: false,
                   require_declared_entities: false)
      @r = self.class.routed_regexps
      @raw = xml.is_a?(String) ? xml : xml.to_s
      @skip_dup_detection = skip_dup_detection
      @require_declared_entities = require_declared_entities
      @version11 = false
      @standalone_yes = false
      @has_external_subset = false
      @pe_refs_in_internal_subset = false
      @doctype_seen = false
      @general_entities = nil
      @parameter_entities = nil
      @notations = nil
      @att_types = nil
      @att_defaults = nil
      @rewrites = nil
      @seq = 0
      @decoded_non_utf8 = false
      @bom_stripped = false
      @normalized = false
      @declared_version = nil
      @declared_encoding_name = nil
      @decl_encoding_span = nil
      @decl_version_span = nil
      @text = nil
    end

    def check!
      decode!
      sniff_version!
      normalize_line_ends!
      check_chars!
      Parser.new(self, @text, mode: :document,
                              skip_dup: @skip_dup_detection).parse_document
      build_engine_text!
    end

    def skip_dup_detection?
      @skip_dup_detection
    end

    # True when a general entity reference must resolve to a declaration
    # in the internal subset: WFC Entity Declared (XML 1.0 §4.1).
    # Documents without a DOCTYPE are exempt: moxml's entity
    # preservation model keeps named HTML entities (&nbsp;, &copy;,
    # &mdash; ...) in DTD-less XML snippets rather than rejecting them,
    # and the strict lane preserves that contract.
    def entity_declared_enforced?
      (@require_declared_entities && !@has_external_subset &&
        !@pe_refs_in_internal_subset) ||
        @standalone_yes ||
        (@doctype_seen && !@has_external_subset &&
          !@pe_refs_in_internal_subset)
    end

    def att_type(element, attr)
      return nil unless @att_types

      types = @att_types[element]
      types && types[attr]
    end

    def next_seq!
      @seq += 1
    end

    def current_seq
      @seq
    end

    def record_rewrite(start_pos, end_pos, replacement)
      (@rewrites ||= []) << [start_pos, end_pos, replacement]
    end

    def record_decl_encoding_span(span)
      @decl_encoding_span = span
    end

    def record_decl_version_span(span)
      @decl_version_span = span
    end

    def declared_encoding_name
      @declared_encoding_name
    end

    def decoded_non_utf8?
      @decoded_non_utf8
    end

    def validate_entity_content(ent, active:, ns_stack:, check_ns:, skip_dup:)
      if active.include?(ent.name)
        fail_rule!(
          :entity_recursion,
          "recursive entity reference &#{ent.name};",
          source: ent.value, pos: 0,
        )
      end

      parser = Parser.new(
        self, ent.value, mode: :entity_content,
                         ns_stack: ns_stack.dup,
                         active_entities: active + [ent.name],
                         check_ns: check_ns, skip_dup: skip_dup
      )
      parser.parse_entity_content
    end

    def fail_rule!(rule, message, source: @text, pos: 0)
      line, column = line_column(source || "", pos)
      raise Moxml::ParseError.new(
        "XML parse error at byte #{pos}: #{message} (rule: #{rule})",
        line: line, column: column, offset: pos,
      )
    end

    private

    def line_column(source, byte_pos)
      prefix = (source.byteslice(0, byte_pos) || "")
        .dup.force_encoding(Encoding::UTF_8)
      prefix = prefix.scrub("?") unless prefix.valid_encoding?
      line = prefix.count("\n") + 1
      last_nl = prefix.rindex("\n")
      column = last_nl ? (prefix.length - last_nl) : (prefix.length + 1)
      [line, column]
    end

    # -- decoding ---------------------------------------------------------

    def decode!
      unless @raw.encoding == Encoding::BINARY
        # The caller's String encoding owns the bytes: a UTF-8 String
        # whose declaration names another encoding is already UTF-8
        # text (moxml rewrites the declaration for the engine, #604),
        # and a String in a foreign Ruby encoding is transcoded from
        # that encoding. Only binary input (File.binread, sockets)
        # falls back to BOM / declared-encoding sniffing below.
        if @raw.valid_encoding?
          @declared_encoding_name = sniff_encoding(@raw)
          if @raw.encoding == Encoding::UTF_8
            if @raw.start_with?("\uFEFF")
              @text = @raw.delete_prefix("\uFEFF")
              @bom_stripped = true
            else
              @text = @raw
            end
          elsif @raw.encoding == Encoding::US_ASCII
            decode_utf8!(@raw)
          else
            @text = @raw.encode(Encoding::UTF_8)
            @decoded_non_utf8 = true
          end
          return
        end
        fail_rule!(
          :encoding,
          "Invalid bytes in character encoding (#{@raw.encoding.name})",
          source: "", pos: 0,
        )
      end

      bytes = @raw
      if (body = bom_body(bytes, "\xEF\xBB\xBF".b))
        decode_utf8!(body)
        @bom_stripped = true
        return
      end
      if (body = bom_body(bytes, "\x00\x00\xFE\xFF".b))
        decode_transcoded!(Encoding::UTF_32BE, body)
        @bom_stripped = true
        return
      end
      if (body = bom_body(bytes, "\xFF\xFE\x00\x00".b))
        decode_transcoded!(Encoding::UTF_32LE, body)
        @bom_stripped = true
        return
      end
      if (body = bom_body(bytes, "\xFF\xFE".b))
        decode_transcoded!(Encoding::UTF_16LE, body)
        @bom_stripped = true
        return
      end
      if (body = bom_body(bytes, "\xFE\xFF".b))
        decode_transcoded!(Encoding::UTF_16BE, body)
        @bom_stripped = true
        return
      end

      decode_without_bom!(bytes)
    end

    def bom_body(bytes, bom)
      bytes.start_with?(bom) ? bytes.byteslice(bom.bytesize, bytes.bytesize) : nil
    end

    def decode_without_bom!(bytes)
      if bytes.start_with?("\x00<\x00?".b) || bytes.start_with?("<\x00?\x00".b)
        fail_rule!(
          :encoding,
          "UTF-16 entities must begin with a byte order mark",
          source: "", pos: 0,
        )
      end

      declared = sniff_encoding(bytes)
      if declared
        @declared_encoding_name = declared
        if @r[:encoding_name].match?(declared)
          lower = declared.downcase
          if ["utf-16", "utf-16le", "utf-16be", "utf16"].include?(lower)
            fail_rule!(
              :encoding,
              "document declares encoding #{declared.inspect} but has no " \
              "byte order mark",
              source: "", pos: 0,
            )
          end
          encoding = find_encoding(declared)
          if encoding.nil?
            fail_rule!(
              :encoding,
              "unknown encoding #{declared.inspect}",
              source: "", pos: 0,
            )
          end
          if [Encoding::UTF_8, Encoding::US_ASCII].include?(encoding)
            decode_utf8!(bytes)
          else
            decode_transcoded!(encoding, bytes)
          end
        else
          # Malformed EncName: decode as UTF-8 so the declaration grammar
          # reports the violation at the right place.
          decode_utf8!(bytes)
        end
        return
      end

      if ![Encoding::BINARY, Encoding::UTF_8, Encoding::US_ASCII].include?(@raw.encoding) && @raw.valid_encoding?
        @text = @raw.encode(Encoding::UTF_8)
        @decoded_non_utf8 = true
        return
      end

      decode_utf8!(bytes)
    end

    def sniff_encoding(bytes)
      return nil unless bytes.getbyte(0) == 60 && bytes.getbyte(1) == 63 &&
        bytes.getbyte(2) == 120 && bytes.getbyte(3) == 109 &&
        bytes.getbyte(4) == 108

      lead = bytes.getbyte(5)
      return nil unless lead && XML_DECL_S_BYTES.include?(lead)

      head = bytes.bytesize > 512 ? bytes.byteslice(0, 512).b : bytes
      match = @r[:binary_encoding_sniff].match(head)
      match && match[2]
    end

    def find_encoding(name)
      Encoding.find(name)
    rescue ArgumentError
      nil
    end

    def decode_utf8!(bytes)
      candidate = bytes.dup.force_encoding(Encoding::UTF_8)
      unless candidate.valid_encoding?
        fail_rule!(
          :encoding,
          "Invalid bytes in character encoding (UTF-8)",
          source: "", pos: 0,
        )
      end
      if candidate.start_with?("\uFEFF")
        candidate = candidate.delete_prefix("\uFEFF")
        @bom_stripped = true
      end
      @text = candidate
    end

    def decode_transcoded!(encoding, bytes)
      candidate = bytes.dup.force_encoding(encoding)
      unless candidate.valid_encoding?
        fail_rule!(
          :encoding,
          "Invalid bytes in character encoding (#{encoding.name})",
          source: "", pos: 0,
        )
      end
      @text = candidate.encode(Encoding::UTF_8)
      @decoded_non_utf8 = true
    rescue EncodingError => e
      fail_rule!(
        :encoding,
        "Invalid bytes in character encoding (#{encoding.name}): " \
        "#{e.message}",
        source: "", pos: 0,
      )
    end

    def sniff_version!
      @declared_version = nil
      @version11 = false
      if @text.start_with?("<?xml")
        lead = @text.getbyte(5)
        if lead && XML_DECL_S_BYTES.include?(lead)
          head = @text[0, 512]
          if (match = @r[:version_sniff].match(head))
            @declared_version = match[1] || match[2]
          end
        end
      end
      @version11 = (@declared_version == "1.1")
    end

    def normalize_line_ends!
      before = @text
      if @version11
        return unless before.include?("\r") ||
          @r[:nel_ls].match?(before)

        @text = before.gsub(@r[:line_end11], "\n")
      else
        return unless before.include?("\r")

        @text = before.gsub(@r[:line_end10], "\n")
      end
      @normalized = true
    end

    def check_chars!
      # ASCII documents have one legal character set in XML 1.0 and
      # XML 1.1; String#count scans in C (~30 us for 46 KB) versus the
      # Unicode character-class regexp (~1 ms). Only invalid input
      # falls through to the regexp to name the offending code point.
      return if @text.ascii_only? && @text.count("^\t\n\r -~").zero?

      regex = @version11 ? @r[:illegal11] : @r[:illegal10]
      match = regex.match(@text)
      return unless match

      char_index = match.begin(0)
      byte_pos = @text[0, char_index].bytesize
      cp = match[0].ord
      fail_rule!(
        :char,
        format("illegal character U+%04X", cp),
        source: @text, pos: byte_pos,
      )
    end

    def build_engine_text!
      transforms = @decoded_non_utf8 || @bom_stripped || @normalized ||
        (@rewrites && !@rewrites.empty?)
      transforms ||= !@decl_encoding_span.nil? &&
        !@declared_encoding_name.nil? &&
        !@declared_encoding_name.casecmp?("utf-8")
      transforms ||= !@decl_version_span.nil? &&
        !simple_version?(@declared_version)
      return @raw unless transforms

      rewrites = (@rewrites || []).dup
      if @decl_encoding_span
        rewrites << [@decl_encoding_span[0], @decl_encoding_span[1], "UTF-8"]
      end
      if @decl_version_span && !simple_version?(@declared_version)
        rewrites << [@decl_version_span[0], @decl_version_span[1], "1.0"]
      end
      apply_rewrites(@text, rewrites)
    end

    def simple_version?(version)
      version.nil? || version == "1.0" || version == "1.1" ||
        @r[:simple_version].match?(version)
    end

    def apply_rewrites(text, rewrites)
      return text.dup if rewrites.empty?

      by_start = rewrites.sort_by { |from, _to, _rep| from }
      out = String.new(encoding: Encoding::UTF_8, capacity: text.bytesize)
      cursor = 0
      by_start.each do |from, to, replacement|
        next if from < cursor

        out << text.byteslice(cursor, from - cursor) if from > cursor
        out << replacement
        cursor = to
      end
      out << text.byteslice(cursor, text.bytesize - cursor) if cursor < text.bytesize
      out
    end

    # A position log for error messages raised outside a scanner.
    def fail_outside!(rule, message, source, pos)
      fail_rule!(rule, message, source: source, pos: pos)
    end

    # -- XML grammar parser ----------------------------------------------

    # Parses one entity's character stream. A document parser has
    # mode :document; entity replacement text parses as mode
    # :entity_content (the `content` production); internal parameter
    # entity replacement text parses as mode :dtd_pe.
    class Parser
      def initialize(strict_wf, src, mode:, ns_stack: nil,
                     active_entities: EMPTY_ENTITIES,
                     check_ns: true, skip_dup: false)
        r = StrictWF.routed_regexps
        @r = r
        @re_s = r[:s]
        @re_name_scan = r[:name_scan]
        @re_nmtoken_scan = r[:nmtoken_scan]
        @re_qname = r[:qname]
        @re_ncname = r[:ncname]
        @re_text_chunk = r[:text_chunk]
        @re_attval_dq = r[:attval_dq_chunk]
        @re_attval_sq = r[:attval_sq_chunk]
        @re_eval_dq = r[:eval_dq_chunk]
        @re_eval_sq = r[:eval_sq_chunk]
        @wf = strict_wf
        @src = src
        @s = StringScanner.new(src)
        @mode = mode
        @ns_stack = ns_stack || []
        @active_entities = active_entities
        @check_ns = check_ns
        @skip_dup = skip_dup
      end

      def parse_document
        parse_xml_decl if xml_decl_start?
        parse_misc
        if starts_with?("<!DOCTYPE")
          parse_doctype
          parse_misc
        end
        fail!(:document, "document has no root element") if @s.eos?
        fail!(:document, "content is not allowed in the prolog") unless
          @s.match?(@r[:lt])
        parse_element
        parse_misc
        return if @s.eos?

        fail!(:document, "content is not allowed after the root element")
      end

      def parse_entity_content
        loop do
          return if @s.eos?

          if starts_with?("<!--")
            parse_comment
          elsif starts_with?("<![CDATA[")
            parse_cdata
          elsif starts_with?("<?")
            parse_pi
          elsif starts_with?("</")
            fail!(:element, "unexpected end tag in entity replacement text")
          elsif starts_with?("<")
            parse_element
          else
            parse_chardata
          end
        end
      end

      def parse_dtd_pe
        loop do
          skip_s
          return if @s.eos?

          if starts_with?("<!--")
            parse_comment
          elsif starts_with?("<?")
            parse_pi
          elsif starts_with?("<!ELEMENT")
            parse_element_decl
          elsif starts_with?("<!ATTLIST")
            parse_attlist_decl
          elsif starts_with?("<!ENTITY")
            parse_entity_decl
          elsif starts_with?("<!NOTATION")
            parse_notation_decl
          elsif @s.match?(@r[:percent])
            parse_pe_reference_in_decl_sep
          else
            fail!(:dtd,
                  "unexpected content in parameter entity replacement text")
          end
        end
      end

      private

      def fail!(rule, message, pos: nil, source: @src)
        @wf.fail_rule!(rule, message, source: source,
                                      pos: pos || @s.pos)
      end

      def starts_with?(str)
        pos = @s.pos
        return false unless @src.getbyte(pos) == str.getbyte(0)

        len = str.bytesize
        return true if len == 1

        i = 1
        while i < len
          return false unless @src.getbyte(pos + i) == str.getbyte(i)

          i += 1
        end
        true
      end

      def expect_literal(str, rule, message)
        if starts_with?(str)
          @s.pos += str.bytesize
        else
          fail!(rule, message)
        end
      end

      def skip_s
        @s.skip(@re_s)
      end

      def require_s(rule, message = "whitespace expected")
        skip_s || fail!(rule, message)
      end

      def scan_name_token
        @s.scan(@re_name_scan)
      end

      def parse_qname(what, rule: :name)
        start = @s.pos
        token = scan_name_token
        fail!(rule, "expected #{what}") if token.nil? || token.empty?
        return token if @re_qname.match?(token)

        fail!(:namespace_name,
              "invalid #{what} #{token.inspect}: not a QName", pos: start)
      end

      def parse_ncname(what, rule: :name)
        start = @s.pos
        token = scan_name_token
        fail!(rule, "expected #{what}") if token.nil? || token.empty?
        return token if @re_ncname.match?(token)

        fail!(:namespace_name,
              "invalid #{what} #{token.inspect}: not an NCName", pos: start)
      end

      # -- XML declaration ------------------------------------------------

      def xml_decl_start?
        return false unless @s.pos.zero? && starts_with?("<?xml")

        lead = @src.getbyte(5)
        lead && XML_DECL_S_BYTES.include?(lead)
      end

      def parse_xml_decl
        decl_start = @s.pos
        expect_literal("<?xml", :declaration, "malformed XML declaration")
        require_s(:declaration, "malformed XML declaration")
        version = parse_decl_pseudo_attr_value("version", :declaration)
        unless @r[:version_num].match?(version)
          fail!(:declaration,
                "invalid XML version #{version.inspect} in XML declaration",
                pos: decl_start)
        end
        @wf.record_decl_version_span(@value_span) if @value_span

        encoding = nil
        standalone = nil
        seen_encoding = false
        seen_standalone = false
        loop do
          had_s = !skip_s.nil?
          if @s.skip(@r[:pi_end])
            break
          end

          unless had_s
            fail!(:declaration,
                  "whitespace expected before XML declaration attribute")
          end

          if starts_with?("encoding")
            if seen_encoding || seen_standalone
              fail!(:declaration,
                    "unexpected encoding attribute in XML declaration")
            end
            encoding = parse_decl_pseudo_attr_value("encoding", :declaration)
            unless @r[:encoding_name].match?(encoding)
              fail!(:declaration,
                    "invalid encoding name #{encoding.inspect} in XML " \
                    "declaration", pos: @value_span ? @value_span[0] : @s.pos)
            end
            @wf.record_decl_encoding_span(@value_span) if @value_span
            seen_encoding = true
          elsif starts_with?("standalone")
            if seen_standalone
              fail!(:declaration,
                    "duplicate standalone attribute in XML declaration")
            end
            standalone = parse_decl_pseudo_attr_value("standalone",
                                                      :declaration)
            unless STANDALONE_VALUES.include?(standalone)
              fail!(:declaration,
                    "standalone must be 'yes' or 'no', got #{standalone.inspect}")
            end
            seen_standalone = true
          else
            fail!(:declaration, "malformed XML declaration")
          end
        end

        @wf.standalone_yes = (standalone == "yes")
        @wf.declared_version = version
        @wf.version11 = (version == "1.1")
      end

      def parse_decl_pseudo_attr_value(name, rule)
        fail!(rule, "malformed XML declaration (#{name})") unless
          starts_with?(name)

        @s.pos += name.bytesize
        parse_eq(rule)
        quote = @s.scan(@r[:quote])
        fail!(rule, "expected quoted value for #{name}") unless quote
        start_pos = @s.pos
        value = @s.scan(quote == '"' ? @r[:not_dq] : @r[:not_sq])
        fail!(rule, "unterminated value for #{name}") unless
          @src.getbyte(@s.pos) == quote.getbyte(0)
        end_pos = @s.pos
        @s.pos += 1
        @value_span = [start_pos, end_pos]
        value
      end

      def parse_eq(rule)
        skip_s
        unless @s.skip(@r[:eq])
          fail!(rule, "expected '='")
        end
        skip_s
      end

      # -- prolog misc ----------------------------------------------------

      def parse_misc
        loop do
          skip_s
          if starts_with?("<!--")
            parse_comment
          elsif starts_with?("<?")
            parse_pi
          else
            return
          end
        end
      end

      def parse_comment
        expect_literal("<!--", :comment, "malformed comment")
        fail!(:comment, "unterminated comment") unless
          @s.skip_until(@r[:comment_marker])
        return if @s.skip(@r[:gt])

        fail!(:comment, "comment must not contain '--'")
      end

      def parse_pi
        target_pos = @s.pos
        expect_literal("<?", :pi, "malformed processing instruction")
        target = parse_ncname("processing instruction target")
        if target.casecmp?("xml")
          fail!(:pi,
                "processing instruction target 'xml' is reserved",
                pos: target_pos)
        end
        return if @s.skip(@r[:pi_end])

        unless skip_s
          fail!(:pi,
                "processing instruction target must be followed by " \
                "whitespace or '?>'")
        end
        fail!(:pi, "unterminated processing instruction") unless
          @s.skip_until(@r[:pi_end])
      end

      def parse_cdata
        expect_literal("<![CDATA[", :cdata, "malformed CDATA section")
        fail!(:cdata, "unterminated CDATA section") unless
          @s.skip_until(@r[:cdata_end])
      end

      # -- elements -------------------------------------------------------

      def parse_element
        expect_literal("<", :element, "expected '<'")
        name = parse_qname("element name")
        attrs = nil
        first_name = nil
        first_value = nil
        self_closing = false
        loop do
          had_s = !skip_s.nil?
          if @s.skip(@r[:selfclose])
            self_closing = true
            break
          elsif @s.skip(@r[:gt])
            break
          end
          unless had_s
            fail!(:attribute,
                  "whitespace is required between attributes")
          end
          attr_pos = @s.pos
          aname = parse_qname("attribute name")
          duplicate = false
          if attrs.nil?
            if first_name.nil?
              first_name = aname
            else
              duplicate = (aname == first_name)
              if duplicate && !@skip_dup
                fail!(:duplicate_attribute,
                      "Attribute #{aname} redefined", pos: attr_pos)
              end
              attrs = [Attr.new(first_name, first_value, false)]
            end
          else
            duplicate = attrs.any? { |a| a.name == aname }
            if duplicate && !@skip_dup
              fail!(:duplicate_attribute,
                    "Attribute #{aname} redefined", pos: attr_pos)
            end
          end
          skip_s
          expect_literal("=", :attribute,
                         "expected '=' after attribute name")
          skip_s
          need_value = xmlns_attr?(aname)
          value = parse_att_value(type: @wf.att_type(name, aname),
                                  need_value: need_value)
          if attrs.nil?
            first_value = value
          elsif !duplicate
            attrs << Attr.new(aname, value, false)
          end
        end

        pushed = false
        if @check_ns
          pushed = if attrs
                     process_tag_namespaces_multi?(name, attrs)
                   else
                     process_tag_namespaces_simple?(
                       name, first_name, first_value
                     )
                   end
        end
        if self_closing
          @ns_stack.pop if pushed
          return
        end
        parse_content_until_end(name)
        @ns_stack.pop if pushed
      end

      def parse_content_until_end(name)
        loop do
          fail!(:element, "unexpected end of document: expected </#{name}>") if
            @s.eos?
          if starts_with?("</")
            parse_end_tag(name)
            return
          elsif starts_with?("<!--")
            parse_comment
          elsif starts_with?("<![CDATA[")
            parse_cdata
          elsif starts_with?("<?")
            parse_pi
          elsif starts_with?("<")
            parse_element
          else
            parse_chardata
          end
        end
      end

      def parse_end_tag(expected)
        expect_literal("</", :element, "malformed end tag")
        ename = parse_qname("end tag name")
        skip_s
        expect_literal(">", :element, "expected '>' closing end tag")
        return ename if ename == expected

        fail!(
          :element,
          "Opening and ending tag mismatch: expected </#{expected}>, " \
          "got </#{ename}> (tag mismatch)",
        )
      end

      def parse_chardata
        loop do
          @s.skip(@re_text_chunk)
          break unless @src.getbyte(@s.pos) == 93 # "]"

          pos = @s.pos
          if @src.getbyte(pos + 1) == 93 && @src.getbyte(pos + 2) == 62
            fail!(:chardata, "']]>' is not allowed in character data",
                  pos: pos)
          end
          @s.pos += 1
        end
        parse_content_reference if @s.match?(@r[:amp])
      end

      # -- attribute values -----------------------------------------------

      def parse_att_value(type: nil, need_value: false)
        qbyte = @src.getbyte(@s.pos)
        unless [34, 39].include?(qbyte)
          fail!(:attribute, "attribute value must be quoted")
        end
        @s.pos += 1
        chunk_re = qbyte == 34 ? @re_attval_dq : @re_attval_sq
        value = nil
        loop do
          if (len = @s.skip(chunk_re)) && need_value
            chunk = normalize_att_literal(@src.byteslice(@s.pos - len, len))
            if value
              value << chunk
            else
              value = chunk
            end
          end
          b = @src.getbyte(@s.pos)
          if b == qbyte
            @s.pos += 1
            break
          elsif b == 60
            fail!(:no_lt_in_attr, "attribute value must not contain '<'")
          elsif b == 38
            start_pos = @s.pos
            @s.pos += 1
            if @src.getbyte(@s.pos) == 35
              @s.pos += 1
              cp = parse_char_ref_body
              if need_value
                value ||= String.new(encoding: Encoding::UTF_8)
                value << cp.chr(Encoding::UTF_8)
              end
              record_restricted_rewrite(start_pos, cp)
            else
              value ||= String.new(encoding: Encoding::UTF_8) if need_value
              expand_content_entity_ref_in_att!(value)
            end
          elsif b.nil?
            fail!(:attribute, "unterminated attribute value")
          else
            fail!(:attribute, "malformed attribute value")
          end
        end
        return nil unless need_value

        value ||= ""
        normalize_att_type_value(value, type)
      end

      def normalize_att_literal(text)
        return text unless text.include?("\t") ||
          text.include?("\n") || text.include?("\r")

        text.tr("\t\n\r", "   ")
      end

      def normalize_att_type_value(value, type)
        return value if type.nil? || type == :cdata

        value.gsub(@r[:collapse_spaces], " ")
          .sub(@r[:leading_space], "").sub(@r[:trailing_space], "")
      end

      def expand_content_entity_ref_in_att!(value)
        start = @s.pos
        name = parse_entity_ref_name
        if BUILTIN_ENTITIES.key?(name)
          value << BUILTIN_ENTITIES[name] if value
          return
        end
        expand_entity_att!(value, name, @active_entities, start)
      end

      def expand_entity_att!(value, name, active, ref_pos)
        if active.include?(name)
          fail!(:entity_recursion,
                "recursive entity reference &#{name};", pos: ref_pos)
        end
        ent = @wf.general_entities[name]
        unless ent
          if @wf.entity_declared_enforced?
            fail!(:entity_declared,
                  "entity &#{name}; was not declared", pos: ref_pos)
          end
          return
        end
        if ent.external || ent.unparsed
          fail!(:no_external_entity_ref,
                "attribute value references external entity &#{name}; " \
                "(WFC: No External Entity References)", pos: ref_pos)
        end
        expand_att_replacement!(value, ent.value, active + [name], ref_pos)
      end

      def expand_att_replacement!(value, text, active, ref_pos)
        sub = StringScanner.new(text)
        until sub.eos?
          chunk = sub.scan(@r[:attr_text_chunk])
          value << normalize_att_literal(chunk) if value && chunk
          if sub.match?(@r[:lt])
            fail!(:no_lt_in_attr,
                  "the replacement text of an entity referenced in an " \
                  "attribute value must not contain '<'", pos: ref_pos)
          elsif sub.match?(@r[:amp])
            sub.pos += 1
            if sub.skip(@r[:hash])
              cp = parse_sub_char_ref!(sub, ref_pos)
              value << cp.chr(Encoding::UTF_8) if value
            else
              name = parse_sub_entity_name!(sub, ref_pos)
              if BUILTIN_ENTITIES.key?(name)
                value << BUILTIN_ENTITIES[name] if value
              else
                expand_entity_att!(value, name, active, ref_pos)
              end
            end
          elsif sub.eos?
            break
          else
            fail!(:attribute, "malformed entity replacement text", pos: ref_pos)
          end
        end
      end

      def parse_sub_char_ref!(sub, ref_pos)
        if sub.skip(@r[:hex_prefix])
          digits = sub.scan(@r[:hex_digits])
          unless digits
            fail!(:char_ref, "invalid hexadecimal character reference",
                  pos: ref_pos)
          end
          unless sub.skip(@r[:semicolon])
            fail!(:char_ref, "character reference must end with ';'",
                  pos: ref_pos)
          end
          cp = digits.to_i(16)
        else
          digits = sub.scan(@r[:digits])
          unless digits
            fail!(:char_ref, "invalid character reference",
                  pos: ref_pos)
          end
          unless sub.skip(@r[:semicolon])
            fail!(:char_ref, "character reference must end with ';'",
                  pos: ref_pos)
          end
          cp = digits.to_i
        end
        validate_char_ref!(cp, ref_pos)
        cp
      end

      def parse_sub_entity_name!(sub, ref_pos)
        token = sub.scan(@re_name_scan)
        if token.nil? || token.empty?
          fail!(:reference, "expected entity name in reference",
                pos: ref_pos)
        end
        unless @re_ncname.match?(token)
          fail!(:namespace_name,
                "invalid entity name #{token.inspect}: not an NCName",
                pos: ref_pos)
        end
        unless sub.skip(@r[:semicolon])
          fail!(:reference, "entity reference must end with ';'",
                pos: ref_pos)
        end
        token
      end

      def parse_entity_ref_name
        token = scan_name_token
        fail!(:reference, "expected entity name in reference") if
          token.nil? || token.empty?
        unless @re_ncname.match?(token)
          fail!(:namespace_name,
                "invalid entity name #{token.inspect}: not an NCName")
        end
        expect_literal(";", :reference,
                       "entity reference must end with ';' immediately")
        token
      end

      # -- content references ---------------------------------------------

      def parse_content_reference
        start_pos = @s.pos
        @s.pos += 1
        if @src.getbyte(@s.pos) == 35
          @s.pos += 1
          cp = parse_char_ref_body
          record_restricted_rewrite(start_pos, cp)
        else
          return if @s.skip(@r[:builtin_ref])

          name = parse_entity_ref_name
          return if BUILTIN_ENTITIES.key?(name)

          ent = @wf.general_entities[name]
          unless ent
            if @wf.entity_declared_enforced?
              fail!(:entity_declared,
                    "entity &#{name}; was not declared", pos: start_pos)
            end
            return
          end
          if ent.unparsed
            fail!(:parsed_entity,
                  "reference to unparsed entity &#{name};", pos: start_pos)
          end
          return if ent.external

          @wf.validate_entity_content(
            ent, active: @active_entities, ns_stack: @ns_stack,
                 check_ns: @check_ns, skip_dup: @skip_dup
          )
        end
      end

      def parse_char_ref_body
        if @s.skip(@r[:hex_prefix])
          digits = @s.scan(@r[:hex_digits])
          fail!(:char_ref, "invalid hexadecimal character reference") unless
            digits
          expect_literal(";", :char_ref,
                         "character reference must end with ';'")
          cp = digits.to_i(16)
        else
          digits = @s.scan(@r[:digits])
          fail!(:char_ref, "invalid character reference") unless digits
          expect_literal(";", :char_ref,
                         "character reference must end with ';'")
          cp = digits.to_i
        end
        validate_char_ref!(cp)
        cp
      end

      def validate_char_ref!(codepoint, pos = nil)
        return if legal_char_code?(codepoint)

        fail!(:char_ref,
              format("character reference U+%04X is not a legal XML character",
                     codepoint), pos: pos)
      end

      def legal_char_code?(codepoint)
        if @wf.version11
          codepoint.between?(1, 0x10FFFF) &&
            !codepoint.between?(0xD800, 0xDFFF) &&
            codepoint != 0xFFFE && codepoint != 0xFFFF
        else
          codepoint == 0x9 || codepoint == 0xA || codepoint == 0xD ||
            codepoint.between?(0x20, 0xD7FF) ||
            codepoint.between?(0xE000, 0xFFFD) ||
            codepoint.between?(0x10000, 0x10FFFF)
        end
      end

      def record_restricted_rewrite(start_pos, codepoint)
        return unless @mode == :document && @wf.version11
        return unless restricted_c0?(codepoint)

        @wf.record_rewrite(
          start_pos, @s.pos, codepoint.chr(Encoding::UTF_8)
        )
      end

      def restricted_c0?(codepoint)
        codepoint.between?(0x1, 0x8) || codepoint == 0xB ||
          codepoint == 0xC || codepoint.between?(0xE, 0x1F)
      end

      # -- namespaces -----------------------------------------------------

      def lookup_prefix(prefix)
        @ns_stack.reverse_each do |frame|
          return frame[prefix] if frame.key?(prefix)
        end
        nil
      end

      def xmlns_attr?(name)
        name == "xmlns" || name.start_with?("xmlns:")
      end

      def check_element_prefix(name)
        return unless name.include?(":")

        prefix, = name.split(":", 2)
        if prefix == "xmlns"
          fail!(:namespace_reserved,
                "elements must not have the xmlns prefix")
        end
        return if prefix == "xml"

        resolved = lookup_prefix(prefix)
        return unless resolved.nil? || resolved == :unbound

        fail!(:namespace_prefix,
              "namespace prefix #{prefix} for element #{name} is not defined")
      end

      def check_attribute_prefix(attr_name)
        return unless attr_name.include?(":")

        prefix, = attr_name.split(":", 2)
        return if ["xml", "xmlns"].include?(prefix)

        resolved = lookup_prefix(prefix)
        return unless resolved.nil? || resolved == :unbound

        fail!(:namespace_prefix,
              "namespace prefix #{prefix} for attribute #{attr_name} is " \
              "not defined")
      end

      def build_namespace_frame(attrs)
        frame = nil
        attrs.each do |attr|
          attr_name = attr.name
          if attr_name == "xmlns"
            frame ||= {}
            uri = attr.value
            if [XML_NS, XMLNS_NS].include?(uri)
              fail!(:namespace_reserved,
                    "the namespace #{uri.inspect} cannot be the default " \
                    "namespace")
            end
            frame[nil] = uri.empty? ? :unbound : uri
          elsif attr_name.start_with?("xmlns:")
            frame ||= {}
            prefix = attr_name.byteslice(6, attr_name.bytesize - 6)
            uri = attr.value
            if prefix == "xmlns"
              fail!(:namespace_reserved,
                    "the xmlns prefix cannot be declared")
            elsif prefix == "xml"
              if uri != XML_NS
                fail!(:namespace_reserved,
                      uri.empty? ? "the xml prefix cannot be unbound" : "the xml prefix must be bound to #{XML_NS}")
              end
            elsif uri == XML_NS
              fail!(:namespace_reserved,
                    "the XML namespace can only be bound to the xml prefix")
            elsif uri == XMLNS_NS
              fail!(:namespace_reserved,
                    "the xmlns namespace cannot be bound to a prefix")
            elsif uri.empty?
              if @wf.version11
                frame[prefix] = :unbound
              else
                fail!(:namespace_prefix,
                      "prefix #{prefix} cannot be undeclared in " \
                      "Namespaces in XML 1.0")
              end
            else
              frame[prefix] = uri
            end
          end
        end
        frame
      end

      def expand_attribute_pair(attr)
        name = attr.name
        return nil if xmlns_attr?(name)

        uri = nil
        colon = name.index(":")
        local = colon ? name[(colon + 1)..] : name
        if colon
          prefix = name[0, colon]
          if prefix == "xml"
            uri = XML_NS
          else
            resolved = lookup_prefix(prefix)
            if resolved.nil? || resolved == :unbound
              fail!(:namespace_prefix,
                    "namespace prefix #{prefix} for attribute #{name} is " \
                    "not defined")
            end
            uri = resolved
          end
        end
        uri ? [uri, local] : name
      end

      def process_tag_namespaces_multi?(name, attrs)
        defaults = @wf.att_defaults_for(name)
        if defaults && !defaults.empty?
          defaults.each do |attr_name, entry|
            next if attrs.any? { |a| a.name == attr_name }

            attrs << Attr.new(attr_name, entry, true)
          end
        end

        frame = build_namespace_frame(attrs)
        @ns_stack.push(frame) if frame
        check_element_prefix(name)

        expanded = nil
        first_key = nil
        first_attr_name = nil
        second_key = nil
        second_attr_name = nil
        attrs.each do |attr|
          key = expand_attribute_pair(attr)
          next unless key

          if first_key.nil?
            first_key = key
            first_attr_name = attr.name
          elsif second_key.nil?
            if !@skip_dup && key == first_key
              fail!(:namespace_duplicate,
                    "Attribute #{attr.name} has the same expanded name " \
                    "as #{first_attr_name}")
            end
            second_key = key
            second_attr_name = attr.name
          else
            expanded ||= {
              first_key => first_attr_name,
              second_key => second_attr_name,
            }
            if !@skip_dup && expanded.key?(key)
              fail!(:namespace_duplicate,
                    "Attribute #{attr.name} has the same expanded name as " \
                    "#{expanded[key]}")
            end
            expanded[key] = attr.name
          end
        end
        !frame.nil?
      end

      def process_tag_namespaces_simple?(name, attr_name, attr_value)
        defaults = @wf.att_defaults_for(name)
        if defaults && !defaults.empty?
          attrs = []
          attrs << Attr.new(attr_name, attr_value, false) if attr_name
          defaults.each do |an, entry|
            next if attr_name && an == attr_name

            attrs << Attr.new(an, entry, true)
          end
          return process_tag_namespaces_multi?(name, attrs)
        end
        if attr_name && xmlns_attr?(attr_name)
          return process_tag_namespaces_multi?(
            name, [Attr.new(attr_name, attr_value, false)]
          )
        end
        check_element_prefix(name)
        check_attribute_prefix(attr_name) if attr_name
        false
      end

      # -- DOCTYPE and internal subset ------------------------------------

      def parse_doctype
        @wf.doctype_seen = true
        expect_literal("<!DOCTYPE", :doctype, "malformed DOCTYPE declaration")
        require_s(:doctype, "whitespace expected after <!DOCTYPE")
        parse_qname("DOCTYPE name")
        skip_s
        if starts_with?("SYSTEM") || starts_with?("PUBLIC")
          @wf.has_external_subset = true
          parse_external_id
          skip_s
        end
        if @s.skip(@r[:lbracket])
          parse_int_subset
          expect_literal("]", :doctype,
                         "expected ']' closing the internal subset")
          skip_s
        end
        expect_literal(">", :doctype, "expected '>' closing DOCTYPE")
      end

      def parse_external_id
        if @s.skip(@r[:system_kw])
          require_s(:doctype, "whitespace expected after SYSTEM")
          parse_system_literal
        elsif @s.skip(@r[:public_kw])
          require_s(:doctype, "whitespace expected after PUBLIC")
          parse_pubid_literal
          require_s(:doctype,
                    "whitespace expected after public identifier")
          parse_system_literal
        else
          fail!(:doctype, "expected SYSTEM or PUBLIC external identifier")
        end
      end

      def parse_system_literal
        quote = @s.scan(@r[:quote])
        fail!(:doctype, "expected a system literal") unless quote
        value = @s.scan(quote == '"' ? @r[:not_dq] : @r[:not_sq])
        unless @src.getbyte(@s.pos) == quote.getbyte(0)
          fail!(:doctype, "unterminated system literal")
        end
        @s.pos += 1
        value
      end

      def parse_pubid_literal
        quote = @s.scan(@r[:quote])
        fail!(:doctype, "expected a public literal") unless quote
        value = @s.scan(quote == '"' ? @r[:not_dq] : @r[:not_sq])
        unless @src.getbyte(@s.pos) == quote.getbyte(0)
          fail!(:doctype, "unterminated public literal")
        end
        @s.pos += 1
        unless @r[:pubid].match?(value)
          fail!(:doctype, "invalid character in public identifier")
        end
        value
      end

      def parse_int_subset
        loop do
          skip_s
          return if @s.match?(@r[:rbracket])

          fail!(:doctype, "unterminated internal subset") if @s.eos?

          if starts_with?("<!--")
            parse_comment
          elsif starts_with?("<?")
            parse_pi
          elsif starts_with?("<!ELEMENT")
            parse_element_decl
          elsif starts_with?("<!ATTLIST")
            parse_attlist_decl
          elsif starts_with?("<!ENTITY")
            parse_entity_decl
          elsif starts_with?("<!NOTATION")
            parse_notation_decl
          elsif @s.match?(@r[:percent])
            parse_pe_reference_in_decl_sep
          else
            fail!(:dtd, "unexpected content in DTD internal subset")
          end
        end
      end

      def parse_pe_reference_in_decl_sep
        @wf.pe_refs_in_internal_subset = true
        start_pos = @s.pos
        expect_literal("%", :dtd_pe_ref, "expected '%'")
        name = parse_ncname("parameter entity name")
        unless @s.skip(@r[:semicolon])
          fail!(:dtd_pe_ref,
                "parameter entity reference must end with ';' immediately",
                pos: start_pos)
        end
        pe = @wf.parameter_entities[name]
        return unless pe && !pe.external && !pe.value.nil?

        Parser.new(@wf, pe.value, mode: :dtd_pe, skip_dup: @skip_dup)
          .parse_dtd_pe
      end

      def parse_element_decl
        expect_literal("<!ELEMENT", :element_decl,
                       "malformed element declaration")
        require_s(:element_decl,
                  "whitespace expected after <!ELEMENT")
        parse_qname("element type name")
        require_s(:element_decl,
                  "whitespace expected before content specification")
        parse_contentspec
        skip_s
        expect_literal(">", :element_decl,
                       "expected '>' closing element declaration")
      end

      def parse_contentspec
        if @s.skip(@r[:empty_kw]) || @s.skip(@r[:any_kw])
          return
        end

        unless @s.match?(@r[:lparen])
          fail!(:element_decl, "invalid content specification")
        end

        # Mixed or children: both start with '('.
        saved_pos = @s.pos
        @s.pos += 1
        skip_s
        if starts_with?("#PCDATA")
          @s.pos += "#PCDATA".bytesize
          parse_mixed_rest
        else
          @s.pos = saved_pos
          parse_children_content
        end
      end

      def parse_mixed_rest
        saw_names = false
        loop do
          skip_s
          if @s.skip(@r[:rparen])
            break
          elsif @s.skip(@r[:bar])
            skip_s
            parse_qname("element type name in mixed content")
            saw_names = true
          else
            fail!(:element_decl, "malformed mixed content declaration")
          end
        end
        if saw_names
          unless @s.skip(@r[:star])
            fail!(:element_decl,
                  "mixed content with element names must end with ')*'")
          end
        else
          @s.skip(@r[:star])
        end
      end

      def parse_children_content
        parse_content_particle
      end

      def parse_content_particle
        if @s.skip(@r[:lparen])
          skip_s
          parse_content_particle
          skip_s
          sep = nil
          loop do
            if @s.skip(@r[:bar])
              if sep && sep != :choice
                fail!(:element_decl,
                      "cannot mix ',' and '|' in the same content model")
              end
              sep = :choice
              skip_s
              parse_content_particle
              skip_s
            elsif @s.skip(@r[:comma])
              if sep && sep != :seq
                fail!(:element_decl,
                      "cannot mix ',' and '|' in the same content model")
              end
              sep = :seq
              skip_s
              parse_content_particle
              skip_s
            else
              break
            end
          end
          expect_literal(")", :element_decl,
                         "expected ')' closing content model")
        else
          parse_qname("element type name in content model")
        end
        @s.skip(@r[:occurrence])
      end

      def parse_attlist_decl
        expect_literal("<!ATTLIST", :attlist_decl,
                       "malformed attribute-list declaration")
        require_s(:attlist_decl,
                  "whitespace expected after <!ATTLIST")
        elem = parse_qname("element type name")
        types = (@wf.att_types[elem] ||= {})
        defaults = (@wf.att_defaults[elem] ||= {})
        loop do
          had_s = !skip_s.nil?
          break if @s.match?(@r[:gt])

          unless had_s
            fail!(:attlist_decl,
                  "whitespace expected before attribute definition")
          end
          attr = parse_qname("attribute name")
          require_s(:attlist_decl,
                    "whitespace expected after attribute name")
          type = parse_att_type
          require_s(:attlist_decl,
                    "whitespace expected after attribute type")
          default = parse_default_decl(type)
          types[attr] = type
          if VALUE_DEFAULT_KINDS.include?(default[:kind])
            defaults[attr] = default[:value]
            if type == :id
              fail!(:attlist_decl,
                    "ID attribute #{attr} must have #IMPLIED or #REQUIRED " \
                    "default")
            end
          end
        end
        expect_literal(">", :attlist_decl,
                       "expected '>' closing attribute-list declaration")
      end

      def parse_att_type
        token = @s.scan(@r[:tokenized_type])
        if token
          case token
          when "CDATA" then return :cdata
          when "ID" then return :id
          when "IDREF" then return :idref
          when "IDREFS" then return :idrefs
          when "ENTITY" then return :entity
          when "ENTITIES" then return :entities
          when "NMTOKEN" then return :nmtoken
          when "NMTOKENS" then return :nmtokens
          when "NOTATION"
            require_s(:attlist_decl, "whitespace expected after NOTATION")
            expect_literal("(", :attlist_decl,
                           "expected '(' after NOTATION")
            skip_s
            parse_ncname("notation name")
            loop do
              skip_s
              break unless @s.skip(@r[:bar])

              skip_s
              parse_ncname("notation name")
            end
            skip_s
            expect_literal(")", :attlist_decl,
                           "expected ')' closing NOTATION type")
            return :notation
          end
        end
        unless @s.match?(@r[:lparen])
          fail!(:attlist_decl, "invalid attribute type")
        end

        @s.pos += 1
        skip_s
        parse_nmtoken
        loop do
          skip_s
          break unless @s.skip(@r[:bar])

          skip_s
          parse_nmtoken
        end
        skip_s
        expect_literal(")", :attlist_decl,
                       "expected ')' closing enumeration")
        :enumeration
      end

      def parse_nmtoken
        token = @s.scan(@re_nmtoken_scan)
        fail!(:attlist_decl, "expected an Nmtoken") if token.nil? || token.empty?
        token
      end

      def parse_default_decl(type)
        if @s.skip(@r[:required_kw])
          { kind: :required }
        elsif @s.skip(@r[:implied_kw])
          { kind: :implied }
        else
          fixed = !@s.skip(@r[:fixed_kw]).nil?
          require_s(:attlist_decl, "whitespace expected after #FIXED") if fixed
          value = parse_att_value(type: type, need_value: true)
          { kind: fixed ? :fixed : :default, value: value }
        end
      end

      def parse_entity_decl
        expect_literal("<!ENTITY", :entity_decl,
                       "malformed entity declaration")
        require_s(:entity_decl, "whitespace expected after <!ENTITY")
        parameter = !@s.skip(@r[:percent]).nil?
        if parameter
          require_s(:entity_decl,
                    "whitespace expected after '%' in parameter entity " \
                    "declaration")
        end
        name = parse_ncname(parameter ? "parameter entity name" : "entity name")
        require_s(:entity_decl,
                  "whitespace expected after entity name")
        seq = @wf.next_seq!
        if @s.match?(@r[:quote])
          value = parse_entity_value
          ent = Entity.new(name, parameter ? :parameter : :general,
                           false, false, value, seq, nil)
        else
          parse_external_id
          unparsed = false
          notation = nil
          had_s = !skip_s.nil?
          if !parameter && had_s && @s.skip(@r[:ndata_kw])
            require_s(:entity_decl, "whitespace expected after NDATA")
            notation = parse_ncname("notation name")
            unparsed = true
          end
          ent = Entity.new(name, parameter ? :parameter : :general,
                           true, unparsed, nil, seq, notation)
        end
        skip_s
        expect_literal(">", :entity_decl,
                       "expected '>' closing entity declaration")
        table = parameter ? @wf.parameter_entities : @wf.general_entities
        table[name] = ent unless table.key?(name)
      end

      def parse_entity_value
        quote = @s.scan(@r[:quote])
        fail!(:entity_decl, "expected entity value") unless quote
        chunk_re = quote == '"' ? @re_eval_dq : @re_eval_sq
        value = String.new(encoding: Encoding::UTF_8)
        loop do
          chunk = @s.scan(chunk_re)
          value << chunk if chunk
          if @src.getbyte(@s.pos) == quote.getbyte(0)
            @s.pos += 1
            break
          elsif @s.match?(@r[:amp])
            start_pos = @s.pos
            @s.pos += 1
            if @s.skip(@r[:hash])
              cp = parse_char_ref_body
              value << cp.chr(Encoding::UTF_8)
              record_restricted_rewrite(start_pos, cp)
            else
              name = parse_entity_ref_name
              value << "&#{name};"
            end
          elsif @s.match?(@r[:percent])
            pre_pos = @s.pos
            @s.pos += 1
            token = scan_name_token
            unless token && @re_ncname.match?(token)
              fail!(:dtd_pe_ref,
                    "malformed parameter entity reference in entity value",
                    pos: pre_pos)
            end
            unless @s.skip(@r[:semicolon])
              fail!(:dtd_pe_ref,
                    "parameter entity reference must end with ';'",
                    pos: pre_pos)
            end
            fail!(:dtd_pe_ref,
                  "parameter entity references must not occur within " \
                  "markup declarations in the internal DTD subset",
                  pos: pre_pos)
          elsif @s.eos?
            fail!(:entity_decl, "unterminated entity value")
          else
            fail!(:entity_decl, "malformed entity value")
          end
        end
        value
      end

      def parse_notation_decl
        expect_literal("<!NOTATION", :notation_decl,
                       "malformed notation declaration")
        require_s(:notation_decl,
                  "whitespace expected after <!NOTATION")
        name = parse_ncname("notation name")
        require_s(:notation_decl, "whitespace expected after notation name")
        if @s.skip(@r[:system_kw])
          require_s(:notation_decl, "whitespace expected after SYSTEM")
          parse_system_literal
        elsif @s.skip(@r[:public_kw])
          require_s(:notation_decl, "whitespace expected after PUBLIC")
          parse_pubid_literal
          if !skip_s.nil? && @s.match?(@r[:quote])
            parse_system_literal
          end
        else
          fail!(:notation_decl,
                "expected SYSTEM or PUBLIC in notation declaration")
        end
        skip_s
        expect_literal(">", :notation_decl,
                       "expected '>' closing notation declaration")
        @wf.notations[name] = true
      end
    end
  end
end
