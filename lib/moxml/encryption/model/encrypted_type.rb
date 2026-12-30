# frozen_string_literal: true

module Moxml
  module Encryption
    module Model
      # Shared shape of xenc:EncryptedData and xenc:EncryptedKey
      # (xenc:EncryptedType).
      class EncryptedType
        attr_accessor :id, :type, :mime_type, :encoding, :encryption_method,
                      :key_info, :cipher_value, :cipher_reference

        def initialize(**options)
          @id = options[:id]
          @type = options[:type]
          @mime_type = options[:mime_type]
          @encoding = options[:encoding]
          @encryption_method = options[:encryption_method]
          @key_info = options[:key_info]
          @cipher_value = options[:cipher_value]
          @cipher_reference = options[:cipher_reference]
        end

        def cipher_reference?
          !cipher_reference.nil?
        end
      end
    end
  end
end
