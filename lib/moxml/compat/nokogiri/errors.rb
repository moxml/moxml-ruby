# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      # Raised when a Nokogiri API has no faithful Moxml equivalent. The
      # shim never guesses: behaviour that would silently differ from
      # Nokogiri raises this instead.
      class UnsupportedError < Moxml::Error; end
    end
  end
end
