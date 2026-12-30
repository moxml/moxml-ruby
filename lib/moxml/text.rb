# frozen_string_literal: true

module Moxml
  module Text
    include Node

    def content
      # Engines allocate a fresh String per read (Nokogiri
      # node.text); hydration walks re-read the same text wrappers —
      # this read was the single largest string allocation site in
      # large-document metanorma compiles. Cleared by content=.
      @content ||= begin
        text = backing_content
        entity_bearing? ? adapter.restore_entities(text, entity_marker_key) : text
      end
    end

    # Returns raw content without entity marker restoration. The
    # document's markers are keyed to it (#835); the raw copy handed
    # to a consumer is re-keyed to the process key, so text placed in
    # another document through the builder faces — a built document
    # carries no key and accepts the process key — still restores
    # there. A marker that does not verify in this document is data
    # and stays as it is.
    def raw_content
      text = backing_content
      entity_bearing? ? Moxml::Entity.rekey_entities(text, entity_marker_key) : text
    end

    # The backing read, no marker handling; the native lanes override
    # it with the C face.
    def backing_content
      adapter.text_content(native)
    end

    def content=(text)
      @content = nil unless @content.nil?
      adapter.set_text_content(native, normalize_xml_value(text))
    end

    def to_s
      content
    end

    # Node#text's base returns "" for non-element nodes; a text
    # node's text IS its content (leptris's Reads layer already
    # answered content here — the wrapper contract now matches on
    # every adapter). Aliased, not delegated: text rides the
    # walk-hot read path (moxml#336) and pays one frame, not two.
    alias_method :text, :content

    # Nokogiri-compatible DOM name: text nodes are named "text".
    def name
      "text"
    end

    # Nokogiri-compatible: renaming non-element nodes is a no-op
    def name=(_value); end
  end
end
