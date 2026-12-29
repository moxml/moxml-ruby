# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module XML
        # Attribute wrapper. Nokogiri's Attr#name is the local name,
        # #node_name the qualified spelling, and #to_s the value.
        class Attribute < Node
          def value
            @moxml.value
          end

          def value=(new_value)
            @moxml.value = new_value.to_s
          end

          def text
            @moxml.value
          end
          alias content text
          alias inner_text text
          alias to_s text

          def content=(new_value)
            self.value = new_value
          end

          def name
            @moxml.name
          end

          def name=(new_name)
            @moxml.name = new_name
            new_name
          end

          def node_name
            @moxml.name
          end

          def qualified_name
            @moxml.qualified_name
          end
        end
      end
    end
  end
end
