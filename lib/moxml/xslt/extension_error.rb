# frozen_string_literal: true

module Moxml
  module XSLT
    # Raised from a typed extension function callback to fail the
    # transform with a specific XPath/XSLT error code (default
    # FOER0000, the moxml-rs/moxml extension-function default). On the
    # native engine the failure is catchable by xsl:try.
    class ExtensionError < Moxml::XsltError
      attr_reader :code

      def initialize(message = nil, code: "FOER0000")
        @code = code&.to_s
        super(message)
      end
    end
  end
end
