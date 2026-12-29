# frozen_string_literal: true

module Moxml
  module Compat
    module Nokogiri
      module XML
        # A parse diagnostic reported through Document#errors. Mirrors the
        # fields Nokogiri exposes on Nokogiri::XML::SyntaxError; it
        # inherits Moxml::ParseError so callers rescuing the Moxml error
        # hierarchy keep catching it.
        class SyntaxError < Moxml::ParseError
          LEVELS = { "WARNING" => 1, "ERROR" => 2, "FATAL" => 3 }.freeze

          attr_reader :level, :domain, :code

          def initialize(message, line: nil, column: nil, level: 2, source: nil)
            @raw_message = message
            super(message, line: line, column: column, source: source)
            @level = level
            @domain = nil
            @code = nil
          end

          def message
            @raw_message
          end

          # Nokogiri's error #to_s is the raw libxml2-style message; the
          # Moxml::ParseError#to_s hint lines are not part of the shape.
          def to_s
            @raw_message
          end
        end
      end
    end
  end
end
