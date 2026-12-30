# frozen_string_literal: true

module Moxml
  module Encryption
    module Algorithms
      # Base class for key agreement algorithms (ECDH-ES).
      class KeyAgreementBase
        class << self
          def identifier(uri)
            @identifier_uris = ((@identifier_uris || []) + [uri]).freeze
            Algorithms.register(:key_agreement, uri, self)
          end

          def identifier_uris
            @identifier_uris || [].freeze
          end
        end

        attr_reader :identifier_uri

        def initialize(identifier_uri:)
          @identifier_uri = identifier_uri
        end
      end
    end
  end
end
