# frozen_string_literal: true

require "moxml"
require "openssl"

ctx = Moxml.new(:nokogiri)

# AES-256-GCM with a caller-managed content key
cek = OpenSSL::Random.random_bytes(32)
encrypted = Moxml::Encryption.encrypt(
  "confidential payload", key: cek, algorithm: "aes256-gcm",
                          mime_type: "text/plain", encoding: "UTF-8"
)
xml = Moxml::Encryption.to_xml(encrypted, context: ctx)
puts xml
unless Moxml::Encryption.decrypt(xml, key: cek) == "confidential payload"
  abort "AES-GCM round trip failed"
end

# RSA-OAEP key transport
rsa = OpenSSL::PKey::RSA.generate(2048)
encrypted = Moxml::Encryption.encrypt(
  "RSA-OAEP secret", key: rsa.public_key, algorithm: "aes256-gcm",
                     key_algorithm: "rsa-oaep-mgf1p"
)
unless Moxml::Encryption.decrypt(encrypted, key: rsa) == "RSA-OAEP secret"
  abort "RSA-OAEP round trip failed"
end

# ECDH-ES key agreement (ConcatKDF + AES KeyWrap)
ec = OpenSSL::PKey::EC.generate("prime256v1")
encrypted = Moxml::Encryption.encrypt(
  "ECDH-ES secret", key: ec, algorithm: "aes256-gcm"
)
unless Moxml::Encryption.decrypt(encrypted, key: ec) == "ECDH-ES secret"
  abort "ECDH-ES round trip failed"
end

puts "XML Encryption OK"
