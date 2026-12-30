# frozen_string_literal: true

require "moxml"
require "moxml/signature"
require "openssl"

ctx = Moxml.new(:nokogiri)

# Self-signed signer certificate (use a real CA-issued one in production)
key = OpenSSL::PKey::RSA.generate(2048)
cert = OpenSSL::X509::Certificate.new
cert.version = 2
cert.serial = 1
cert.subject = OpenSSL::X509::Name.parse("/CN=Example Signer")
cert.issuer = cert.subject
cert.public_key = key
cert.not_before = Time.now - 60
cert.not_after = Time.now + 3600
cert.sign(key, OpenSSL::Digest.new("SHA256"))

doc = ctx.parse("<doc><greeting>Hello, XAdES</greeting></doc>")

# XAdES-B-B: SignedProperties with SigningTime + SigningCertificateV2
signed = Moxml::Signature::XAdES.sign(
  context: ctx, document: doc, key: key, certificate: cert,
  profile: :xades_b_b
)
puts "signed: #{signed.profile_label}"

verified = Moxml::Signature::XAdES.verify(
  context: ctx, document: doc, profile: :xades_b_b,
)
puts "valid: #{verified.valid?} detected: #{verified.profile_label}"
abort "XAdES verification failed" unless verified.valid?

# Higher profiles take caller-injected data (no network is used):
#
#   Moxml::Signature::XAdES.sign(
#     context: ctx, document: doc, key: key, certificate: cert,
#     profile: :xades_b_lta, chain: [root_cert],
#     timestamp_provider: ->(data) { tsa.token(data) },
#     archive_timestamp_provider: ->(data) { tsa.token(data) },
#     crls: [crl],
#   )
#
# where tsa.token(data) returns the DER bytes of an RFC 3161
# TimeStampToken issued over `data`.
puts "XAdES OK"
