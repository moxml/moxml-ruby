# frozen_string_literal: true

require "moxml"
require "moxml/signature"
require "openssl"

ctx = Moxml.new(:nokogiri)

# --- Ed25519 with DEREncodedKeyValue in KeyInfo -------------------------
ed_key = OpenSSL::PKey.generate_key("ED25519")
doc = ctx.parse("<doc><greeting>Hello</greeting></doc>")
signature = Moxml::Signature.sign(
  context: ctx, document: doc, key: ed_key,
  signature_method: "http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519",
  canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
  digest_method: "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
  reference_uri: "",
  transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
  key_info: Moxml::Signature::KeyInfoBuilder.new.from_key(ed_key)
)
serializer = Moxml::Signature::Serializer.new(context: ctx)
doc.root.add_child(serializer.serialize(signature).root)
result = Moxml::Signature.verify(context: ctx, document: doc)
abort "Ed25519 verify failed" unless result.valid?

# --- RSA-PSS (fixed SHA-256 / MGF1-SHA-256) -----------------------------
rsa = OpenSSL::PKey::RSA.generate(2048)
doc = ctx.parse("<doc><greeting>Hello</greeting></doc>")
signature = Moxml::Signature.sign(
  context: ctx, document: doc, key: rsa,
  signature_method: "http://www.w3.org/2007/05/xmldsig-more#sha256-rsa-MGF1",
  canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
  digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
  reference_uri: "",
  transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"]
)
doc.root.add_child(serializer.serialize(signature).root)
abort "RSA-PSS verify failed" unless
  Moxml::Signature.verify(context: ctx, document: doc, key: rsa).valid?

# --- ECDSA P-256 with ECKeyValue in KeyInfo -----------------------------
ec = OpenSSL::PKey::EC.generate("prime256v1")
doc = ctx.parse("<doc><greeting>Hello</greeting></doc>")
signature = Moxml::Signature.sign(
  context: ctx, document: doc, key: ec,
  signature_method: "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256",
  canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
  digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
  reference_uri: "",
  transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
  key_info: Moxml::Signature::KeyInfoBuilder.new.from_key(ec)
)
doc.root.add_child(serializer.serialize(signature).root)
abort "ECDSA auto-extraction failed" unless
  Moxml::Signature.verify(context: ctx, document: doc).valid?

puts "XML Signature 1.1 OK"
