# frozen_string_literal: true

module Moxml
  module Encryption
    module Model
      # ds:KeyInfo as used inside EncryptedData / EncryptedKey and as the
      # content of xenc:OriginatorKeyInfo / xenc:RecipientKeyInfo.
      #
      # key_value and x509_data reuse the XML Signature model classes so
      # Moxml::Signature::KeyExtractor can resolve them directly.
      class KeyInfo
        attr_accessor :id, :key_name, :key_value, :x509_data,
                      :encrypted_keys, :agreement_methods, :raw_elements

        def initialize(id: nil, key_name: nil, key_value: nil,
                       x509_data: nil, encrypted_keys: [],
                       agreement_methods: [], raw_elements: [])
          @id = id
          @key_name = key_name
          @key_value = key_value
          @x509_data = x509_data
          @encrypted_keys = Array(encrypted_keys)
          @agreement_methods = Array(agreement_methods)
          @raw_elements = Array(raw_elements)
        end

        def empty?
          key_name.nil? &&
            key_value.nil? &&
            x509_data.nil? &&
            encrypted_keys.empty? &&
            agreement_methods.empty? &&
            raw_elements.empty?
        end
      end
    end
  end
end
