# frozen_string_literal: true

require "openssl"

module Moxml
  module Encryption
    module Algorithms
      # ConcatKDF (NIST SP 800-56A §5.8.1) per XML Encryption 1.1 §5.4.1.
      #
      # KDF(counter || Z || OtherInfo) where counter is a 32-bit
      # big-endian integer starting at 1, Z is the shared secret and
      # OtherInfo is the concatenation of AlgorithmID, PartyUInfo,
      # PartyVInfo, SuppPubInfo and SuppPrivInfo as unpadded bit strings.
      #
      # The XML attributes encode each bit string as:
      #   one octet (big-endian count of padding bits)
      #   || the big-endian octets of the bit string with zero padding bits
      # e.g. the 5-bit value 11011 encodes as "03D8".
      class ConcatKdf < KeyDerivationBase
        identifier CONCAT_KDF_URI

        DIGEST_NAMES = {
          "http://www.w3.org/2000/09/xmldsig#sha1" => "SHA1",
          "http://www.w3.org/2001/04/xmldsig-more#sha224" => "SHA224",
          "http://www.w3.org/2001/04/xmlenc#sha256" => "SHA256",
          "http://www.w3.org/2001/04/xmldsig-more#sha384" => "SHA384",
          "http://www.w3.org/2001/04/xmlenc#sha384" => "SHA384",
          "http://www.w3.org/2001/04/xmlenc#sha512" => "SHA512",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-224" => "SHA3-224",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-256" => "SHA3-256",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-384" => "SHA3-384",
          "http://www.w3.org/2007/05/xmldsig-more#sha3-512" => "SHA3-512",
        }.freeze

        DEFAULT_DIGEST_URI = "http://www.w3.org/2001/04/xmlenc#sha256"
        ATTRIBUTE_ORDER = %i[algorithm_id party_u_info party_v_info
                             supp_pub_info supp_priv_info].freeze

        # Encode byte-aligned octets as a ConcatKDFParams hexBinary
        # attribute (leading padding-bits octet 0x00).
        def self.encode_attribute(bytes)
          "00#{bytes.to_s.b.unpack1('H*')}"
        end

        # Derive `key_length` bytes from the shared secret.
        def derive(shared_secret:, key_length:, params: nil,
                   digest_method: nil)
          digest_name = digest_name_for(params, digest_method)
          other_info = other_info_bytes(params)
          out = +"".b
          count = 0
          while out.bytesize < key_length
            count += 1
            out << OpenSSL::Digest.digest(
              digest_name,
              [count].pack("N") + shared_secret.to_s.b + other_info,
            )
          end
          out.byteslice(0, key_length)
        end

        # Reconstruct the OtherInfo octet string from ConcatKDFParams.
        def other_info_bytes(params)
          return "".b unless params

          bits = ATTRIBUTE_ORDER.map do |name|
            bitstring_for(params.public_send(name))
          end.join
          padding = (8 - (bits.length % 8)) % 8
          bits += ("0" * padding) unless padding.zero?
          bits.empty? ? "".b : [bits].pack("B*")
        end

        private

        def digest_name_for(params, explicit_uri)
          uri = explicit_uri || params&.digest_method || DEFAULT_DIGEST_URI
          DIGEST_NAMES.fetch(uri) do
            raise UnknownAlgorithm.new(:content_cipher, uri)
          end
        end

        # Decode one hexBinary attribute into its unpadded bit string.
        def bitstring_for(value)
          hex = value.to_s.strip
          return "" if hex.empty?

          unless hex.length.even? && hex.match?(Moxml::RactorLocal.regexp(/\A[0-9a-fA-F]+\z/))
            raise EncryptionError,
                  "ConcatKDF attribute is not valid hexBinary: #{value.inspect}"
          end

          raw = [hex].pack("H*")
          pad_bits = raw.getbyte(0)
          if pad_bits > 7
            raise EncryptionError,
                  "ConcatKDF attribute padding count #{pad_bits} exceeds 7"
          end

          data = raw.byteslice(1, raw.bytesize - 1) || "".b
          total_bits = (data.bytesize * 8) - pad_bits
          raise EncryptionError, "ConcatKDF attribute has negative length" if total_bits.negative?

          return "" if total_bits.zero?

          data.unpack1("B*")[0, total_bits]
        end
      end
    end
  end
end
