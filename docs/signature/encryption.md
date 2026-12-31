# XML Encryption 1.1 (`Moxml::Encryption`)

`Moxml::Encryption` implements W3C XML Encryption 1.1 for any moxml
adapter. All XML flows through `Moxml::Document` / `Moxml::Element`; the
only crypto dependency is OpenSSL.

## Quick start

```ruby
require "moxml"
require "openssl"

ctx = Moxml.new(:nokogiri)
cek = OpenSSL::Random.random_bytes(32)   # caller-managed content key

# Encrypt bytes with a direct content encryption key
encrypted = Moxml::Encryption.encrypt(
  "confidential payload",
  key: cek,
  algorithm: "aes256-gcm",               # default algorithm
  id: "ED-1",
  mime_type: "text/plain",
  encoding: "UTF-8",
)
xml = Moxml::Encryption.to_xml(encrypted, context: ctx)

# Decrypt from XML, a Document, an Element, or the model
Moxml::Encryption.decrypt(xml, key: cek)
# => "confidential payload"
```

### Key transport (RSA)

Pass an `OpenSSL::PKey::RSA` as `key:` (or `encryption_key:`): a random
content key is generated and wrapped into an `enc:EncryptedKey` inside
`ds:KeyInfo`.

```ruby
rsa = OpenSSL::PKey::RSA.generate(2048)

encrypted = Moxml::Encryption.encrypt(
  "secret", key: rsa.public_key, algorithm: "aes256-gcm",
  key_algorithm: "rsa-oaep-mgf1p",       # or "rsa-oaep", "rsa-1_5"
)
Moxml::Encryption.decrypt(encrypted, key: rsa)  # => "secret"
```

For `rsa-oaep` (XML Encryption 1.1) the digest, MGF1 digest and OAEP
label are configurable:

```ruby
Moxml::Encryption.encrypt(
  "secret", key: rsa.public_key,
  key_algorithm: "rsa-oaep",
  digest_method: "sha256",
  mgf_algorithm: "mgf1sha256",
  oaep_params: "label".b,
)
```

### Key agreement (ECDH-ES)

Pass an `OpenSSL::PKey::EC` key: an ephemeral key pair is generated, the
shared secret is run through ConcatKDF and the content key is wrapped by
AES KeyWrap (the default wrap matches the content key size).

```ruby
ec = OpenSSL::PKey::EC.generate("prime256v1")

encrypted = Moxml::Encryption.encrypt(
  "ecdh secret", key: ec, algorithm: "aes256-gcm",
  # optional: key_wrap: "kw-aes128", concat_kdf_params: ...
)
Moxml::Encryption.decrypt(encrypted, key: ec)   # => "ecdh secret"
```

The emitted `xenc:EncryptedKey` carries `xenc:AgreementMethod`
(`ECDH-ES`), `xenc11:KeyDerivationMethod` (`ConcatKDF` with
`ConcatKDFParams`), and `xenc:OriginatorKeyInfo` with the ephemeral
`dsig11:ECKeyValue`.

### CipherReference (external ciphertext)

Pass `cipher_reference_uri:` (or a `Model::CipherReference`) to emit
`enc:CipherReference` instead of `enc:CipherValue`. The caller persists
the ciphertext (`on_ciphertext:` callback) and resolves it at decryption
time. No network access is ever performed.

```ruby
stored = nil
encrypted = Moxml::Encryption.encrypt(
  "external payload", key: cek,
  cipher_reference_uri: "https://example.com/cipher.bin",
  on_ciphertext: ->(bytes) { stored = bytes },
)
xml = Moxml::Encryption.to_xml(encrypted, context: ctx)

Moxml::Encryption.decrypt(
  xml, key: cek,
  cipher_reference_resolver: { "https://example.com/cipher.bin" => stored },
)
```

`cipher_reference_resolver:` accepts a `Hash` (URI → bytes) or a
`Proc`/`Method` taking the URI. Optional
`cipher_reference_transforms: ["http://www.w3.org/2000/09/xmldsig#base64"]`
are applied to the resolved octets.

Without a resolver, decrypting a `CipherReference` raises
`Moxml::Encryption::CipherReferenceError`.

### Element encryption

```ruby
doc = ctx.parse("<doc><public>ok</public><secret>Hello</secret></doc>")
model = Moxml::Encryption.encrypt_element(
  doc.at_xpath("//secret"), key: cek, algorithm: "aes256-gcm",
)
# the <secret> element is replaced by <enc:EncryptedData Type="...Element">

element = Moxml::Encryption.decrypt_element(
  doc.at_xpath("//enc:EncryptedData",
               "enc" => Moxml::Encryption::XMLENC_NS),
  key: cek,
)
element.name # => "secret"
element.text # => "Hello"
```

`encrypt_element` encrypts the inclusive C14N 1.0 serialization of the
element and replaces it in place. For `Type="http://www.w3.org/2001/04/xmlenc#Content"`
`decrypt_element` replaces the `EncryptedData` element with text and
returns the plaintext String.

