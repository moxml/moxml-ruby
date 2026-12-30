# Quick reference

## Public API

```ruby
# Sign a document
signature = Moxml::Signature.sign(
  context:,                   # Moxml::Context (from Moxml.new(:nokogiri))
  document:,                  # Moxml::Document to sign
  key:,                       # OpenSSL::PKey::* or HMAC secret String
  signature_method:,          # algorithm URI
  canonicalization_method:,   # algorithm URI
  digest_method:,             # algorithm URI
  reference_uri:,             # "" for whole document
  transforms:,                # array of algorithm URIs
  key_info: nil,              # optional Model::KeyInfo
  signature_id: nil,          # optional Id attribute
)

# Verify a document
result = Moxml::Signature.verify(
  context:,
  document:,
  key: nil,        # optional; auto-extracted from KeyInfo if absent
  key_map: {},     # for KeyName-based resolution
)
```

## Algorithm URIs

### Digests
- `http://www.w3.org/2000/09/xmldsig#sha1` (verification only)
- `http://www.w3.org/2001/04/xmlenc#sha256` (REQUIRED)
- `http://www.w3.org/2001/04/xmlenc#sha512`
- `http://www.w3.org/2001/04/xmldsig-more#sha224`
- `http://www.w3.org/2001/04/xmldsig-more#sha384`
- `http://www.w3.org/2007/05/xmldsig-more#sha3-{224,256,384,512}`

### Signature methods
- RSA-PKCS1v1.5: `http://www.w3.org/2001/04/xmldsig-more#rsa-sha{1,224,256,384,512}`
- HMAC: `http://www.w3.org/2001/04/xmldsig-more#hmac-sha{1,224,256,384,512}`
- ECDSA: `http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha{1,224,256,384,512}`
- DSA: `http://www.w3.org/2000/09/xmldsig#dsa-sha1`, `http://www.w3.org/2009/xmldsig11#dsa-sha256`
- RSA-PSS: `http://www.w3.org/2007/05/xmldsig-more#rsa-pss` (with `signature_method_parameters: { rsapss: {...} }`) and `http://www.w3.org/2007/05/xmldsig-more#sha{1,224,256,384,512}-rsa-MGF1`
- EdDSA: `http://www.w3.org/2021/04/xmldsig-more#eddsa-ed25519`, `http://www.w3.org/2021/04/xmldsig-more#eddsa-ed448`

### Canonicalization
- Exclusive: `http://www.w3.org/2001/10/xml-exc-c14n#` (add `#WithComments`)
- Inclusive 1.0: `http://www.w3.org/TR/2001/REC-xml-c14n-20010315`
- Inclusive 1.1: `http://www.w3.org/2006/12/xml-c14n11`

### Transforms
- `http://www.w3.org/2000/09/xmldsig#enveloped-signature`
- `http://www.w3.org/2000/09/xmldsig#base64`

## Common algorithm combinations

### Enveloped RSA-SHA256 (most common)
```ruby
signature_method: "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256",
canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
```

### HMAC-SHA256
```ruby
signature_method: "http://www.w3.org/2001/04/xmldsig-more#hmac-sha256",
canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
```

### ECDSA-SHA256 (P-256)
```ruby
signature_method: "http://www.w3.org/2001/04/xmldsig-more#ecdsa-sha256",
canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
```

## Result inspection

```ruby
result.valid?                       # → bool (all signatures)
result.signature_count              # → Integer
result.failing                      # → [SingleVerificationResult]

result.results.first.signature_valid?   # → bool (crypto verify)
result.results.first.references         # → [ReferenceResult]
result.results.first.failing_references # → [ReferenceResult]
result.results.first.error             # → Exception or nil (debugging)
```

## C14N top-level API

```ruby
Moxml::C14n.canonicalize(node_or_xml, with_comments: false)
Moxml::C14n.canonicalize_exclusive(node_or_xml, with_comments: false,
                                   inclusive_namespaces: [])
```

## Errors

