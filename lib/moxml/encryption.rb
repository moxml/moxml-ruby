# frozen_string_literal: true

module Moxml
  # W3C XML Encryption 1.1 processing for any moxml adapter.
  #
  # Supports xenc:EncryptedData / xenc:EncryptedKey with:
  #   - AES-128/192/256-GCM and AES-128/192/256-CBC content encryption
  #   - RSA-OAEP (MGF1-SHA1 and explicit parameters), RSA-PKCS1v1.5
  #   - ECDH-ES key agreement (ConcatKDF + AES KeyWrap)
  #   - CipherReference for external ciphertext (caller-resolved; no
  #     network access)
  #   - Type / MimeType / Encoding attributes
  module Encryption
    XMLENC_NS = "http://www.w3.org/2001/04/xmlenc#"
    XMLENC11_NS = "http://www.w3.org/2009/xmlenc11#"
    DSIG_NS = "http://www.w3.org/2000/09/xmldsig#"
    DSIG11_NS = "http://www.w3.org/2009/xmldsig11#"

    ENC_ELEMENT_TYPE = "#{XMLENC_NS}Element".freeze
    ENC_CONTENT_TYPE = "#{XMLENC_NS}Content".freeze

    AES128_GCM_URI = "#{XMLENC11_NS}aes128-gcm".freeze
    AES192_GCM_URI = "#{XMLENC11_NS}aes192-gcm".freeze
    AES256_GCM_URI = "#{XMLENC11_NS}aes256-gcm".freeze
    AES128_CBC_URI = "#{XMLENC_NS}aes128-cbc".freeze
    AES192_CBC_URI = "#{XMLENC_NS}aes192-cbc".freeze
    AES256_CBC_URI = "#{XMLENC_NS}aes256-cbc".freeze

    RSA_OAEP_MGF1P_URI = "#{XMLENC_NS}rsa-oaep-mgf1p".freeze
    RSA_OAEP_URI = "#{XMLENC11_NS}rsa-oaep".freeze
    RSA_PKCS1_URI = "#{XMLENC_NS}rsa-1_5".freeze

    ECDH_ES_URI = "#{XMLENC11_NS}ECDH-ES".freeze
    CONCAT_KDF_URI = "#{XMLENC11_NS}ConcatKDF".freeze
    KW_AES128_URI = "#{XMLENC_NS}kw-aes128".freeze
    KW_AES192_URI = "#{XMLENC_NS}kw-aes192".freeze
    KW_AES256_URI = "#{XMLENC_NS}kw-aes256".freeze

    # draft-eastlake-rfc9231bis-xmlsec-uris-12 section 3.6.9 (provisional
    # namespace; direct ML-KEM key transport profile).
    ML_KEM_512_URI = "http://www.w3.org/2026/08/xmldsig-more#ml-kem-512".freeze
    ML_KEM_768_URI = "http://www.w3.org/2026/08/xmldsig-more#ml-kem-768".freeze
    ML_KEM_1024_URI = "http://www.w3.org/2026/08/xmldsig-more#ml-kem-1024".freeze

    MGF1_SHA1_URI = "#{XMLENC11_NS}mgf1sha1".freeze
    MGF1_SHA224_URI = "#{XMLENC11_NS}mgf1sha224".freeze
    MGF1_SHA256_URI = "#{XMLENC11_NS}mgf1sha256".freeze
    MGF1_SHA384_URI = "#{XMLENC11_NS}mgf1sha384".freeze
    MGF1_SHA512_URI = "#{XMLENC11_NS}mgf1sha512".freeze

    SHA1_URI = "http://www.w3.org/2000/09/xmldsig#sha1"
    SHA224_URI = "http://www.w3.org/2001/04/xmldsig-more#sha224"
    SHA256_URI = "http://www.w3.org/2001/04/xmlenc#sha256"
    SHA384_URI = "http://www.w3.org/2001/04/xmldsig-more#sha384"
    SHA512_URI = "http://www.w3.org/2001/04/xmlenc#sha512"

    DEFAULT_CONTENT_ALGORITHM = AES256_GCM_URI

    ALGORITHM_ALIASES = {
      "aes128-gcm" => AES128_GCM_URI,
      "aes-128-gcm" => AES128_GCM_URI,
      "aes192-gcm" => AES192_GCM_URI,
      "aes-192-gcm" => AES192_GCM_URI,
      "aes256-gcm" => AES256_GCM_URI,
      "aes-256-gcm" => AES256_GCM_URI,
      "aes128-cbc" => AES128_CBC_URI,
      "aes-128-cbc" => AES128_CBC_URI,
      "aes192-cbc" => AES192_CBC_URI,
      "aes-192-cbc" => AES192_CBC_URI,
      "aes256-cbc" => AES256_CBC_URI,
      "aes-256-cbc" => AES256_CBC_URI,
      "rsa-oaep-mgf1p" => RSA_OAEP_MGF1P_URI,
      "rsa-oaep-1.0" => RSA_OAEP_MGF1P_URI,
      "rsa-oaep" => RSA_OAEP_URI,
      "rsa-oaep-1.1" => RSA_OAEP_URI,
      "rsa-1_5" => RSA_PKCS1_URI,
      "rsa-1-5" => RSA_PKCS1_URI,
      "rsa-pkcs1" => RSA_PKCS1_URI,
      "rsa-pkcs1v1.5" => RSA_PKCS1_URI,
      "ecdh-es" => ECDH_ES_URI,
      "concatkdf" => CONCAT_KDF_URI,
      "concat-kdf" => CONCAT_KDF_URI,
      "kw-aes128" => KW_AES128_URI,
      "kw-aes-128" => KW_AES128_URI,
      "kw-aes192" => KW_AES192_URI,
      "kw-aes-192" => KW_AES192_URI,
      "kw-aes256" => KW_AES256_URI,
      "kw-aes-256" => KW_AES256_URI,
      "ml-kem-512" => ML_KEM_512_URI,
      "ml-kem-768" => ML_KEM_768_URI,
      "ml-kem-1024" => ML_KEM_1024_URI,
      "sha1" => SHA1_URI,
      "sha224" => SHA224_URI,
      "sha256" => SHA256_URI,
      "sha384" => SHA384_URI,
      "sha512" => SHA512_URI,
      "sha3-224" => "http://www.w3.org/2007/05/xmldsig-more#sha3-224",
      "sha3-256" => "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
      "sha3-384" => "http://www.w3.org/2007/05/xmldsig-more#sha3-384",
      "sha3-512" => "http://www.w3.org/2007/05/xmldsig-more#sha3-512",
      "mgf1sha1" => MGF1_SHA1_URI,
      "mgf1sha224" => MGF1_SHA224_URI,
      "mgf1sha256" => MGF1_SHA256_URI,
      "mgf1sha384" => MGF1_SHA384_URI,
      "mgf1sha512" => MGF1_SHA512_URI,
    }.freeze

    autoload :Error, "moxml/encryption/errors"
    autoload :EncryptionError, "moxml/encryption/errors"
    autoload :DecryptionError, "moxml/encryption/errors"
    autoload :EncryptionKeyError, "moxml/encryption/errors"
    autoload :CipherReferenceError, "moxml/encryption/errors"
    autoload :UnknownAlgorithm, "moxml/encryption/errors"

    autoload :Algorithms, "moxml/encryption/algorithms"
    autoload :Model, "moxml/encryption/model"
    autoload :Serializer, "moxml/encryption/serializer"
    autoload :Parser, "moxml/encryption/parser"
    autoload :Encryptor, "moxml/encryption/encryptor"
    autoload :Decryptor, "moxml/encryption/decryptor"

    class << self
      # Encrypt `data` (String bytes) and return a Model::EncryptedData.
      #
      #   key:            raw content key (String) OR an OpenSSL RSA/EC key
      #                   used to wrap a generated content key
      #   content_key:    raw content encryption key (String)
      #   encryption_key: OpenSSL::PKey::RSA/EC key encryption key
      #   algorithm:      content cipher (URI or short name; default
      #                   aes256-gcm)
      #   key_algorithm:  rsa-oaep-mgf1p / rsa-oaep / rsa-1_5 / ECDH-ES
      def encrypt(data, **options)
        Encryptor.new(context: options.delete(:context))
          .encrypt(data, **options)
      end

      # Encrypt `element` in place, replacing it with xenc:EncryptedData.
      def encrypt_element(element, **options)
        Encryptor.new(context: element.context)
          .encrypt_element(element, **options)
      end

      # Decrypt an EncryptedData source (XML String, Document, Element,
      # or Model::EncryptedData). Returns plaintext bytes as a String.
      def decrypt(source, **options)
        context = options.delete(:context)
        resolver = options.delete(:cipher_reference_resolver)
        Decryptor.new(context: context,
                      cipher_reference_resolver: resolver)
          .decrypt(source, **options)
      end

      # Decrypt a Model::EncryptedData in place inside its document.
      def decrypt_element(source, **options)
        context = options.delete(:context)
        resolver = options.delete(:cipher_reference_resolver)
        opts = context ? options.merge(context: context) : options
        Decryptor.new(context: context,
                      cipher_reference_resolver: resolver)
          .decrypt_element(source, **opts)
      end

      # Decrypt an EncryptedKey to recover the content encryption key.
      def decrypt_key(source, **options)
        context = options.delete(:context)
        Decryptor.new(context: context).decrypt_key(source, **options)
      end

      # Serialize a model into a Moxml::Document.
      def serialize(model, context: nil, document: nil)
        ctx = context || ::Moxml.new
        Serializer.new(context: ctx).serialize(model, document: document)
      end

      # Serialize a model into an XML String.
      def to_xml(model, context: nil)
        serialize(model, context: context).to_xml(indent: 0)
      end

      # Resolve a short algorithm name or URI to an XML Encryption URI.
      def algorithm_uri(name)
        if name.nil?
          raise EncryptionError, "algorithm name is required"
        end

        string = name.to_s.strip
        return string if string.include?("://") || string.start_with?("urn:")

        ALGORITHM_ALIASES[string.downcase] ||
          ALGORITHM_ALIASES[string.downcase.tr("_", "-")] ||
          raise(EncryptionError,
                "unknown XML Encryption algorithm: #{name.inspect}")
      end
    end
  end
end
