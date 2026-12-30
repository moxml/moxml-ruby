# frozen_string_literal: true

require "openssl"

module Moxml
  module Encryption
    module Algorithms
      # Elliptic Curve Diffie-Hellman Ephemeral-Static key agreement
      # (XML Encryption 1.1 §5.6.4).
      #
      # The originator generates an ephemeral EC key pair; both sides
      # derive the same key-encryption key from the ECDH shared secret via
      # the KeyDerivationMethod (ConcatKDF).
      class EcdhEs < KeyAgreementBase
        identifier ECDH_ES_URI

        # Returns [derived_key, ephemeral_private_ec_key].
        def derive_as_originator(recipient_key:, key_length:, params: nil,
                                 kdf_uri: CONCAT_KDF_URI)
          recipient = coerce_ec(recipient_key)
          ephemeral = OpenSSL::PKey::EC.generate(recipient.group.curve_name)
          shared = ephemeral.derive(public_key_of(recipient))
          derived = derive_key(shared, key_length, params, kdf_uri)
          [derived, ephemeral]
        rescue OpenSSL::PKey::PKeyError => e
          raise EncryptionKeyError, "ECDH-ES key agreement failed: #{e.message}"
        end

        # Returns the derived key-encryption key.
        def derive_as_recipient(private_key:, originator_key:, key_length:,
                                params: nil, kdf_uri: CONCAT_KDF_URI)
          recipient = coerce_ec(private_key)
          unless recipient.private?
            raise EncryptionKeyError,
                  "ECDH-ES decryption requires the recipient's private key"
          end

          originator = coerce_ec(originator_key)
          shared = recipient.derive(public_key_of(originator))
          derive_key(shared, key_length, params, kdf_uri)
        rescue OpenSSL::PKey::PKeyError => e
          raise DecryptionError, "ECDH-ES key agreement failed: #{e.message}"
        end

        private

        def derive_key(shared, key_length, params, kdf_uri)
          kdf = Algorithms.lookup(:key_derivation, kdf_uri)
            .new(identifier_uri: kdf_uri)
          kdf.derive(shared_secret: shared, key_length: key_length,
                     params: params)
        end

        def public_key_of(ec_key)
          OpenSSL::PKey::EC.new(ec_key.public_to_der)
        end

        def coerce_ec(key)
          return key if key.is_a?(OpenSSL::PKey::EC)

          raise EncryptionKeyError,
                "ECDH-ES requires OpenSSL::PKey::EC, got #{key.class}"
        end
      end
    end
  end
end
