# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"

RSpec.describe "XAdES model serialization round trip" do
  let(:ctx) { Moxml.new(:nokogiri) }
  let(:c14n) { "http://www.w3.org/2001/10/xml-exc-c14n#" }
  let(:sha256) { "http://www.w3.org/2001/04/xmlenc#sha256" }

  it "round-trips QualifyingProperties with all baseline structures" do
    model = build_full_model
    doc = ctx.create_document
    el = Moxml::Signature::XAdES::Serializer.new(context: ctx)
      .build_qualifying_properties(model, doc)
    doc.root = el
    xml = doc.to_xml(indent: 0)

    expect(xml).to include("SigningCertificateV2")
    expect(xml).to include("SignatureTimeStamp")
    expect(xml).to include("SigAndRefsTimeStamp")
    expect(xml).to include("RefsOnlyTimeStamp")
    expect(xml).to include("CertificateValues")
    expect(xml).to include("RevocationValues")
    expect(xml).to include("xades141:ArchiveTimeStamp")

    parsed_doc = ctx.parse(xml)
    parsed = Moxml::Signature::XAdES::Parser.new(context: ctx)
      .parse_qualifying_properties(parsed_doc.root)
    verify_parsed_model(parsed)
  end

  def build_full_model
    xades = Moxml::Signature::XAdES
    cert_digest = xades::Model::CertDigest.new(
      digest_method: sha256, digest_value: "ZGlnZXN0",
    )
    cert = xades::Model::Cert.new(
      cert_digest: cert_digest, issuer_serial_v2: "c2VyaWFs",
    )
    usp = xades::Model::UnsignedSignatureProperties.new(
      id: "usp-1",
      signature_time_stamps: [
        timestamp(xades::Model::SignatureTimeStamp, "sts-1"),
      ],
      sig_and_refs_time_stamps: [
        timestamp(xades::Model::SigAndRefsTimeStamp, "sarts-1"),
      ],
      refs_only_time_stamps: [
        timestamp(xades::Model::RefsOnlyTimeStamp, "rots-1"),
      ],
      certificate_values: xades::Model::CertificateValues.new(
        id: "cv-1", certificates: ["cert-der".b],
      ),
      revocation_values: xades::Model::RevocationValues.new(
        id: "rv-1", crl_values: ["crl-der".b], ocsp_values: ["ocsp-der".b],
      ),
      archive_time_stamps: [
        timestamp(xades::Model::ArchiveTimeStamp, "ats-1",
                  namespace: xades::XADES141_NS),
      ],
    )
    xades::Model::QualifyingProperties.new(
      target: "#sig-1",
      id: "qp-1",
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
  end

  def timestamp(klass, stamp_id, namespace: nil)
    klass.new(
      id: stamp_id,
      canonicalization_method: c14n,
      encapsulated_time_stamp: "#{stamp_id}-token".b,
      namespace: namespace,
    )
  end

  def verify_parsed_model(qualifying)
    expect(qualifying.target).to eq("#sig-1")
    expect(qualifying.id).to eq("qp-1")
    sp = qualifying.signed_properties
    expect(sp.id).to eq("sp-1")
    ssp = sp.signed_signature_properties
    expect(ssp.signing_time).to eq("2026-12-30T12:00:00Z")
    cert = ssp.signing_certificate_v2.certs.first
    expect(cert.cert_digest.digest_method).to eq(sha256)
    expect(cert.cert_digest.digest_value).to eq("ZGlnZXN0")
    expect(cert.issuer_serial_v2).to eq("c2VyaWFs")

    usp = qualifying.unsigned_properties.unsigned_signature_properties
    expect(usp.id).to eq("usp-1")
    expect(usp.signature_time_stamps.first.id).to eq("sts-1")
    expect(usp.signature_time_stamps.first.encapsulated_time_stamp)
      .to eq("sts-1-token".b)
    expect(usp.sig_and_refs_time_stamps.first.id).to eq("sarts-1")
    expect(usp.refs_only_time_stamps.first.id).to eq("rots-1")
    expect(usp.certificate_values.certificates).to eq(["cert-der".b])
    expect(usp.revocation_values.crl_values).to eq(["crl-der".b])
    expect(usp.revocation_values.ocsp_values).to eq(["ocsp-der".b])
    ats = usp.archive_time_stamps.first
    expect(ats.id).to eq("ats-1")
    expect(ats.namespace).to eq(Moxml::Signature::XAdES::XADES141_NS)
    expect(ats.canonicalization_method).to eq(c14n)
  end
end
