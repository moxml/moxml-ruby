# frozen_string_literal: true

require "openssl"
require "open3"
require "tempfile"

module Moxml
  module Encryption
    module Algorithms
      # ML-KEM key transport (FIPS 203) per
      # draft-eastlake-rfc9231bis-xmlsec-uris-12 section 3.6.9 and the
      # direct ML-KEM XML Encryption profile.
      #
      # In the direct profile the encapsulated shared secret is the
      # content encryption key (CEK): the EncryptedKey CipherValue is the
      # KEM ciphertext and the EncryptedData content is encrypted under
      # the 32-byte shared secret. Unlike RSA key transport there is no
      # separately chosen CEK to wrap.
      class MlKem < KeyTransportBase
        NS = "http://www.w3.org/2026/08/xmldsig-more#"

        PAIRINGS = {
          "http://www.w3.org/2026/08/xmldsig-more#ml-kem-512".freeze => {
            openssl: "ML-KEM-512",
            oid: "2.16.840.1.101.3.4.4.1",
            ciphertext_bytes: 768,
            shared_secret_bytes: 32,
          }.freeze,
          "http://www.w3.org/2026/08/xmldsig-more#ml-kem-768".freeze => {
            openssl: "ML-KEM-768",
            oid: "2.16.840.1.101.3.4.4.2",
            ciphertext_bytes: 1088,
            shared_secret_bytes: 32,
          }.freeze,
          "http://www.w3.org/2026/08/xmldsig-more#ml-kem-1024".freeze => {
            openssl: "ML-KEM-1024",
            oid: "2.16.840.1.101.3.4.4.3",
            ciphertext_bytes: 1568,
            shared_secret_bytes: 32,
          }.freeze,
        }.freeze

        PAIRINGS.each_key { |uri| identifier uri }

        class << self
          # Returns the ML-KEM URI matching an OpenSSL key's SPKI OID,
          # or nil when the key is not an ML-KEM key.
          def uri_for_key(key)
            return nil unless key.is_a?(OpenSSL::PKey::PKey)

            oid = spki_oid(key)
            return nil unless oid

            PAIRINGS.find { |_, info| info[:oid] == oid }&.first
          end

          def spki_oid(key)
            asn = OpenSSL::ASN1.decode(key.public_to_der)
            algorithm = asn.value[0]
            algorithm.value.find { |v| v.is_a?(OpenSSL::ASN1::ObjectId) }&.oid
          rescue OpenSSL::ASN1::ASN1Error, OpenSSL::PKey::PKeyError
            nil
          end
        end

        # True when the loaded openssl gem exposes EVP_PKEY encapsulate/
        # decapsulate (openssl gem >= 4.0). Older 3.x gems are supported
        # through the OpenSSL CLI fallback below.
        def native_kem?
          OpenSSL::PKey::PKey.method_defined?(:encapsulate) &&
            OpenSSL::PKey::PKey.method_defined?(:decapsulate)
        end

        def encapsulate(key)
          kem = coerce_key(key)
          ciphertext, secret = if native_kem?
                                 kem.encapsulate
                               else
                                 cli_encapsulate(kem)
                               end
          validate_lengths!(ciphertext, secret)
          [ciphertext, secret]
        rescue OpenSSL::PKey::PKeyError => e
          raise EncryptionError, "ML-KEM encapsulation failed: #{e.message}"
        end

        def decapsulate(ciphertext, key)
          kem = coerce_key(key)
          raw = ciphertext.to_s.b
          expected = pairing.fetch(:ciphertext_bytes)
          unless raw.bytesize == expected
            raise DecryptionError,
                  "ML-KEM ciphertext must be #{expected} bytes, " \
                  "got #{raw.bytesize}"
          end

          secret = if native_kem?
                     kem.decapsulate(raw)
                   else
                     cli_decapsulate(kem, raw)
                   end
          unless secret.bytesize == pairing.fetch(:shared_secret_bytes)
            raise DecryptionError, "ML-KEM produced an unexpected secret size"
          end

          secret
        rescue OpenSSL::PKey::PKeyError => e
          raise DecryptionError, "ML-KEM decapsulation failed: #{e.message}"
        end

        alias decrypt_key decapsulate

        def encrypt_key(_content_key, _key)
          raise EncryptionError,
                "ML-KEM uses direct key transport: the shared secret is " \
                "the content encryption key; use Encryptor with an ML-KEM key"
        end

        private

        # OpenSSL gem 3.x exposes no EVP_PKEY_encapsulate binding even on
        # an OpenSSL 3.5 library. Drive the same library through the
        # openssl executable with array-form Open3 (no shell) and
        # cleanup-guaranteed temp files.
        def cli_encapsulate(key)
          with_tempfile("pem") do |key_file|
            with_tempfile("bin") do |ct_file|
              with_tempfile("bin") do |ss_file|
                File.chmod(0o600, key_file)
                File.write(key_file, key.public_to_pem)
                run_cli("pkeyutl", "-encap", "-pubin", "-inkey", key_file,
                        "-out", ct_file, "-secret", ss_file)
                [File.binread(ct_file), File.binread(ss_file)]
              end
            end
          end
        end

        def cli_decapsulate(key, ciphertext)
          with_tempfile("pem") do |key_file|
            with_tempfile("bin") do |ct_file|
              with_tempfile("bin") do |ss_file|
                File.chmod(0o600, key_file)
                File.write(key_file, key.private_to_pem)
                File.binwrite(ct_file, ciphertext)
                run_cli("pkeyutl", "-decap", "-inkey", key_file,
                        "-in", ct_file, "-secret", ss_file)
                File.binread(ss_file)
              end
            end
          end
        end

        def with_tempfile(ext)
          file = Tempfile.new(["moxml-kem", ".#{ext}"])
          path = file.path
          file.close
          yield path
        ensure
          file&.unlink
        end

        def run_cli(*args)
          executable = ENV.fetch("OPENSSL", "openssl")
          stdout, stderr, status = Open3.capture3(executable, *args)
          return if status.success?

          message = (stderr.empty? ? stdout : stderr).to_s.strip
          raise EncryptionError,
                "ML-KEM OpenSSL CLI fallback failed (#{executable}): " \
                "#{message}"
        rescue Errno::ENOENT
          raise EncryptionError,
                "ML-KEM needs the openssl gem >= 4.0 or an openssl " \
                "executable on PATH (set OPENSSL to override)"
        end

        def pairing
          PAIRINGS.fetch(@identifier_uri)
        end

        def validate_lengths!(ciphertext, secret)
          unless ciphertext.bytesize == pairing.fetch(:ciphertext_bytes)
            raise EncryptionError,
                  "ML-KEM ciphertext must be #{pairing.fetch(:ciphertext_bytes)} bytes"
          end
          return if secret.bytesize == pairing.fetch(:shared_secret_bytes)

          raise EncryptionError, "ML-KEM shared secret must be 32 bytes"
        end

        def coerce_key(key)
          unless key.is_a?(OpenSSL::PKey::PKey)
            raise EncryptionKeyError,
                  "ML-KEM requires an OpenSSL::PKey::PKey, got #{key.class}"
          end

          actual = self.class.spki_oid(key)
          expected = pairing.fetch(:oid)
          unless actual == expected
            raise EncryptionKeyError,
                  "#{@identifier_uri} requires #{pairing.fetch(:openssl)} " \
                  "(OID #{expected}), got OID #{actual.inspect}"
          end

          key
        end
      end
    end
  end
end