## Supported algorithms

| Kind | Algorithm | URI |
| ---- | --------- | --- |
| Content | AES-128-GCM | `http://www.w3.org/2009/xmlenc11#aes128-gcm` |
| Content | AES-192-GCM | `http://www.w3.org/2009/xmlenc11#aes192-gcm` |
| Content | AES-256-GCM | `http://www.w3.org/2009/xmlenc11#aes256-gcm` |
| Content | AES-128-CBC | `http://www.w3.org/2001/04/xmlenc#aes128-cbc` |
| Content | AES-192-CBC | `http://www.w3.org/2001/04/xmlenc#aes192-cbc` |
| Content | AES-256-CBC | `http://www.w3.org/2001/04/xmlenc#aes256-cbc` |
| Key transport | RSA-OAEP (MGF1-SHA1) | `http://www.w3.org/2001/04/xmlenc#rsa-oaep-mgf1p` |
| Key transport | RSA-OAEP (explicit) | `http://www.w3.org/2009/xmlenc11#rsa-oaep` |
| Key transport | RSA-PKCS1 v1.5 | `http://www.w3.org/2001/04/xmlenc#rsa-1_5` |
| Key agreement | ECDH-ES | `http://www.w3.org/2009/xmlenc11#ECDH-ES` |
| Key derivation | ConcatKDF | `http://www.w3.org/2009/xmlenc11#ConcatKDF` |
| Key wrap | AES-128/192/256 KeyWrap | `http://www.w3.org/2001/04/xmlenc#kw-aes{128,192,256}` |

Short names are accepted everywhere an algorithm is expected:
`aes256-gcm`, `aes128-cbc`, `rsa-oaep-mgf1p`, `rsa-oaep`, `rsa-1_5`,
`ECDH-ES`, `kw-aes256`, `sha256`, `mgf1sha256`, …

Wire formats follow the spec:

* AES-GCM: `IV (12) || ciphertext || tag (16)`, no padding.
* AES-CBC: `IV (16) || ciphertext` with the §5.2.1 padding (`N-1`
  arbitrary octets followed by the count `N`).
* AES KeyWrap: RFC 3394 (integrity check on unwrap).
* RSA-OAEP: `ds:DigestMethod`, `xenc11:MGF`, `xenc:OAEPparams` honoured;
  `rsa-oaep-mgf1p` fixes MGF1-SHA1 and rejects an `MGF` child.
* ECDH-ES: ConcatKDF per NIST SP 800-56A with the XML Encryption 1.1
  padding-bits-octet attribute encoding; P-256/P-384/P-521 supported.

## API surface

```ruby
Moxml::Encryption.encrypt(data, key:, algorithm: "aes256-gcm", **options)
Moxml::Encryption.decrypt(source, key:, cipher_reference_resolver: nil)
Moxml::Encryption.encrypt_element(element, key:, **options)
Moxml::Encryption.decrypt_element(source, key:, **options)
Moxml::Encryption.decrypt_key(encrypted_key, key:)
Moxml::Encryption.serialize(model, context:)
Moxml::Encryption.to_xml(model, context:)
Moxml::Encryption.algorithm_uri("aes256-gcm")
```

Models (`Moxml::Encryption::Model`): `EncryptedData`, `EncryptedKey`
(both share `EncryptedType` fields), `EncryptionMethod`, `KeyInfo`,
`CipherReference`, `AgreementMethod`, `KeyDerivationMethod`,
`ConcatKDFParams`, `ReferenceList`. Serialization lives in
`Encryption::Serializer`, parsing in `Encryption::Parser`; models carry
data only.

Errors descend from `Moxml::Encryption::EncryptionError`:
`DecryptionError`, `EncryptionKeyError`, `CipherReferenceError`,
`UnknownAlgorithm`.

## Algorithm registry

`Moxml::Encryption::Algorithms` mirrors the signature registry: declare
`identifier "http://..."` on a subclass of `ContentCipherBase`,
`KeyTransportBase`, `KeyAgreementBase`, `KeyWrapBase` or
`KeyDerivationBase` and add it to `BUILTINS`.

## Post-quantum key transport (ML-KEM, draft -12)

`Moxml::Encryption::Algorithms::MlKem` implements the direct ML-KEM key
transport profile from `draft-eastlake-rfc9231bis-xmlsec-uris-12`
(§3.6.9):

```ruby
model = Moxml::Encryption.encrypt(
  "plaintext", encryption_key: ml_kem_public_key # ML-KEM-512/768/1024
)
plaintext = Moxml::Encryption.decrypt(xml, key: ml_kem_private_key)
```

The encapsulated 32-byte shared secret is the AES-256-GCM CEK (the
direct profile); supplying an explicit `content_key:` with ML-KEM is
rejected. Key OIDs are checked before use, ciphertext lengths must match
the parameter set, and tampered ciphertexts/content fail closed. See
`docs/signature/post-quantum.md` for the OpenSSL 3.5 / openssl-gem
compatibility notes and OR13 vector results.
