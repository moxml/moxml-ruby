# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module XML
        autoload :Attribute, "moxml/compat/nokogiri/xml/attribute"
        autoload :CData, "moxml/compat/nokogiri/xml/cdata"
        autoload :Comment, "moxml/compat/nokogiri/xml/comment"
        autoload :Document, "moxml/compat/nokogiri/xml/document"
        autoload :Element, "moxml/compat/nokogiri/xml/element"
        autoload :Node, "moxml/compat/nokogiri/xml/node"
        autoload :NodeSet, "moxml/compat/nokogiri/xml/node_set"
        autoload :ParseOptions, "moxml/compat/nokogiri/xml/parse_options"
        autoload :ProcessingInstruction,
                 "moxml/compat/nokogiri/xml/processing_instruction"
        autoload :SyntaxError, "moxml/compat/nokogiri/xml/syntax_error"
        autoload :Text, "moxml/compat/nokogiri/xml/text"

        class << self
          # Nokogiri exposes XML.parse as the module-level entry point.
          def parse(source, url = nil, encoding = nil, options = nil,
                    **kwargs, &block)
            Moxml::Compat::Nokogiri.XML(source, url, encoding, options,
                                        **kwargs, &block)
          end
        end
      end
    end
  end
end
