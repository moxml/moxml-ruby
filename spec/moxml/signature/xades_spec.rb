# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"

RSpec.describe "Moxml::Signature::XAdES baseline profiles" do
  let(:ctx) { Moxml.new(:nokogiri) }

  let(:fixture) do
    leaf_key = OpenSSL::PKey::RSA.generate(2048)
    root_key = OpenSSL::PKey::RSA.generate(2048)
    leaf_cert, root_cert = X509TestHelpers.chain(
      leaf_key: leaf_key, root_key: root_key,
    )
    tsa_key = OpenSSL::PKey::RSA.generate(2048)
    {
      leaf_key: leaf_key,
      root_key: root_key,
      leaf_cert: leaf_cert,
      root_cert: root_cert,
      tsa_key: tsa_key,
      tsa_cert: TimestampTestHelpers.tsa_certificate(key: tsa_key),
      crl: X509TestHelpers.crl(issuer_cert: root_cert, issuer_key: root_key),
      document_xml: "<doc><greeting>Hello, World!</greeting></doc>",
    }
  end

  def document_xml
    fixture[:document_xml]
  end

  def leaf_key
    fixture[:leaf_key]
  end

  def leaf_cert
    fixture[:leaf_cert]
  end

  def root_cert
    fixture[:root_cert]
  end

  def tsa_key
    fixture[:tsa_key]
  end

  def tsa_cert
    fixture[:tsa_cert]
  end

  def crl
    fixture[:crl]
  end

  def timestamp_provider
    serial = 0
    key = tsa_key
    cert = tsa_cert
    lambda do |data|
      serial += 1
      TimestampTestHelpers.token_for(
        data: data, tsa_key: key, tsa_cert: cert, serial: serial,
      )
    end
  end

  def archive_timestamp_provider
    serial = 100
    key = tsa_key
    cert = tsa_cert
    lambda do |data|
      serial += 1
      TimestampTestHelpers.token_for(
        data: data, tsa_key: key, tsa_cert: cert, serial: serial,
      )
    end
  end

  def profile_options(profile)
    case Moxml::Signature::XAdES::Profile.normalize(profile)
    when :xades_b_b
      {}
    when :xades_b_t
      { timestamp_provider: timestamp_provider }
    when :xades_b_lt
      { timestamp_provider: timestamp_provider, crls: [crl] }
    when :xades_b_lta
      {
        timestamp_provider: timestamp_provider,
        archive_timestamp_provider: archive_timestamp_provider,
        crls: [crl],
      }
    end
  end

  def sign(profile, xml: document_xml, key: leaf_key, certificate: leaf_cert,
           **options)
    doc = ctx.parse(xml)
    result = Moxml::Signature::XAdES.sign(
      context: ctx, document: doc, key: key, certificate: certificate,
      profile: profile, **profile_options(profile).merge(options)
    )
    [doc, result]
  end

  def verify(document, **options)
    Moxml::Signature::XAdES.verify(
      context: ctx, document: document, **options,
    )
  end

  describe "profile normalization" do
    it "accepts symbols, strings and short aliases" do
      profile = Moxml::Signature::XAdES::Profile
      expect(profile.normalize(:xades_b_lt)).to eq(:xades_b_lt)
      expect(profile.normalize("xades-b-t")).to eq(:xades_b_t)
      expect(profile.normalize("B-LTA")).to eq(:xades_b_lta)
      expect(profile.normalize(:bb)).to eq(:xades_b_b)
      expect(profile.label(:xades_b_lt)).to eq("XAdES-B-LT")
    end

    it "rejects unknown profiles" do
      expect do
        Moxml::Signature::XAdES::Profile.normalize("xades-x")
      end.to raise_error(Moxml::Signature::XAdES::ProfileError)
    end
  end

  describe "B-B" do
    let(:signed) do
      doc, result = sign(:xades_b_b)
      [doc, result, doc.to_xml(indent: 0)]
    end

    # rubocop:disable-next RSpec/MultipleExpectations
    it "emits the XAdES SignedProperties structures" do
      _doc, result, xml = signed
      expect(result.profile).to eq(:xades_b_b)
      expect(result.profile_label).to eq("XAdES-B-B")

      expect(xml).to include("QualifyingProperties")
      expect(xml).to include("SignedProperties")
      expect(xml).to include("SignedSignatureProperties")
      expect(xml).to include("SigningTime")
      expect(xml).to include("SigningCertificateV2")
      expect(xml).to include("CertDigest")
      expect(xml).to include("IssuerSerialV2")
      expect(xml).to include("http://uri.etsi.org/01903#SignedProperties")
      expect(xml).not_to include("UnsignedProperties")
    end

    it "references SignedProperties with the XAdES Type and a digest" do
      _doc, result = signed
      model = result.signature
      refs = model.signed_info.references
      sp_ref = refs.find do |ref|
        ref.type == Moxml::Signature::XAdES::SIGNED_PROPERTIES_TYPE
      end
      expect(sp_ref).not_to be_nil
      expect(sp_ref.uri).to start_with("#SignedProperties-")
      expect(sp_ref.transforms.transforms.map(&:algorithm))
        .to include("http://www.w3.org/2001/10/xml-exc-c14n#")
    end

    # rubocop:disable-next RSpec/MultipleExpectations
    it "verifies and reports XAdES-B-B" do
      doc, = signed
      result = verify(doc)
      expect(result.valid?).to be true
      expect(result.detected_profile).to eq(:xades_b_b)
      expect(result.profile_label).to eq("XAdES-B-B")
      expect(result.signature_valid?).to be true
      expect(result.references_valid?).to be true
      expect(result.signed_properties_valid?).to be true
      expect(result.signing_certificate_valid?).to be true
      expect(result.signature_timestamp_valid?).to be false
      expect(result.validation_data_valid?).to be false
      expect(result.archive_timestamp_valid?).to be false
      expect(result.errors).to be_empty
    end

    it "auto-extracts the verification key from KeyInfo X509Data" do
      doc, = signed
      result = verify(doc)
      expect(result.valid?).to be true
    end

    it "verifies with explicit profile xades-b-b and rejects xades-b-t" do
      doc, = signed
      expect(verify(doc, profile: "xades-b-b").valid?).to be true
      expect(verify(doc, profile: "xades-b-t").valid?).to be false
    end

    it "detects payload tampering" do
      doc, = signed
      doc.at_xpath("//greeting").text = "Tampered"
      result = verify(doc)
      expect(result.valid?).to be false
      expect(result.detected_profile).to be_nil
      expect(result.signature_valid?).to be true
      expect(result.references_valid?).to be false
    end

    it "detects SignedProperties tampering" do
      doc, = signed
      signing_time = doc.at_xpath(
        "//xades:SigningTime",
        "xades" => Moxml::Signature::XAdES::XADES_NS,
      )
      signing_time.text = "2000-01-01T00:00:00Z"
      result = verify(doc)
      expect(result.valid?).to be false
      expect(result.references_valid?).to be false
    end

    it "detects SignatureValue tampering" do
      doc, = signed
      sv = doc.at_xpath(
        "//ds:SignatureValue",
        "ds" => Moxml::Signature::DSIG_NS,
      )
      sv.text = Moxml::Signature.encode64("x" * 256)
      result = verify(doc)
      expect(result.valid?).to be false
      expect(result.signature_valid?).to be false
      expect(result.detected_profile).to be_nil
    end

    it "detects a QualifyingProperties Target mismatch" do
      doc, = signed
      qp = doc.at_xpath(
        "//xades:QualifyingProperties",
        "xades" => Moxml::Signature::XAdES::XADES_NS,
      )
      qp["Target"] = "#some-other-signature"
      result = verify(doc)
      expect(result.valid?).to be false
      expect(result.signed_properties_valid?).to be false
    end

    it "rejects verification with a different key" do
      doc, = signed
      other_key = OpenSSL::PKey::RSA.generate(2048)
      result = verify(doc, key: other_key)
      expect(result.valid?).to be false
      expect(result.signature_valid?).to be false
    end

    it "validates SigningCertificateV2 against caller-supplied certificates" do
      empty_key_info = Moxml::Signature::Model::KeyInfo.new
      doc, = sign(:xades_b_b, key_info: empty_key_info)
      result = verify(doc, key: leaf_key)
      expect(result.signing_certificate_valid?).to be false
      expect(result.valid?).to be false

      supplied = verify(doc, key: leaf_key, certificates: [leaf_cert])
      expect(supplied.signing_certificate_valid?).to be true
      expect(supplied.detected_profile).to eq(:xades_b_b)
      expect(supplied.valid?).to be true
    end

    it "requires a certificate at signing time" do
      expect do
        Moxml::Signature::XAdES.sign(
          context: ctx, document: ctx.parse(document_xml),
          key: leaf_key, profile: :xades_b_b
        )
      end.to raise_error(ArgumentError, /certificate/)
    end
  end

  describe "B-T" do
    let(:signed) do
      doc, = sign(:xades_b_t)
      [doc, doc.to_xml(indent: 0)]
    end

    it "emits SignatureTimeStamp in UnsignedSignatureProperties" do
      _doc, xml = signed
      expect(xml).to include("UnsignedProperties")
      expect(xml).to include("SignatureTimeStamp")
      expect(xml).to include("EncapsulatedTimeStamp")
    end

    # rubocop:disable-next RSpec/MultipleExpectations
    it "verifies with caller-supplied TSA certificates" do
      doc, = signed
      result = verify(doc, tsa_certificates: [tsa_cert])
      expect(result.valid?).to be true
      expect(result.detected_profile).to eq(:xades_b_t)
      expect(result.profile_label).to eq("XAdES-B-T")
      expect(result.signature_timestamp_valid?).to be true
      expect(result.timestamp_results.size).to eq(1)
      stamp = result.timestamp_results.first
      expect(stamp.kind).to eq("SignatureTimeStamp")
      expect(stamp.imprint_valid?).to be true
      expect(stamp.signature_valid?).to be true
    end

    it "verifies the message imprint without TSA certificates (no network)" do
      doc, = signed
      result = verify(doc, profile: :xades_b_t)
      expect(result.valid?).to be true
      stamp = result.timestamp_results.first
      expect(stamp.imprint_valid?).to be true
      expect(stamp.signature_checked?).to be false
    end

    it "rejects the timestamp token when signed by an untrusted TSA" do
      doc, = signed
      other_key = OpenSSL::PKey::RSA.generate(2048)
      other_cert = TimestampTestHelpers.tsa_certificate(key: other_key)
      result = verify(doc, profile: :xades_b_t,
                           tsa_certificates: [other_cert])
      expect(result.valid?).to be false
      expect(result.signature_timestamp_valid?).to be false
      expect(result.timestamp_results.first.signature_valid?).to be false
    end

    it "rejects a timestamp issued over different data" do
      doc, = signed
      token = TimestampTestHelpers.token_for(
        data: "some other data", tsa_key: tsa_key, tsa_cert: tsa_cert,
      )
      replace_encapsulated_timestamp(doc, "SignatureTimeStamp", token)
      result = verify(doc, profile: :xades_b_t)
      expect(result.valid?).to be false
      expect(result.timestamp_results.first.imprint_valid?).to be false
      expect(result.signature_timestamp_valid?).to be false
      # The signature itself is still XAdES-B-B.
      expect(result.detected_profile).to eq(:xades_b_b)
    end

    it "requires a timestamp provider" do
      expect do
        sign(:xades_b_t, timestamp_provider: nil)
      end.to raise_error(ArgumentError, /timestamp_provider/)
    end
  end

  describe "B-LT" do
    let(:signed) do
      doc, = sign(:xades_b_lt, chain: [root_cert])
      [doc, doc.to_xml(indent: 0)]
    end

    it "emits CertificateValues and RevocationValues" do
      _doc, xml = signed
      expect(xml).to include("CertificateValues")
      expect(xml).to include("EncapsulatedX509Certificate")
      expect(xml).to include("RevocationValues")
      expect(xml).to include("CRLValues")
      expect(xml).to include("EncapsulatedCRLValue")
    end

    it "verifies and reports XAdES-B-LT" do
      doc, = signed
      result = verify(doc, profile: :xades_b_lt,
                           tsa_certificates: [tsa_cert])
      expect(result.valid?).to be true
      expect(result.detected_profile).to eq(:xades_b_lt)
      expect(result.profile_label).to eq("XAdES-B-LT")
      expect(result.validation_data_valid?).to be true
      expect(result.signature_timestamp_valid?).to be true
      expect(result.archive_timestamp_valid?).to be false
    end

    it "reports B-LT documents as insufficient for B-LTA" do
      doc, = signed
      result = verify(doc, profile: :xades_b_lta)
      expect(result.valid?).to be false
      expect(result.detected_profile).to eq(:xades_b_lt)
      expect(result.errors.join).to include("XAdES-B-LTA not satisfied")
    end

    it "preserves the CertificateValues certificate chain" do
      doc, = signed
      result = verify(doc)
      certs = result.qualifying_properties.unsigned_properties
        .unsigned_signature_properties.certificate_values.certificates
      expect(certs).to include(leaf_cert.to_der)
      expect(certs).to include(root_cert.to_der)
    end

    it "detects malformed validation data" do
      doc, = signed
      cert_values = doc.at_xpath(
        "//xades:EncapsulatedX509Certificate",
        "xades" => Moxml::Signature::XAdES::XADES_NS,
      )
      cert_values.text = Moxml::Signature.encode64("not a certificate")
      result = verify(doc, profile: :xades_b_lt)
      expect(result.valid?).to be false
      expect(result.validation_data_valid?).to be false
      expect(result.detected_profile).to eq(:xades_b_t)
    end

    it "requires revocation data at signing time" do
      expect do
        sign(:xades_b_lt, crls: [], ocsp_responses: [])
      end.to raise_error(ArgumentError, /crls: or ocsp_responses:/)
    end

    it "requires timestamp_provider for B-LT (B-T is a prerequisite)" do
      expect do
        sign(:xades_b_lt, timestamp_provider: nil)
      end.to raise_error(ArgumentError, /timestamp_provider/)
    end

    it "accepts explicit validation_certificates" do
      doc, = sign(:xades_b_lt, chain: [],
                               validation_certificates: [leaf_cert])
      result = verify(doc, profile: :xades_b_lt,
                           tsa_certificates: [tsa_cert])
      expect(result.valid?).to be true
      certs = result.qualifying_properties.unsigned_properties
        .unsigned_signature_properties.certificate_values.certificates
      expect(certs).to eq([leaf_cert.to_der])
    end
  end

  describe "B-LTA" do
    let(:signed) do
      doc, = sign(:xades_b_lta, chain: [root_cert])
      [doc, doc.to_xml(indent: 0)]
    end

    it "emits ArchiveTimeStamp" do
      _doc, xml = signed
      expect(xml).to include("ArchiveTimeStamp")
      expect(xml).to include("EncapsulatedTimeStamp")
    end

    it "verifies and reports XAdES-B-LTA" do
      doc, = signed
      result = verify(doc, profile: :xades_b_lta,
                           tsa_certificates: [tsa_cert])
      expect(result.valid?).to be true
      expect(result.detected_profile).to eq(:xades_b_lta)
      expect(result.profile_label).to eq("XAdES-B-LTA")
      expect(result.archive_timestamp_valid?).to be true
      expect(result.archive_timestamp_results.size).to eq(1)
      archive = result.archive_timestamp_results.first
      expect(archive.kind).to eq("ArchiveTimeStamp")
      expect(archive.imprint_valid?).to be true
      expect(archive.signature_valid?).to be true
    end

    it "covers SignatureValue and SignatureTimeStamp in the archive input" do
      _, result = sign(:xades_b_lta, chain: [root_cert])
      received = []
      doc2 = ctx.parse(document_xml)
      Moxml::Signature::XAdES.sign(
        context: ctx, document: doc2, key: leaf_key, certificate: leaf_cert,
        profile: :xades_b_lta,
        timestamp_provider: timestamp_provider,
        archive_timestamp_provider: ->(data) do
          received << data
          archive_timestamp_provider.call(data)
        end,
        crls: [crl]
      )
      expect(received.size).to eq(1)
      expect(result.profile).to eq(:xades_b_lta)
      expect(received.first).to include("SignatureValue")
      expect(received.first).to include("SignatureTimeStamp")
    end

    it "rejects a tampered archive timestamp" do
      doc, = signed
      token = TimestampTestHelpers.token_for(
        data: "wrong archive input", tsa_key: tsa_key, tsa_cert: tsa_cert,
      )
      replace_encapsulated_timestamp(doc, "ArchiveTimeStamp", token)
      result = verify(doc, profile: :xades_b_lta,
                           tsa_certificates: [tsa_cert])
      expect(result.valid?).to be false
      expect(result.archive_timestamp_valid?).to be false
      expect(result.detected_profile).to eq(:xades_b_lt)
    end

    it "requires archive_timestamp_provider" do
      expect do
        sign(:xades_b_lta, archive_timestamp_provider: nil)
      end.to raise_error(ArgumentError, /archive_timestamp_provider/)
    end
  end

  describe "signature algorithm variety" do
    it "signs and verifies with ECDSA P-256" do
      ec_key = OpenSSL::PKey::EC.generate("prime256v1")
      ec_cert = X509TestHelpers.self_signed_cert(key: ec_key)
      doc, = sign(:xades_b_b, key: ec_key, certificate: ec_cert)
      xml = doc.to_xml(indent: 0)
      expect(xml).to include("ecdsa-sha256")
      result = verify(doc, profile: :xades_b_b)
      expect(result.valid?).to be true
    end

    it "signs and verifies with Ed25519" do
      ed_key = OpenSSL::PKey.generate_key("ED25519")
      ed_cert = X509TestHelpers.self_signed_cert(key: ed_key)
      doc, = sign(:xades_b_b, key: ed_key, certificate: ed_cert)
      xml = doc.to_xml(indent: 0)
      expect(xml).to include("eddsa-ed25519")
      expect(xml).to include("X509Certificate")
      result = verify(doc, profile: :xades_b_b)
      expect(result.valid?).to be true
    end

    it "signs and verifies with RSA-PSS" do
      doc, = sign(
        :xades_b_b,
        signature_method: "http://www.w3.org/2007/05/xmldsig-more#sha256-rsa-MGF1",
      )
      result = verify(doc, profile: :xades_b_b)
      expect(result.valid?).to be true
    end
  end

  describe "verification edge cases" do
    it "returns an invalid result when no signature is present" do
      result = verify("<doc/>")
      expect(result.valid?).to be false
      expect(result.detected_profile).to be_nil
      expect(result.errors.join).to include("no ds:Signature")
    end

    it "selects the requested signature by Id" do
      doc, result = sign(:xades_b_b)
      found = verify(doc, signature_id: result.signature.id)
      expect(found.valid?).to be true
      missing = verify(doc, signature_id: "does-not-exist")
      expect(missing.valid?).to be false
      expect(missing.errors.join).to include("does-not-exist")
    end

    it "reports the summary hash" do
      doc, = sign(:xades_b_t)
      summary = verify(doc, tsa_certificates: [tsa_cert]).summary
      expect(summary[:valid]).to be true
      expect(summary[:detected_profile]).to eq("XAdES-B-T")
      expect(summary[:signature_timestamp_valid]).to be true
    end
  end

  def replace_encapsulated_timestamp(doc, local_name, token)
    container = doc.at_xpath(
      "//xades:#{local_name}",
      "xades" => Moxml::Signature::XAdES::XADES_NS,
    )
    encapsulated = container.at_xpath(
      "./xades:EncapsulatedTimeStamp",
      "xades" => Moxml::Signature::XAdES::XADES_NS,
    )
    encapsulated.text = Moxml::Signature.encode64(token)
  end
end
