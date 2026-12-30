# frozen_string_literal: true

require "openssl"
require "time"

# Builds real RFC 3161 TimeStampToken (CMS SignedData with a TSTInfo
# eContent) DER tokens for specs, signed by a real TSA key/certificate.
module TimestampTestHelpers
  OID_SHA1 = "1.3.14.3.2.26"
  OID_SHA224 = "2.16.840.1.101.3.4.2.4"
  OID_SHA256 = "2.16.840.1.101.3.4.2.1"
  OID_SHA384 = "2.16.840.1.101.3.4.2.2"
  OID_SHA512 = "2.16.840.1.101.3.4.2.3"

  OID_SIGNED_DATA = "1.2.840.113549.1.7.2"
  OID_TST_INFO = "1.2.840.113549.1.9.16.1.4"
  OID_CONTENT_TYPE = "1.2.840.113549.1.9.3"
  OID_MESSAGE_DIGEST = "1.2.840.113549.1.9.4"
  OID_SHA256_WITH_RSA = "1.2.840.113549.1.1.11"

  DIGEST_OIDS = {
    "SHA1" => OID_SHA1,
    "SHA224" => OID_SHA224,
    "SHA256" => OID_SHA256,
    "SHA384" => OID_SHA384,
    "SHA512" => OID_SHA512,
  }.freeze

  module_function

  # Order-0 keyword bag avoiding long parameter lists; keys:
  # data:, tsa_key:, tsa_cert:, digest: "SHA256", policy: "1.2.3.4.1",
  # serial: 1, gen_time: Time.now.utc, corrupt_signature: false
  def token_for(**options)
    data = options.fetch(:data)
    tsa_key = options.fetch(:tsa_key)
    tsa_cert = options.fetch(:tsa_cert)
    digest = options.fetch(:digest, "SHA256")
    policy = options.fetch(:policy, "1.2.3.4.1")
    serial = options.fetch(:serial, 1)
    gen_time = options.fetch(:gen_time, Time.now.utc)
    corrupt = options.fetch(:corrupt_signature, false)

    tst_info = build_tst_info(data, digest, policy, serial, gen_time)
    build_cms(tst_info, tsa_key, tsa_cert, digest, corrupt)
  end

  def build_tst_info(data, digest, policy, serial, gen_time)
    hash = OpenSSL::Digest.digest(digest, data)
    imprint = OpenSSL::ASN1::Sequence.new(
      [
        algorithm_identifier(DIGEST_OIDS.fetch(digest)),
        OpenSSL::ASN1::OctetString.new(hash),
      ],
    )
    OpenSSL::ASN1::Sequence.new(
      [
        OpenSSL::ASN1::Integer.new(1),
        OpenSSL::ASN1::ObjectId.new(policy),
        imprint,
        OpenSSL::ASN1::Integer.new(serial),
        OpenSSL::ASN1::GeneralizedTime.new(gen_time.utc),
      ],
    ).to_der
  end

  def build_cms(tst_info, tsa_key, tsa_cert, digest, corrupt)
    attrs = build_signed_attributes(tst_info, digest)
    attrs_set_der = OpenSSL::ASN1::Set.new(attrs).to_der
    signature = tsa_key.sign(digest, attrs_set_der)
    signature = flip_byte(signature) if corrupt

    signer_info = OpenSSL::ASN1::Sequence.new(
      [
        OpenSSL::ASN1::Integer.new(1),
        issuer_and_serial(tsa_cert),
        algorithm_identifier(DIGEST_OIDS.fetch(digest)),
        OpenSSL::ASN1::ASN1Data.new(attrs, 0, :CONTEXT_SPECIFIC),
        algorithm_identifier(OID_SHA256_WITH_RSA),
        OpenSSL::ASN1::OctetString.new(signature),
      ],
    )
    signed_data = OpenSSL::ASN1::Sequence.new(
      [
        OpenSSL::ASN1::Integer.new(3),
        OpenSSL::ASN1::Set.new([algorithm_identifier(DIGEST_OIDS.fetch(digest))]),
        encapsulated_content_info(tst_info),
        OpenSSL::ASN1::ASN1Data.new(
          [OpenSSL::ASN1.decode(tsa_cert.to_der)], 0, :CONTEXT_SPECIFIC
        ),
        OpenSSL::ASN1::Set.new([signer_info]),
      ],
    )
    OpenSSL::ASN1::Sequence.new(
      [
        OpenSSL::ASN1::ObjectId.new(OID_SIGNED_DATA),
        OpenSSL::ASN1::ASN1Data.new([signed_data], 0, :CONTEXT_SPECIFIC),
      ],
    ).to_der
  end

  def build_signed_attributes(tst_info, digest)
    content_digest = OpenSSL::Digest.digest(digest, tst_info)
    [
      OpenSSL::ASN1::Sequence.new(
        [
          OpenSSL::ASN1::ObjectId.new(OID_CONTENT_TYPE),
          OpenSSL::ASN1::Set.new([OpenSSL::ASN1::ObjectId.new(OID_TST_INFO)]),
        ],
      ),
      OpenSSL::ASN1::Sequence.new(
        [
          OpenSSL::ASN1::ObjectId.new(OID_MESSAGE_DIGEST),
          OpenSSL::ASN1::Set.new([OpenSSL::ASN1::OctetString.new(content_digest)]),
        ],
      ),
    ]
  end

  def encapsulated_content_info(tst_info)
    OpenSSL::ASN1::Sequence.new(
      [
        OpenSSL::ASN1::ObjectId.new(OID_TST_INFO),
        OpenSSL::ASN1::ASN1Data.new(
          [OpenSSL::ASN1::OctetString.new(tst_info)], 0, :CONTEXT_SPECIFIC
        ),
      ],
    )
  end

  def algorithm_identifier(oid)
    OpenSSL::ASN1::Sequence.new(
      [
        OpenSSL::ASN1::ObjectId.new(oid),
        OpenSSL::ASN1::Null.new(nil),
      ],
    )
  end

  def issuer_and_serial(cert)
    OpenSSL::ASN1::Sequence.new(
      [
        OpenSSL::ASN1.decode(cert.issuer.to_der),
        OpenSSL::ASN1::Integer.new(cert.serial),
      ],
    )
  end

  def flip_byte(string)
    out = string.dup
    out.setbyte(out.bytesize - 1, out.getbyte(out.bytesize - 1) ^ 0xff)
    out
  end

  # A self-signed TSA certificate with the timeStamping extended key usage.
  def tsa_certificate(key: OpenSSL::PKey::RSA.generate(2048),
                      subject: "/CN=Test TSA", serial: 42)
    cert = X509TestHelpers.self_signed_cert(
      key: key, subject: subject, serial: serial,
    )
    ef = OpenSSL::X509::ExtensionFactory.new
    ef.subject_certificate = cert
    ef.issuer_certificate = cert
    cert.add_extension(ef.create_extension("extendedKeyUsage",
                                           "timeStamping", false))
    cert.sign(key, OpenSSL::Digest.new("SHA256"))
    cert
  end
end
