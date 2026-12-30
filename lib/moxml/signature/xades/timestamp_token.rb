# frozen_string_literal: true

require "openssl"

module Moxml
  module Signature
    module XAdES
      # Minimal RFC 3161 TimeStampToken parser and verifier.
      #
      # A token is a CMS SignedData whose eContent is a TSTInfo. We parse
      # TSTInfo directly from ASN.1 (the message imprint carries the
      # cryptographic binding to the timestamped data) and use
      # OpenSSL::PKCS7 to verify the CMS signature against caller-supplied
      # TSA certificates. No network access is ever performed.
      class TimestampToken
        OID_SIGNED_DATA = "1.2.840.113549.1.7.2"
        OID_TST_INFO = "1.2.840.113549.1.9.16.1.4"

        DIGEST_NAMES = {
          "1.3.14.3.2.26" => "SHA1",
          "2.16.840.1.101.3.4.2.4" => "SHA224",
          "2.16.840.1.101.3.4.2.1" => "SHA256",
          "2.16.840.1.101.3.4.2.2" => "SHA384",
          "2.16.840.1.101.3.4.2.3" => "SHA512",
          "2.16.840.1.101.3.4.2.7" => "SHA3-224",
          "2.16.840.1.101.3.4.2.8" => "SHA3-256",
          "2.16.840.1.101.3.4.2.9" => "SHA3-384",
          "2.16.840.1.101.3.4.2.10" => "SHA3-512",
        }.freeze

        attr_reader :der, :policy, :digest_name, :digest_oid,
                    :hashed_message, :serial_number, :gen_time, :tst_info_der

        def self.parse(der)
          token = new(der)
          token.parse!
          token
        end

        def initialize(der)
          @der = der.to_s.b
        end

        def parse!
          content_info = OpenSSL::ASN1.decode(@der)
          signed_data = extract_signed_data(content_info)
          tst_der = extract_tst_info(signed_data)
          @tst_info_der = tst_der
          parse_tst_info(OpenSSL::ASN1.decode(tst_der))
          self
        rescue OpenSSL::ASN1::ASN1Error, NoMethodError, TypeError => e
          raise TimestampError, "malformed timestamp token: #{e.message}"
        end

        # True when the message imprint hashes `data` to the token's
        # hashedMessage using the token's digest algorithm.
        def message_imprint_valid?(data)
          computed = OpenSSL::Digest.digest(digest_name, data.to_s.b)
          return false unless computed.bytesize == hashed_message.bytesize

          OpenSSL.fixed_length_secure_compare(computed, hashed_message)
        rescue ArgumentError
          false
        end

        # Verify the CMS SignedData signature against caller-supplied TSA
        # certificates (OpenSSL::X509::Certificate or DER/PEM String).
        def signature_valid?(tsa_certificates)
          certs = normalize_certs(tsa_certificates)
          return false if certs.empty?

          pkcs7 = OpenSSL::PKCS7.new(der)
          pkcs7.verify(certs, OpenSSL::X509::Store.new, nil,
                       OpenSSL::PKCS7::NOVERIFY) == true
        rescue OpenSSL::PKCS7::PKCS7Error, OpenSSL::X509::CertificateError
          false
        end

        private

        def normalize_certs(certs)
          Array(certs).map do |cert|
            if cert.is_a?(OpenSSL::X509::Certificate)
              cert
            else
              OpenSSL::X509::Certificate.new(cert)
            end
          end
        end

        def extract_signed_data(content_info)
          unless content_info.is_a?(OpenSSL::ASN1::Sequence)
            raise TimestampError, "timestamp token is not a CMS ContentInfo"
          end

          type = content_info.value[0]
          unless oid_of(type) == OID_SIGNED_DATA
            raise TimestampError, "timestamp token is not CMS SignedData"
          end

          wrapped = unwrap(content_info.value[1])
          unless wrapped.is_a?(OpenSSL::ASN1::Sequence)
            raise TimestampError, "timestamp token has no SignedData"
          end

          wrapped
        end

        def extract_tst_info(signed_data)
          # SignedData ::= SEQUENCE { version, digestAlgorithms,
          #   encapContentInfo, ... }
          encap = signed_data.value[2]
          unless encap.is_a?(OpenSSL::ASN1::Sequence)
            raise TimestampError, "timestamp token has no eContentInfo"
          end

          unless oid_of(encap.value[0]) == OID_TST_INFO
            raise TimestampError,
                  "timestamp token eContentType is not id-ct-TSTInfo"
          end

          octets = unwrap(encap.value[1])
          unless octets.is_a?(OpenSSL::ASN1::OctetString)
            raise TimestampError, "timestamp token has no TSTInfo content"
          end

          octets.value
        end

        def parse_tst_info(tst)
          values = tst.value
          @policy = oid_of(values[1])
          parse_imprint(values[2])
          @serial_number = values[3].value.to_i
          @gen_time = values[4].value
        end

        def parse_imprint(imprint)
          unless imprint.is_a?(OpenSSL::ASN1::Sequence) &&
              imprint.value.size >= 2
            raise TimestampError, "TSTInfo has no messageImprint"
          end

          algorithm = imprint.value[0]
          @digest_oid = oid_of(algorithm.value[0])
          @digest_name = DIGEST_NAMES.fetch(@digest_oid) do
            raise TimestampError,
                  "unsupported TSTInfo digest algorithm #{@digest_oid}"
          end
          @hashed_message = imprint.value[1].value.b
        end

        # Peel EXPLICIT context-specific wrappers.
        def unwrap(node)
          return node unless node.is_a?(OpenSSL::ASN1::ASN1Data)

          value = node.value
          value.is_a?(Array) ? value[0] : value
        end

        def oid_of(node)
          node.is_a?(OpenSSL::ASN1::ObjectId) ? node.oid : nil
        end
      end
    end
  end
end
