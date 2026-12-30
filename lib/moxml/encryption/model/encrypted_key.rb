# frozen_string_literal: true

module Moxml
  module Encryption
    module Model
      # xenc:EncryptedKey — an encrypted content encryption key.
      class EncryptedKey < EncryptedType
        attr_accessor :recipient, :reference_list, :carried_key_name

        def initialize(recipient: nil, reference_list: nil,
                       carried_key_name: nil, **encrypted_type_options)
          super(**encrypted_type_options)
          @recipient = recipient
          @reference_list = reference_list
          @carried_key_name = carried_key_name
        end
      end
    end
  end
end