```ruby
Moxml::Signature::Error                       # base
Moxml::Signature::SignatureError              # generic
Moxml::Signature::UnknownAlgorithm            # URI not in registry
Moxml::Signature::DuplicateAlgorithm          # URI registered twice
Moxml::Signature::SigningError                # signing failed
Moxml::Signature::VerificationError           # verification failed
Moxml::Signature::ReferenceDigestMismatch     # digest mismatch
Moxml::Signature::SignatureValueMismatch      # crypto verify failed
Moxml::Signature::TransformError              # transform pipeline
Moxml::Signature::CanonicalizationError       # C14N failure
Moxml::Signature::MalformedSignatureError     # XML schema violation
Moxml::Signature::SignatureKeyError           # wrong key type
Moxml::Signature::XAdES::Error                # XAdES base error
Moxml::Signature::XAdES::TimestampError       # malformed RFC 3161 token
Moxml::Encryption::Error                      # XML Encryption base
Moxml::Encryption::EncryptionError            # encrypt failure
Moxml::Encryption::DecryptionError            # decrypt / integrity failure
Moxml::Encryption::EncryptionKeyError         # wrong key type/size
Moxml::Encryption::CipherReferenceError       # unresolved CipherReference
Moxml::Encryption::UnknownAlgorithm           # URI not in registry
```

## KeyInfo helpers

```ruby
builder = Moxml::Signature::KeyInfoBuilder.new
key_info = builder.from_key(key)                # RSAKeyValue / ECKeyValue / DEREncodedKeyValue
key_info = builder.from_certificate(cert, chain: [root])
key = Moxml::Signature::KeyExtractor.new.extract(key_info)
```

## XML Encryption quick reference

```ruby
# Direct content key (String bytes, 16/24/32 bytes for AES-128/192/256)
ed = Moxml::Encryption.encrypt("data", key: cek, algorithm: "aes256-gcm",
                               type: nil, mime_type: "text/plain", encoding: "UTF-8",
                               id: "ED-1")
xml = Moxml::Encryption.to_xml(ed, context: ctx)
Moxml::Encryption.decrypt(xml, key: cek)

# RSA key transport (generated CEK wrapped in enc:EncryptedKey)
ed = Moxml::Encryption.encrypt("data", key: rsa.public_key,
                               key_algorithm: "rsa-oaep-mgf1p")  # or rsa-oaep / rsa-1_5
Moxml::Encryption.decrypt(ed, key: rsa)

# ECDH-ES key agreement
ed = Moxml::Encryption.encrypt("data", key: ec_key, algorithm: "aes256-gcm",
                               key_wrap: "kw-aes256")
Moxml::Encryption.decrypt(ed, key: ec_key)

# External ciphertext
ed = Moxml::Encryption.encrypt("data", key: cek,
                               cipher_reference_uri: "https://example.com/c.bin",
                               on_ciphertext: ->(bytes) { store(bytes) })
Moxml::Encryption.decrypt(xml, key: cek,
                          cipher_reference_resolver: { "https://example.com/c.bin" => stored })

# Element replacement
Moxml::Encryption.encrypt_element(element, key: cek, algorithm: "aes256-gcm")
Moxml::Encryption.decrypt_element(element, key: cek)
```

Content algorithms: `aes{128,192,256}-gcm`, `aes{128,192,256}-cbc`
(short names or full URIs). Key algorithms: `rsa-oaep-mgf1p`,
`rsa-oaep`, `rsa-1_5`, `ECDH-ES`, `kw-aes{128,192,256}`.
See `docs/signature/encryption.md`.

## XAdES quick reference

```ruby
result = Moxml::Signature::XAdES.sign(
  context: ctx, document: doc, key: signing_key, certificate: cert,
  profile: :xades_b_lta,           # xades-b-b / xades-b-t / xades-b-lt / xades-b-lta
  chain: [root_cert],
  timestamp_provider: ->(data) { tsa_token(data) },
  archive_timestamp_provider: ->(data) { tsa_token(data) },
  crls: [crl],                     # or ocsp_responses: [der, ...]
)
result.profile_label               # "XAdES-B-LTA"

v = Moxml::Signature::XAdES.verify(
  context: ctx, document: doc,
  profile: :xades_b_lta,           # optional required minimum
  tsa_certificates: [tsa_cert],    # optional CMS signature verification
)
v.valid?
v.detected_profile                 # :xades_b_lta (highest satisfied level)
v.profile_label                    # "XAdES-B-LTA"
v.signature_valid?
v.references_valid?
v.signed_properties_valid?
v.signing_certificate_valid?
v.signature_timestamp_valid?
v.validation_data_valid?
v.archive_timestamp_valid?
v.timestamp_results                # TimestampVerification objects
v.errors
v.summary
```

No network access in sign or verify: timestamps, certificates, CRLs
and OCSP responses are injected by the caller. See `docs/signature/xades.md`.
