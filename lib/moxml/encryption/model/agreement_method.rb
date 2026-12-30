# frozen_string_literal: true

module Moxml
  module Encryption
    module Model
      # xenc:AgreementMethod (XML Encryption 1.1 §5.6). Carries the key
      # derivation method and the originator / recipient key info used by
      # ECDH-ES.
      class AgreementMethod
        attr_accessor :algorithm, :ka_nonce, :key_derivation_method,
                      :originator_key_info, :recipient_key_info

        def initialize(algorithm:, ka_nonce: nil, key_derivation_method: nil,
                       originator_key_info: nil, recipient_key_info: nil)
          @algorithm = algorithm
          @ka_nonce = ka_nonce
          @key_derivation_method = key_derivation_method
          @originator_key_info = originator_key_info
          @recipient_key_info = recipient_key_info
        end
      end
    end
  end
end
