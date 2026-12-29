# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module HTML
        autoload :Document, "moxml/compat/nokogiri/html/document"

        class << self
          # Nokogiri exposes HTML.parse as the module-level entry point.
          def parse(source, url = nil, encoding = nil, options = nil,
                    **kwargs, &block)
            Moxml::Compat::Nokogiri.HTML(source, url, encoding, options,
                                         **kwargs, &block)
          end
        end
      end
    end
  end
end
