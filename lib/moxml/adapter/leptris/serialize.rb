# frozen_string_literal: true

module Moxml
  module Adapter
    class Leptris
      # Wire-format knowledge: the C serializer entry, the
      # canonicalization pass (apostrophes stay literal, optional
      # empty-element expansion), and the literal-region scanner that
      # keeps both from touching CDATA/comment/PI content.
      module Serialize
        # moxml canonical serialization: apostrophes stay literal
        # (only & < > " are escaped) and empty elements expand when the
        # caller asked for it — matching the other adapters' contract.
        # Runs segment-aware: CDATA content is literal and must not be
        # touched.
        # Regions whose content is literal and must never be rewritten.
        # Scanned positionally (String#index), not with a regex: the
        # scan is linear in the input length, so pathological document
        # content cannot blow up the serializer.
        LITERAL_REGIONS = {
          "<!--" => "-->",
          "<![CDATA[" => "]]>",
          "<?" => "?>",
        }.freeze

        # Native expand_empty support probes (libleptris 1.9.95 #882
        # added the ext field; the document entry honors it on
        # supported builds). Probed once at load against a tiny
        # parsed document so an older struct or engine falls back to
        # the Ruby normalizer instead of emitting <a/>. The
        # element-unit probe checks the element ext entry's
        # indent_unit + expand_empty combination, which the existing
        # binding unit path (a copy through the document serializer)
        # does not expose.
        def self.probe_document_expand_empty(native_fast:)
          return false unless
            ::Leptris::XML::FFI::SerializeExtStruct.members
              .include?(:expand_empty)

          probe = ::Leptris::XML::Document.parse("<r><a/></r>")
          begin
            output = if native_fast
                       return false unless defined?(::Leptris::XML::NATIVE_FAST) &&
                         ::Leptris::XML::Native.respond_to?(
                           :fast_document_xml_ext,
                         )

                       ::Leptris::XML::Native.fast_document_xml_ext(
                         probe.c_ptr.address, 0, false, nil, false, nil,
                         true, -1, false
                       )
                     else
                       opts, = ::Leptris::XML::Serialization.build_options(
                         indent: 0, no_decl: true, encoding: nil,
                       )
                       ext = ::Leptris::XML::FFI::SerializeExtStruct.new
                       ext[:expand_empty] = 1
                       ext[:html_method] = -1
                       ::Leptris::XML::FFI.read_owned_string(
                         ::Leptris::XML::FFI
                           .leptris_document_serialize_ext_sized(
                             probe.c_ptr, opts.pointer, ext.pointer, ext.size
                           ),
                       )
                     end
            output == "<r><a></a></r>"
          ensure
            begin
              probe.free if probe.respond_to?(:free)
            rescue StandardError
              nil
            end
          end
        rescue StandardError
          false
        end

        def self.probe_element_unit_expand_empty
          return false unless
            ::Leptris::XML::FFI::SerializeExtStruct.members
              .include?(:expand_empty)

          probe = ::Leptris::XML::Document.parse("<r><a/></r>")
          begin
            opts, = ::Leptris::XML::Serialization.build_options(
              indent: 1, no_decl: true, encoding: nil,
            )
            ext = ::Leptris::XML::FFI::SerializeExtStruct.new
            ext[:indent_text] = 0
            ext[:indent_unit] = ::FFI::MemoryPointer.from_string("  ")
            ext[:expand_empty] = 1
            output = ::Leptris::XML::FFI.read_owned_string(
              ::Leptris::XML::FFI.leptris_element_serialize_ext_sized(
                probe.root.c_ptr, opts.pointer, ext.pointer, ext.size
              ),
            )
            output == "<r>\n  <a></a>\n</r>"
          ensure
            begin
              probe.free if probe.respond_to?(:free)
            rescue StandardError
              nil
            end
          end
        rescue StandardError
          false
        end

        DOCUMENT_EXPAND_EMPTY = probe_document_expand_empty(native_fast: false)
        DOCUMENT_EXPAND_EMPTY_NATIVE_FAST =
          DOCUMENT_EXPAND_EMPTY && probe_document_expand_empty(native_fast: true)
        ELEMENT_UNIT_EXPAND_EMPTY = probe_element_unit_expand_empty
        private_class_method :probe_document_expand_empty,
                             :probe_element_unit_expand_empty

        # Options for the legacy normalizer when a native expansion
        # falls back (non-ASCII markup: the Ruby QName pattern is
        # ASCII-only).
        NORMALIZE_EXPAND_OPTIONS = { expand_empty: true }.freeze

        # All quantifiers are possessive and the bare-part class
        # excludes "/" and ">": the possessive groups can never consume
        # the closing delimiter, so no backtracking is possible and the
        # match is linear even on malformed tags.
        EMPTY_ELEMENT_RE = %r{<([A-Za-z_][\w.:-]*+)((?:"[^"]*+"|'[^']*+'|[^<>"'/]++)*+)/>}

        # Serialize an element without going through the binding's
        # shared DEFAULT_OPTIONS struct (a process-wide object that
        # non-main Ractors cannot read). Options are built per call
        # (or per Ractor-local scratch); the FFI entry points are the
        # same ones the binding uses.
        def safe_element_to_xml(node, kwargs)
          c_ptr = node.c_ptr
          indent = kwargs.fetch(:indent, 0).to_i
          no_decl = kwargs.fetch(:no_decl, false)
          encoding = kwargs[:encoding]

          if kwargs[:indent_text].is_a?(String)
            if kwargs[:expand_empty] && ELEMENT_UNIT_EXPAND_EMPTY
              opts, _encoding_anchor =
                ::Leptris::XML::Serialization.build_options(
                  indent: indent, no_decl: true, encoding: nil,
                )
              ext = ::Leptris::XML::FFI::SerializeExtStruct.new
              unit = if indent.positive?
                       kwargs[:indent_text].to_s * indent
                     else
                       kwargs[:indent_text].to_s
                     end
              unit_anchor = ::FFI::MemoryPointer.from_string(unit)
              ext[:indent_text] = 0
              ext[:indent_unit] = unit_anchor
              ext[:expand_empty] = 1
              str_ptr =
                ::Leptris::XML::FFI.leptris_element_serialize_ext_sized(
                  c_ptr, opts.pointer, ext.pointer, ext.size
                )
              output = ::Leptris::XML::FFI.read_owned_string(str_ptr)
              return output if output.ascii_only?

              # Non-ASCII markup: reproduce the legacy unit serializer
              # + Ruby normalizer byte-for-byte (its QName pattern is
              # ASCII-only).
              legacy = ::Leptris::XML::Serialization.to_xml_element_unit(
                node, kwargs[:indent_text], indent: indent
              )
              return normalize_serialization(legacy, NORMALIZE_EXPAND_OPTIONS)
            end
            return ::Leptris::XML::Serialization.to_xml_element_unit(
              node, kwargs[:indent_text], indent: indent
            )
          end

          if kwargs[:expand_empty]
            opts, _encoding_anchor = ::Leptris::XML::Serialization.build_options(
              indent: 0, no_decl: false, encoding: nil,
            )
            ext = ::Leptris::XML::FFI::SerializeExtStruct.new
            ext[:indent_text] = 0
            ext[:indent_unit] = nil
            ext[:expand_empty] = 1
            str_ptr =
              ::Leptris::XML::FFI.leptris_element_serialize_ext_sized(
                c_ptr, opts.pointer, ext.pointer, ext.size
              )
            return ::Leptris::XML::FFI.read_owned_string(str_ptr)
          end

          if defined?(::Leptris::XML::NATIVE_FAST)
            return ::Leptris::XML::Native.fast_element_xml(
              c_ptr.address, indent, !no_decl, encoding
            )
          end

          opts, _encoding_anchor = ::Leptris::XML::Serialization.build_options(
            indent: indent, no_decl: no_decl, encoding: encoding,
          )
          ::Leptris::XML::FFI.serialize_into_string(
            ::Leptris::XML::Serialization.element_serialize_into,
            c_ptr, opts.pointer
          )
        end

        def safe_document_to_xml(doc, kwargs)
          c_ptr = doc.c_ptr
          indent = kwargs.fetch(:indent, 0).to_i
          no_decl = kwargs.fetch(:no_decl, false)
          encoding = kwargs[:encoding]
          indent_text = kwargs[:indent_text]
          expand_empty = kwargs[:expand_empty] == true &&
            DOCUMENT_EXPAND_EMPTY

          if indent_text.is_a?(String)
            opts, _encoding_anchor =
              ::Leptris::XML::Serialization.build_options(
                indent: indent, no_decl: no_decl, encoding: encoding,
              )
            ext = ::Leptris::XML::FFI::SerializeExtStruct.new
            unit = indent.positive? ? indent_text.to_s * indent : indent_text.to_s
            unit_anchor = ::FFI::MemoryPointer.from_string(unit)
            ext[:indent_unit] = unit_anchor
            ext[:expand_empty] = 1 if expand_empty
            ext[:html_method] = -1
            str_ptr =
              ::Leptris::XML::FFI.leptris_document_serialize_ext_sized(
                c_ptr, opts.pointer, ext.pointer, ext.size
              )
            output = ::Leptris::XML::FFI.read_owned_string(str_ptr)
            return output unless expand_empty && !output.ascii_only?

            # Non-ASCII markup: keep the legacy unexpanded output
            # byte-identical through the Ruby normalizer.
            ext[:expand_empty] = 0
            legacy = ::Leptris::XML::FFI.read_owned_string(
              ::Leptris::XML::FFI.leptris_document_serialize_ext_sized(
                c_ptr, opts.pointer, ext.pointer, ext.size
              ),
            )
            return normalize_serialization(legacy, NORMALIZE_EXPAND_OPTIONS)
          end

          if expand_empty
            if defined?(::Leptris::XML::NATIVE_FAST) &&
                DOCUMENT_EXPAND_EMPTY_NATIVE_FAST
              output = ::Leptris::XML::Native.fast_document_xml_ext(
                c_ptr.address, indent, !no_decl, encoding,
                false, nil, true, -1, false
              )
              return output if output.ascii_only?

              legacy = legacy_document_xml(c_ptr, indent, no_decl, encoding)
              return normalize_serialization(legacy, NORMALIZE_EXPAND_OPTIONS)
            end

            opts, _encoding_anchor =
              ::Leptris::XML::Serialization.build_options(
                indent: indent, no_decl: no_decl, encoding: encoding,
              )
            ext = ::Leptris::XML::FFI::SerializeExtStruct.new
            ext[:expand_empty] = 1
            ext[:html_method] = -1
            str_ptr =
              ::Leptris::XML::FFI.leptris_document_serialize_ext_sized(
                c_ptr, opts.pointer, ext.pointer, ext.size
              )
            output = ::Leptris::XML::FFI.read_owned_string(str_ptr)
            return output if output.ascii_only?

            ext[:expand_empty] = 0
            legacy = ::Leptris::XML::FFI.read_owned_string(
              ::Leptris::XML::FFI.leptris_document_serialize_ext_sized(
                c_ptr, opts.pointer, ext.pointer, ext.size
              ),
            )
            return normalize_serialization(legacy, NORMALIZE_EXPAND_OPTIONS)
          end

          legacy_document_xml(c_ptr, indent, no_decl, encoding)
        end

        # Unexpanded document serialization — the pre-native-expand
        # face, kept for the non-ASCII fallback and expand_empty: false.
        def legacy_document_xml(c_ptr, indent, no_decl, encoding)
          if defined?(::Leptris::XML::NATIVE_FAST)
            return ::Leptris::XML::Native.fast_document_xml(
              c_ptr.address, indent, !no_decl, encoding
            )
          end

          opts, _encoding_anchor = ::Leptris::XML::Serialization.build_options(
            indent: indent, no_decl: no_decl, encoding: encoding,
          )
          ext = ::Leptris::XML::FFI::SerializeExtStruct.new
          ext[:html_method] = -1
          str_ptr =
            ::Leptris::XML::FFI.leptris_document_serialize_ext_sized(
              c_ptr, opts.pointer, ext.pointer, ext.size
            )
          ::Leptris::XML::FFI.read_owned_string(str_ptr)
        end

        def serialize(node, options = {})
          node = to_binding(node) if NATIVE_READ_LAYER
          # Entity restoration belongs to the wrapper layer
          # (Node#to_xml runs adapter.restore_entities for every
          # adapter); doing it here scanned the output a second time.
          xml = if native_expand?(node, options)
                  raw_serialize(node, options, native_expand: true)
                else
                  normalize_serialization(raw_serialize(node, options), options)
                end
          # The binding's FFI strings come back binary-tagged; the
          # engine encoded the bytes per this option, so tag them.
          # Dup first: plain-text serialization may return the node's
          # cached content string itself, which must not be retagged.
          xml = xml.dup.force_encoding(options[:encoding]) if options[:encoding]
          xml
        end

        # The binding's element face with all-default options — the
        # frozen splat keeps the hot argless path allocation-free.
        # Native expand-empty (engine #882, libleptris 1.9.95,
        # bindings 1.9.144): empty elements emit <a></a> through a
        # C-side ext entry — the Ruby full-output regex rewrite and
        # its "/>" probe scan drop out of the element path. Documents
        # use the same ext field through safe_document_to_xml when
        # the load-time probe finds the engine honors it; a document
        # with a DOCTYPE or an unsupported unit face keeps the Ruby
        # normalizer because it rewrites that form too.
        ELEMENT_DEFAULT_KWARGS = { indent: 0, no_decl: true, encoding: nil }.freeze
        ELEMENT_EXPAND_KWARGS =
          { indent: 0, no_decl: true, encoding: nil, expand_empty: true }.freeze

        def native_expand?(node, options)
          return false unless options[:expand_empty]

          if node.is_a?(::Leptris::XML::Document)
            document_native_expand?(node, options)
          elsif options[:indent_text].is_a?(String)
            ELEMENT_UNIT_EXPAND_EMPTY
          else
            true
          end
        end

        # Documents are claimed natively only when every output part
        # reaches the engine's expander: no DOCTYPE (the Ruby
        # normalizer also rewrites `<.../>` text inside its markup),
        # and a native path for the requested indent-unit face.
        def document_native_expand?(doc, options)
          return false unless DOCUMENT_EXPAND_EMPTY
          if options[:indent_text].is_a?(String) &&
              !ELEMENT_UNIT_EXPAND_EMPTY
            return false
          end

          return false if attachments.get(doc, :doctype)
          return false if doc.respond_to?(:doctype) && doc.doctype

          true
        end

        def raw_serialize(node, options, native_expand: false)
          # CDATA must precede Text in this chain: CDATA < Text in the
          # binding, so a Text branch first would swallow CDATA nodes.
          case node
          when CustomizedLeptris::Declaration, CustomizedLeptris::Doctype,
               CustomizedLeptris::EntityReference
            return node.to_xml
          when ::Leptris::XML::CDATA
            return XmlEmitter.cdata(node.content)
          when ::Leptris::XML::Comment
            return "<!--#{node.content}-->"
          when ::Leptris::XML::ProcessingInstruction
            content = node.content.to_s
            return content.empty? ? "<?#{node.target}?>" : "<?#{node.target} #{content}?>"
          when ::Leptris::XML::Text, CustomizedLeptris::TextSegment
            return XmlEmitter.escape_text(node.content.to_s)
          when ::Leptris::XML::Document
            return serialize_document(node, options,
                                      native_expand: native_expand)
          end

          # Element serialization never emits a declaration — the C
          # element serializer ignores the flag (verified
          # byte-identical); skipping the declaration fetch avoids a
          # document attachment walk per element serialize. Likewise
          # an unset encoding serializes UTF-8 — byte-identical to an
          # explicit "UTF-8" — and the binding then reuses its shared
          # DEFAULT_OPTIONS instead of rebuilding an options struct
          # per call; the wrapper force-tags the string either way.
          indent = options.fetch(:indent, 0)
          encoding = options[:encoding] == "UTF-8" ? nil : options[:encoding]
          element_expand = native_expand?(node, options)
          # Element output always ends with the close tag (the stray
          # trailing newline on a non-ASCII last text child was fixed
          # engine side in 1.9.42).
          kwargs = { indent: indent, no_decl: true, encoding: encoding }
          kwargs[:expand_empty] = true if element_expand
          if INDENT_UNIT_SUPPORTED && options[:indent_text].is_a?(String)
            kwargs[:indent_text] = options[:indent_text]
          end
          safe_element_to_xml(node, kwargs)
        end

        # Expand-empty for the shapes the engine does not handle
        # natively (DOCTYPE-bearing documents and unsupported
        # binding/indent-unit combinations; non-ASCII markup keeps its
        # legacy output through this pass). The libxml2-layout
        # serializer keeps attribute apostrophes literal, and the
        # bare-& / raw-< emission bugs are fixed below the binding
        # floor (1.9.60, 1.9.80) — the consistency round-trips and the
        # parse-under-pressure spec fail loudly on any regression.
        def normalize_serialization(xml, options)
          needs_expand = options[:expand_empty] && xml.include?("/>")
          return xml unless needs_expand

          out = +""
          pos = 0
          while pos < xml.length
            opener_at, terminator = next_literal_region(xml, pos)
            if opener_at.nil?
              out << normalize_markup(xml[pos..])
              break
            end

            out << normalize_markup(xml[pos...opener_at])
            search_from = opener_at + opener_at_offset(terminator)
            close = xml.index(terminator, search_from)
            close_end = close.nil? ? xml.length : close + terminator.length
            out << xml[opener_at...close_end]
            pos = close_end
          end
          out
        end

        # Nearest literal region at/after from: [position, terminator].
        def next_literal_region(xml, from)
          best = nil
          best_terminator = nil
          LITERAL_REGIONS.each do |opener, terminator|
            idx = xml.index(opener, from)
            next if idx.nil?

            if best.nil? || idx < best
              best = idx
              best_terminator = terminator
            end
          end
          best.nil? ? nil : [best, best_terminator]
        end

        # Search for a terminator past its opener's overlap-safe offset
        # ("-->" cannot start inside "<!--").
        def opener_at_offset(terminator)
          terminator == "-->" ? 4 : 0
        end

        # Expand empty elements outside literal regions: this never sees
        # CDATA/comment/PI content, where markup is literal data.
        def normalize_markup(markup)
          markup.gsub(Moxml::RactorLocal.regexp(EMPTY_ELEMENT_RE)) do
            "<#{Regexp.last_match(1)}#{Regexp.last_match(2)}></#{Regexp.last_match(1)}>"
          end
        end
      end
    end
  end
end
