# frozen_string_literal: true

module Moxml
  module Encryption
    # Plain-Ruby-Object model of the W3C XML Encryption 1.1 schema
    # (xenc-schema.xsd + xenc-schema-11.xsd). Models carry data; the
    # Serializer and Parser translate to and from Moxml elements.
    module Model
      autoload :EncryptedType, "moxml/encryption/model/encrypted_type"
      autoload :EncryptedData, "moxml/encryption/model/encrypted_data"
      autoload :EncryptedKey, "moxml/encryption/model/encrypted_key"
      autoload :EncryptionMethod, "moxml/encryption/model/encryption_method"
      autoload :KeyInfo, "moxml/encryption/model/key_info"
      autoload :CipherReference, "moxml/encryption/model/cipher_reference"
      autoload :AgreementMethod, "moxml/encryption/model/agreement_method"
      autoload :KeyDerivationMethod,
               "moxml/encryption/model/key_derivation_method"
      autoload :ConcatKDFParams, "moxml/encryption/model/concat_kdf_params"
      autoload :ReferenceList, "moxml/encryption/model/reference_list"
    end
  end
end
