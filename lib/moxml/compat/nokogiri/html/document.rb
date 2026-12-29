# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module HTML
        # HTML document wrapper: the same Document facade, flagged as
        # HTML so callers can tell the two apart.
        class Document < XML::Document
          class << self
            def parse(source, url = nil, encoding = nil, options = nil,
                      **kwargs, &block)
              Moxml::Compat::Nokogiri.HTML(source, url, encoding, options,
                                           **kwargs, &block)
            end
          end

          def html?
            true
          end
        end
      end
    end
  end
end
