# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"

RSpec.describe "native XAdES (moxml-rs 0.1.31 signature::xades)" do
  before do
    skip "Moxml::Native extension not available" unless Moxml::Native.available?
  end

  let(:ctx) { Moxml.new(:native) }
  let(:fixture) do
    leaf_key = OpenSSL::PKey::RSA.generate(2048)
    root_key = OpenSSL::PKey::RSA.generate(2048)
    leaf_cert, root_cert = X509TestHelpers.chain(
      leaf_key: leaf_key, root_key: root_key,
    )
    tsa_key = OpenSSL::PKey::RSA.generate(2048)
    {
      leaf_key: leaf_key, root_key: root_key,
      leaf_cert: leaf_cert, root_cert: root_cert,
      tsa_key: tsa_key,
      tsa_cert: TimestampTestHelpers.tsa_certificate(key: tsa_key),
      crl: X509TestHelpers.crl(issuer_cert: root_cert, issuer_key: root_key)
    }
  end

  def leaf_key = fixture[:leaf_key]
  def root_key = fixture[:root_key]
  def leaf_cert = fixture[:leaf_cert]
  def root_cert = fixture[:root_cert]
  def tsa_key = fixture[:tsa_key]
  def tsa_cert = fixture[:tsa_cert]
  def crl = fixture[:crl]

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

  describe "Moxml::Native::XAdES bindings" do
    let(:xades) { Moxml::Native::XAdES }

    it "is aliased under Moxml::Native::Signature::XAdES" do
      expect(Moxml::Native::Signature::XAdES).to equal(xades)
    end

    it "normalizes and labels baseline profiles" do
      profile = xades::Profile
      expect(profile::B_B).to eq(:xades_b_b)
      expect(profile.normalize("B-LT")).to eq(:xades_b_lt)
      expect(profile.normalize(:xades_b_lta)).to eq(:xades_b_lta)
      expect(profile.label(:xades_b_t)).to eq("XAdES-B-T")
      expect(profile.level(:xades_b_lta)).to eq(3)
      expect(profile.at_least?(:xades_b_lt, :xades_b_t)).to be(true)
      expect(profile.at_least?(:xades_b_b, :xades_b_t)).to be(false)
      expect(profile.detect(b_b: true, b_t: true, b_lt: false, b_lta: false))
        .to eq(:xades_b_t)
      expect(profile.detect(b_b: false)).to be_nil
      expect { profile.normalize("xades-x") }
        .to raise_error(Moxml::Signature::XAdES::ProfileError)
    end

    it "parses and verifies certificates" do
      cert = xades::Certificate.from_der(leaf_cert.to_der)
      expect(cert.der).to eq(leaf_cert.to_der)
      expect(cert.serial_number).not_to be_empty
      expect(cert.issuer_and_serial_der).to include(leaf_cert.issuer.to_der)
      expect(xades::Certificate.from_pem(leaf_cert.to_pem).der)
        .to eq(leaf_cert.to_der)
      expect(xades::Certificate.from_bytes(leaf_cert.to_pem).der)
        .to eq(leaf_cert.to_der)
      expect { xades::Certificate.from_der("not a cert") }
        .to raise_error(Moxml::Signature::MalformedSignatureError)
    end

    it "parses and verifies RFC 3161 timestamp tokens" do # rubocop:disable RSpec/MultipleExpectations
      data = "data being timestamped"
      der = TimestampTestHelpers.token_for(
        data: data, tsa_key: tsa_key, tsa_cert: tsa_cert,
        policy: "1.2.3.4.5", serial: 99,
        gen_time: Time.utc(2026, 12, 30, 12, 0, 0)
      )
      token = xades::TimestampToken.parse(der)
      expect(token.der).to eq(der)
      expect(token.policy).to eq("1.2.3.4.5")
      expect(token.digest_name).to eq("SHA256")
      expect(token.digest_oid).to eq(TimestampTestHelpers::OID_SHA256)
      expect(token.serial_number).to eq(99)
      expect(token.gen_time).to eq("2026-12-30T12:00:00Z")
      expect(token.message_imprint_valid?(data)).to be(true)
      expect(token.message_imprint_valid?("#{data}!")).to be(false)
      expect(token.signature_valid?([tsa_cert])).to be(true)

      other_cert = TimestampTestHelpers.tsa_certificate(
        key: OpenSSL::PKey::RSA.generate(2048),
      )
      expect(token.signature_valid?([other_cert])).to be(false)
      bad = TimestampTestHelpers.token_for(
        data: data, tsa_key: tsa_key, tsa_cert: tsa_cert,
        corrupt_signature: true
      )
      expect(xades::TimestampToken.parse(bad).signature_valid?([tsa_cert]))
        .to be(false)
      expect { xades::TimestampToken.parse("not a token") }
        .to raise_error(Moxml::Signature::XAdES::TimestampError)
    end

    it "signs, verifies and renews directly through the native binding" do # rubocop:disable RSpec/MultipleExpectations
      doc = Moxml::Native.parse("<doc><greeting>Hello</greeting></doc>")
      signed = xades.sign(
        doc, leaf_key,
        certificate: leaf_cert, profile: :xades_b_lta,
        chain: [root_cert], timestamp_provider: timestamp_provider,
        archive_timestamp_provider: archive_timestamp_provider,
        crls: [crl], signing_time: "2026-01-02T00:00:00Z"
      )
      expect(signed[:profile]).to eq(:xades_b_lta)
      expect(signed[:profile_label]).to eq("XAdES-B-LTA")
      expect(signed[:signing_time]).to eq("2026-01-02T00:00:00Z")
      expect(signed[:signature_element]).to be_a(Moxml::Native::Node)
      expect(signed[:signature_element].name).to eq("Signature")
      expect(signed[:signature_value]).not_to be_empty
      expect(signed[:qualifying_properties][:target])
        .to start_with("#Signature-")

      verified = xades.verify(
        doc, profile: :xades_b_lta, tsa_certificates: [tsa_cert]
      )
      expect(verified[:valid]).to be(true)
      expect(verified[:detected_profile]).to eq(:xades_b_lta)
      expect(verified[:errors]).to eq([])
      expect(verified[:checks][:signature_valid]).to be(true)
      expect(verified[:checks][:archive_timestamp_valid]).to be(true)
      stamp = verified[:timestamp_results].first
      expect(stamp[:kind]).to eq("SignatureTimeStamp")
      expect(stamp[:token]).to be_a(Moxml::Native::XAdES::TimestampToken)
      expect(stamp[:token].message_imprint_valid?("other")).to be(false)

      expect do
        xades.sign(Moxml::Native.parse("<doc/>"), leaf_key,
                   certificate: leaf_cert, profile: :xades_b_t)
      end.to raise_error(ArgumentError, /timestamp_provider/)

      detached_uri = "urn:moxml:detached"
      detached = "<Invoice>payload</Invoice>".b
      digest = [OpenSSL::Digest::SHA256.digest(detached)].pack("m0")
      manifest_xml = "<doc><ds:Manifest xmlns:ds=\"http://www.w3.org/2000/09/xmldsig#\" Id=\"manifest\">" \
                     "<ds:Reference URI=\"#{detached_uri}\">" \
                     '<ds:DigestMethod Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"/>' \
                     "<ds:DigestValue>#{digest}</ds:DigestValue></ds:Reference></ds:Manifest></doc>"
      manifest = Moxml::Native.parse(manifest_xml)
      xades.sign(manifest, leaf_key, certificate: leaf_cert)
      resolver = ->(uri) { uri == detached_uri ? detached : nil }
      built = xades.build_renewed_digests_v2(
        manifest, digest_method: "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
                  resolver: resolver
      )
      expect(built[:values].size).to eq(1)
      model = xades.renew_digests(
        manifest, digest_method: "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
                  resolver: resolver
      )
      expect(model[:values].first[:new_sd_digest_value]).not_to be_empty
      renewal = xades.verify_renewed_digests(manifest, resolver: resolver)
      expect(renewal[:valid]).to be(true)
      expect(renewal[:entries].first[:uri]).to eq(detached_uri)
    end
  end

  describe "Moxml::Signature::XAdES facade on the native adapter" do
    it "selects the native engine for XAdES sign/verify" do
      expect(Moxml::Signature::XAdES::NativeBridge.native?(ctx)).to be(true)
    end

    it "signs and verifies B-B with facade result models" do # rubocop:disable RSpec/MultipleExpectations
      doc = ctx.parse("<doc><greeting>Hello, World!</greeting></doc>")
      result = Moxml::Signature::XAdES.sign(
        context: ctx, document: doc, key: leaf_key,
        certificate: leaf_cert, profile: :xades_b_b
      )
      expect(result.profile).to eq(:xades_b_b)
      expect(result.profile_label).to eq("XAdES-B-B")
      expect(result.signature).to be_a(Moxml::Signature::Model::Signature)
      expect(result.qualifying_properties)
        .to be_a(Moxml::Signature::XAdES::Model::QualifyingProperties)
      ref = result.signature.signed_info.references.find do |reference|
        reference.type == Moxml::Signature::XAdES::SIGNED_PROPERTIES_TYPE
      end
      expect(ref).not_to be_nil
      expect(ref.uri).to start_with("#SignedProperties-")
      expect(doc.to_xml).to include("SigningCertificateV2")

      verified = Moxml::Signature::XAdES.verify(
        context: ctx, document: doc, profile: :xades_b_b,
      )
      expect(verified.valid?).to be(true)
      expect(verified.detected_profile).to eq(:xades_b_b)
      expect(verified.profile_label).to eq("XAdES-B-B")
      expect(verified.signature_valid?).to be(true)
      expect(verified.references_valid?).to be(true)
      expect(verified.signed_properties_valid?).to be(true)
      expect(verified.signing_certificate_valid?).to be(true)
      expect(verified.summary[:detected_profile]).to eq("XAdES-B-B")
      expect(verified.core_result.references.map(&:valid?)).to all(be(true))
    end

    it "detects tampering and supports explicit certificates and empty KeyInfo" do
      doc = ctx.parse("<doc><greeting>Hello</greeting></doc>")
      Moxml::Signature::XAdES.sign(
        context: ctx, document: doc, key: leaf_key,
        certificate: leaf_cert, profile: :xades_b_b
      )
      doc.at_xpath("//greeting").text = "Tampered"
      tampered = Moxml::Signature::XAdES.verify(context: ctx, document: doc)
      expect(tampered.valid?).to be(false)
      expect(tampered.detected_profile).to be_nil
      expect(tampered.signature_valid?).to be(true)
      expect(tampered.references_valid?).to be(false)

      doc2 = ctx.parse("<doc/>")
      Moxml::Signature::XAdES.sign(
        context: ctx, document: doc2, key: leaf_key,
        certificate: leaf_cert,
        key_info: Moxml::Signature::Model::KeyInfo.new
      )
      no_cert = Moxml::Signature::XAdES.verify(
        context: ctx, document: doc2, key: leaf_key,
      )
      expect(no_cert.signing_certificate_valid?).to be(false)
      expect(no_cert.valid?).to be(false)
      supplied = Moxml::Signature::XAdES.verify(
        context: ctx, document: doc2, key: leaf_key,
        certificates: [leaf_cert]
      )
      expect(supplied.signing_certificate_valid?).to be(true)
      expect(supplied.valid?).to be(true)
    end

    it "signs and verifies B-T, B-LT and B-LTA with timestamps and validation data" do # rubocop:disable RSpec/MultipleExpectations
      doc = ctx.parse("<doc><greeting>Hi</greeting></doc>")
      Moxml::Signature::XAdES.sign(
        context: ctx, document: doc, key: leaf_key,
        certificate: leaf_cert, profile: :xades_b_lta,
        chain: [root_cert], timestamp_provider: timestamp_provider,
        archive_timestamp_provider: archive_timestamp_provider,
        crls: [crl]
      )
      result = Moxml::Signature::XAdES.verify(
        context: ctx, document: doc, profile: :xades_b_lta,
        tsa_certificates: [tsa_cert]
      )
      expect(result.valid?).to be(true)
      expect(result.detected_profile).to eq(:xades_b_lta)
      expect(result.signature_timestamp_valid?).to be(true)
      expect(result.validation_data_valid?).to be(true)
      expect(result.archive_timestamp_valid?).to be(true)
      expect(result.timestamp_results.first.kind).to eq("SignatureTimeStamp")
      expect(result.timestamp_results.first.token)
        .to be_a(Moxml::Signature::XAdES::TimestampToken)
      expect(result.archive_timestamp_results.first.kind)
        .to eq("ArchiveTimeStamp")
      certs = result.qualifying_properties.unsigned_properties
        .unsigned_signature_properties.certificate_values.certificates
      expect(certs).to include(leaf_cert.to_der)
      expect(certs).to include(root_cert.to_der)

      doc2 = ctx.parse("<doc/>")
      Moxml::Signature::XAdES.sign(
        context: ctx, document: doc2, key: leaf_key,
        certificate: leaf_cert, profile: :xades_b_lt,
        timestamp_provider: timestamp_provider, crls: [crl]
      )
      not_lta = Moxml::Signature::XAdES.verify(
        context: ctx, document: doc2, profile: :xades_b_lta,
      )
      expect(not_lta.valid?).to be(false)
      expect(not_lta.detected_profile).to eq(:xades_b_lt)
      expect(not_lta.errors.join).to include("XAdES-B-LTA not satisfied")
    end

    it "renews archive digests and verifies RenewedDigestsV2 on native documents" do
      key = OpenSSL::PKey::RSA.generate(2048)
      cert = X509TestHelpers.self_signed_cert(key: key)
      detached_uri = "urn:moxml:detached:invoice-1"
      detached = "<Invoice>detached payload</Invoice>".b
      proc_resolver = ->(uri) { uri == detached_uri ? detached : nil }
      hash_resolver = { detached_uri => detached }
      digest = [OpenSSL::Digest::SHA256.digest(detached)].pack("m0")
      xml = "<doc><data>Hello</data>" \
            '<ds:Manifest xmlns:ds="http://www.w3.org/2000/09/xmldsig#" Id="manifest">' \
            "<ds:Reference URI=\"#{detached_uri}\">" \
            '<ds:DigestMethod Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"/>' \
            "<ds:DigestValue>#{digest}</ds:DigestValue></ds:Reference></ds:Manifest></doc>"
      doc = ctx.parse(xml)
      Moxml::Signature::XAdES.sign(
        context: ctx, document: doc, key: key, certificate: cert,
      )

      model = Moxml::Signature::XAdES.renew_digests(
        context: ctx, document: doc,
        digest_method: "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
        resolver: proc_resolver
      )
      expect(model).to be_a(Moxml::Signature::XAdES::Model::RenewedDigestsV2)
      expect(model.values.size).to eq(1)
      expect(Moxml::Signature::XAdES.verify(context: ctx, document: doc).valid?)
        .to be(true)
      verification = Moxml::Signature::XAdES.verify_renewed_digests(
        context: ctx, document: doc, resolver: hash_resolver,
      )
      expect(verification.valid?).to be(true)
      expect(verification.entries.first.uri).to eq(detached_uri)
      expect(verification.entries.first.reference_matched).to be(true)
      expect(verification.entries.first.digest_matched).to be(true)

      reparsed = ctx.parse(doc.to_xml(indent: 0))
      expect(Moxml::Signature::XAdES.verify_renewed_digests(
        context: ctx, document: reparsed, resolver: proc_resolver,
      ).valid?).to be(true)

      doc2 = ctx.parse(xml)
      Moxml::Signature::XAdES.sign(
        context: ctx, document: doc2, key: key, certificate: cert,
      )
      expect do
        Moxml::Signature::XAdES.renew_digests(
          context: ctx, document: doc2,
          digest_method: "http://www.w3.org/2001/04/xmlenc#sha512"
        )
      end.to raise_error(Moxml::Signature::MalformedSignatureError, /resolver/)
    end

    it "round-trips XAdES models through Serializer and Parser on native" do
      c14n = "http://www.w3.org/2001/10/xml-exc-c14n#"
      sha256 = "http://www.w3.org/2001/04/xmlenc#sha256"
      xades = Moxml::Signature::XAdES
      digest = xades::Model::CertDigest.new(
        digest_method: sha256, digest_value: "ZGlnZXN0",
      )
      cert = xades::Model::Cert.new(
        cert_digest: digest, issuer_serial_v2: "c2VyaWFs",
      )
      usp = xades::Model::UnsignedSignatureProperties.new(
        id: "usp-1",
        signature_time_stamps: [
          xades::Model::SignatureTimeStamp.new(
            id: "sts-1", canonicalization_method: c14n,
            encapsulated_time_stamp: "token".b
          ),
        ],
        certificate_values: xades::Model::CertificateValues.new(
          id: "cv-1", certificates: ["cert-der".b],
        ),
      )
      model = xades::Model::QualifyingProperties.new(
        target: "#sig-1",
        signed_properties: xades::Model::SignedProperties.new(
          id: "sp-1",
          signed_signature_properties:
            xades::Model::SignedSignatureProperties.new(
              signing_time: "2026-12-30T12:00:00Z",
              signing_certificate_v2:
                xades::Model::SigningCertificateV2.new(certs: [cert]),
            ),
        ),
        unsigned_properties: xades::Model::UnsignedProperties.new(
          id: "up-1", unsigned_signature_properties: usp,
        ),
      )
      doc = ctx.create_document
      element = xades::Serializer.new(context: ctx)
        .build_qualifying_properties(model, doc)
      doc.root = element
      parsed_doc = ctx.parse(doc.to_xml(indent: 0))
      parsed = xades::Parser.new(context: ctx)
        .parse_qualifying_properties(parsed_doc.root)
      expect(parsed.target).to eq("#sig-1")
      expect(parsed.signed_properties.signed_signature_properties
        .signing_time).to eq("2026-12-30T12:00:00Z")
      usp2 = parsed.unsigned_properties.unsigned_signature_properties
      expect(usp2.signature_time_stamps.first.encapsulated_time_stamp)
        .to eq("token".b)
      expect(usp2.certificate_values.certificates).to eq(["cert-der".b])
    end
  end
end
