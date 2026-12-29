# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module XML
        # Element wrapper. All behaviour lives on Node; the class exists
        # so is_a?(Nokogiri::XML::Element) keeps working.
        class Element < Node
        end
      end
    end
  end
end
