# frozen_string_literal: true

require "openssl"
require "time"

# Real OpenSSL certificate/CRL/timestamp fixtures for signature and XAdES
# specs. Everything is generated with real keys — no doubles.
module X509TestHelpers
  module_function

  def self_signed_cert(key:, **options)
    subject = options.fetch(:subject, "/CN=Test Signer")
    serial = options.fetch(:serial, 1)
    not_before = options.fetch(:not_before, Time.now - 60)
    not_after = options.fetch(:not_after, Time.now + 3600)
    is_ca = options.fetch(:is_ca, false)
    issuer = options[:issuer]
    issuer_key = options[:issuer_key]
    key_usage = options[:key_usage]

    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = serial
    cert.subject = OpenSSL::X509::Name.parse(subject)
    cert.issuer = issuer ? issuer.subject : cert.subject
    cert.public_key = key
    cert.not_before = not_before
    cert.not_after = not_after

    ef = OpenSSL::X509::ExtensionFactory.new
    ef.subject_certificate = cert
    ef.issuer_certificate = issuer || cert
    cert.add_extension(ef.create_extension("basicConstraints",
                                           is_ca ? "CA:TRUE" : "CA:FALSE",
                                           true))
    if key_usage
      cert.add_extension(ef.create_extension("keyUsage", key_usage, true))
    end
    cert.add_extension(ef.create_extension("subjectKeyIdentifier",
                                           "hash", false))

    signing_key = issuer_key || key
    digest = if signing_key.is_a?(OpenSSL::PKey::RSA) ||
        signing_key.is_a?(OpenSSL::PKey::EC)
               OpenSSL::Digest.new("SHA256")
             end
    cert.sign(signing_key, digest)
    cert
  end

  def chain(leaf_key:, root_key:)
    root = self_signed_cert(key: root_key, subject: "/CN=Test Root CA",
                            serial: 1, is_ca: true)
    leaf = self_signed_cert(key: leaf_key, subject: "/CN=Test Signer",
                            serial: 2, issuer: root, issuer_key: root_key,
                            key_usage: "digitalSignature,nonRepudiation")
    [leaf, root]
  end

  def crl(issuer_cert:, issuer_key:, revoked: [],
          last_update: Time.now - 60, next_update: Time.now + 86400)
    list = OpenSSL::X509::CRL.new
    list.version = 1
    list.issuer = issuer_cert.subject
    list.last_update = last_update
    list.next_update = next_update
    revoked.each do |serial|
      entry = OpenSSL::X509::Revoked.new
      entry.serial = serial
      entry.time = Time.now - 30
      list.add_revoked(entry)
    end
    list.sign(issuer_key, OpenSSL::Digest.new("SHA256"))
    list
  end
end
