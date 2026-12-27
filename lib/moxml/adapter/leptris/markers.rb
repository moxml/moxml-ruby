# frozen_string_literal: true

module Moxml
  module Adapter
    class Leptris
      module Markers
        # Marker presence is a document-level fact: parse records it,
        # the ER builder path flips it, and the split/restore scans
        # consult it. Customized natives only exist as split products
        # of marker-bearing text, so they always report true.
        # doc is the binding document when the wrapper could resolve
        # it through its parent chain; the C climb is the fallback.
        def entity_bearing?(native, doc = nil)
          if NATIVE_READ_LAYER && native.is_a?(::Leptris::XML::NativeNode)
            doc ||= doc_for(native)
            return false if doc.nil?

            return attachments.get(doc, :entity_markers) != false
          end

          case native
          when CustomizedLeptris::Declaration, CustomizedLeptris::Doctype,
             CustomizedLeptris::EntityReference, CustomizedLeptris::TextSegment
            true
          else
            # Parentless elements come only from Iterparse —
            # engine parsed, outside the marker pipeline: never
            # bearing.
            doc = native.document
            doc.nil? ? false : attachments.get(doc, :entity_markers) != false
          end
        end

        # One pass over marker-bearing text: a verified marker, a bare
        # marker (data), a run of other characters, or a single marker
        # character — every character of the content is consumed.
        SPLIT_RE = /\u{FFFC}\u{FEFF}(#{Entity::TAG_PATTERN})(#{Entity::NAME_PATTERN});|\u{FFFC}\u{FEFF}|[^\u{FFFC}\u{FEFF}]+|[\u{FFFC}\u{FEFF}]/

        # Expand marker-bearing text nodes into the child sequence the
        # moxml contract exposes: text, EntityReference, text, ... A
        # marker this process did not mint (its tag does not verify for
        # the document's key) is data and stays in the text flow, marker
        # included (GHSA-rxc2-66gj-vrmx).
        def split_entity_markers(natives, parent)
          key = native_entity_marker_key(parent)
          result = []
          natives.each do |child|
            # FFI Text#content returns a fresh unfrozen BINARY string:
            # retag in place (dup would be a throwaway allocation), but
            # before include? — BINARY.include? with the UTF-8 marker raises
            if child.is_a?(::Leptris::XML::Text) && !child.is_a?(::Leptris::XML::CDATA)
              content = child.content
              content.force_encoding("UTF-8")
            end
            if content&.include?(Entity::MARKER)
              buffer = +""
              content.scan(Moxml::RactorLocal.regexp(SPLIT_RE)) do
                tag = Regexp.last_match(1)
                name = Regexp.last_match(2)
                if name && Entity.tag_match?(name, tag, key)
                  result << CustomizedLeptris::TextSegment.new(buffer, parent) unless buffer.empty?
                  buffer = +""
                  # The parent link lets remove() find the marker text
                  # the reference was split from (#835).
                  reference = CustomizedLeptris::EntityReference.new(name)
                  reference.parent = parent
                  result << reference
                else
                  buffer << Regexp.last_match(0)
                end
              end
              result << CustomizedLeptris::TextSegment.new(buffer, parent) unless buffer.empty?
            else
              result << child
            end
          end
          result
        end

        # The marker keys accepted by the document of +node+ (#835): a
        # native node climbs to its binding document, a binding node
        # answers its own. nil when the document carries none — Entity
        # falls back to the process key.
        def native_entity_marker_key(node)
          doc = if node.is_a?(AddressNode) ||
              (NATIVE_READ_LAYER && node.is_a?(::Leptris::XML::NativeNode))
                  doc_for(node)
                elsif node.is_a?(::Leptris::XML::Node)
                  node.document
                end
          doc && entity_marker_key(doc)
        end
      end
    end
  end
end
