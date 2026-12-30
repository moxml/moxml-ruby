# frozen_string_literal: true

require "openssl"

module Moxml
  module Encryption
    module Algorithms
      # RSAES-OAEP (XML Encryption 1.1 §5.5.2).
      #
      # Supports both identifier forms:
      #   - ...xmlenc#rsa-oaep-mgf1p: MGF1 with SHA-1 fixed; the digest is
      #     SHA-1 unless ds:DigestMethod specifies otherwise.
      #   - ...xmlenc11#rsa-oaep: digest and MGF1 digest come from
      #     ds:DigestMethod / xenc11:MGF (default SHA-1).
      #
      # xenc:OAEPparams is the base64 label (PSourceAlgorithm); an absent
      # label uses the empty label per RFC 3447.
      class RsaOaep < KeyTransportBase
        DIGEST_NAMES = {
          "http://www.w3.org/2000/09/xmldsig#sha1" => "SHA1",
          "http://www.w3.org/2001/04/xmldsig-more#sha224" => "SHA224",
          "http://www.w3.org/2001/04/xmlenc#sha256" => "SHA256",
          "http://www.w3.org/2001/04/xmldsig-more#sha384" => "SHA384",
          "http://www.w3.org/2001/04/xmlenc#sha384" => "SHA384",
          "http://www.w3.org/2001/04/xmlenc#sha512" => "SHA512",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-256" => "SHA3-256",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-512" => "SHA3-512",
        }.freeze

        MGF_DIGEST_NAMES = {
          "http://www.w3.org/2009/xmlenc11#mgf1sha1" => "SHA1",
          "http://www.w3.org/2009/xmlenc11#mgf1sha224" => "SHA224",
          "http://www.w3.org/2009/xmlenc11#mgf1sha256" => "SHA256",
          "http://www.w3.org/2009/xmlenc11#mgf1sha384" => "SHA384",
          "http://www.w3.org/2009/xmlenc11#mgf1sha512" => "SHA512",
        }.freeze

        MGF1P_URI = RSA_OAEP_MGF1P_URI
        GENERIC_URI = RSA_OAEP_URI

        identifier MGF1P_URI
        identifier GENERIC_URI

        def encrypt_key(content_key, key)
          rsa = coerce_rsa(key)
          rsa.encrypt(content_key.to_s.b, open_ssl_options)
        rescue OpenSSL::PKey::PKeyError => e
          raise EncryptionError, "RSA-OAEP encryption failed: #{e.message}"
        end

        def decrypt_key(ciphertext, key)
          rsa = coerce_rsa(key)
          unless rsa.private?
            raise EncryptionKeyError,
                  "RSA-OAEP decryption requires the private key"
          end

          rsa.decrypt(ciphertext.to_s.b, open_ssl_options)
        rescue OpenSSL::PKey::PKeyError => e
          raise DecryptionError, "RSA-OAEP decryption failed: #{e.message}"
        end

        # Effective (digest, mgf1 digest) names derived from the method.
        def resolved_digests
          digest = if @method&.digest_method
                     DIGEST_NAMES.fetch(@method.digest_method) do
                       raise UnknownAlgorithm.new(:content_cipher,
                                                  @method.digest_method)
                     end
                   else
                     "SHA1"
                   end
          mgf = if @identifier_uri == MGF1P_URI ||
              @method&.mgf_algorithm.nil?
                  "SHA1"
                else
                  MGF_DIGEST_NAMES.fetch(@method.mgf_algorithm) do
                    raise UnknownAlgorithm.new(:content_cipher,
                                               @method.mgf_algorithm)
                  end
                end
          [digest, mgf]
        end

        private

        def open_ssl_options
          digest, mgf = resolved_digests
          options = {
            "rsa_padding_mode" => "oaep",
            "rsa_oaep_md" => digest,
            "rsa_mgf1_md" => mgf,
          }
          label = @method&.oaep_params
          if label && !label.empty?
            options["rsa_oaep_label"] = label.unpack1("H*")
          end
          options
        end

        def coerce_rsa(key)
          return key if key.is_a?(OpenSSL::PKey::RSA)

          raise EncryptionKeyError,
                "RSA-OAEP requires OpenSSL::PKey::RSA, got #{key.class}"
        end
      end
    end
  end
end
