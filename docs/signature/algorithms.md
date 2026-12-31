# Algorithm registry

The `Moxml::Signature::Algorithms` module is the open-closed hub for
all W3C XML Signature algorithms. Algorithms are identified by URI;
the registry maps URI → class for each of four categories:

| Category             | W3C spec section | Base class                                    |
| -------------------- | ---------------- | --------------------------------------------- |
| `:digest`            | §6.2             | `Algorithms::DigestBase`                      |
| `:signature_method`  | §6.3, §6.4       | `Algorithms::SignatureMethodBase`             |
| `:canonicalization`  | §6.5             | `Algorithms::CanonicalizationBase`            |
| `:transform`         | §6.6             | `Algorithms::TransformBase`                   |

## Built-in algorithms

### Digests (§6.2)

| URI                                                        | Class            |
| ---------------------------------------------------------- | ---------------- |
| `http://www.w3.org/2000/09/xmldsig#sha1`                   | `SHA1`           |
| `http://www.w3.org/2001/04/xmldsig-more#sha224`            | `SHA224`         |
| `http://www.w3.org/2001/04/xmlenc#sha256` (REQUIRED)       | `SHA256`         |
| `http://www.w3.org/2001/04/xmldsig-more#sha384`            | `SHA384`         |
| `http://www.w3.org/2001/04/xmlenc#sha512`                  | `SHA512`         |
| `http://www.w3.org/2007/05/xmldsig-more#sha3-224`          | `SHA3_224`       |
| `http://www.w3.org/2007/05/xmldsig-more#sha3-256`          | `SHA3_256`       |
| `http://www.w3.org/2007/05/xmldsig-more#sha3-384`          | `SHA3_384`       |
| `http://www.w3.org/2007/05/xmldsig-more#sha3-512`          | `SHA3_512`       |

### Signature methods (§6.3, §6.4)

| URI                                                        | Class            | Notes |
| ---------------------------------------------------------- | ---------------- | ----- |
| `…xmldsig#rsa-sha1`                                        | `RsaPkcs1Sha`    | Verification only (BP: SHA-1 discouraged) |
| `…xmldsig-more#rsa-sha224`                                 | `RsaPkcs1Sha`    | |
| `…xmldsig-more#rsa-sha256` (REQUIRED)                      | `RsaPkcs1Sha`    | |
| `…xmldsig-more#rsa-sha384`                                 | `RsaPkcs1Sha`    | |
| `…xmldsig-more#rsa-sha512`                                 | `RsaPkcs1Sha`    | |
| `…xmldsig#hmac-sha1`                                       | `HmacSha`        | Truncation enforced per §4.4.2 |
| `…xmldsig-more#hmac-sha224`                                | `HmacSha`        | |
| `…xmldsig-more#hmac-sha256` (REQUIRED)                     | `HmacSha`        | |
| `…xmldsig-more#hmac-sha384`                                | `HmacSha`        | |
| `…xmldsig-more#hmac-sha512`                                | `HmacSha`        | |
| `…xmldsig-more#ecdsa-sha1`                                 | `EcdsaSha`       | |
| `…xmldsig-more#ecdsa-sha224`                               | `EcdsaSha`       | |
| `…xmldsig-more#ecdsa-sha256` (REQUIRED)                    | `EcdsaSha`       | P-256/P-384/P-521 |
| `…xmldsig-more#ecdsa-sha384`                               | `EcdsaSha`       | |
| `…xmldsig-more#ecdsa-sha512`                               | `EcdsaSha`       | |
| `…xmldsig#dsa-sha1`                                        | `DsaSha`         | |
| `…xmldsig11#dsa-sha256`                                    | `DsaSha`         | |
| `…xmldsig-more#rsa-pss`                                    | `RsaPss`         | Generic; params in `dsig11:RSAPSSParams` (default SHA-256 / MGF1-SHA-256 / salt 32) |
| `…xmldsig-more#sha1-rsa-MGF1` … `…sha512-rsa-MGF1`         | `RsaPss`         | Fixed digest/MGF1; salt = digest length |
| `…xmldsig-more#sha3-224-rsa-MGF1` … `…sha3-512-rsa-MGF1`   | `RsaPss`         | Fixed SHA-3 PSS URIs (OR13 classical controls) |
| `…xmldsig-more#eddsa-ed25519`                              | `Eddsa`          | OpenSSL `ED25519` key (64-byte signature) |
| `…xmldsig-more#eddsa-ed448`                                | `Eddsa`          | OpenSSL `ED448` key (114-byte signature) |
| `http://www.w3.org/2026/08/xmldsig-more#ml-dsa-{44,65,87}` | `MlDsa`          | Provisional draft -12; OpenSSL 3.5+; optional SignatureContext |
| `http://www.w3.org/2026/08/xmldsig-more#slh-dsa-…` (12)   | `SlhDsa`         | Provisional draft -12; OpenSSL 3.5+; optional SignatureContext |

### Canonicalization (§6.5)

| URI                                                        | Engine                       |
| ---------------------------------------------------------- | ---------------------------- |
| `http://www.w3.org/TR/2001/REC-xml-c14n-20010315`          | `Moxml::C14n::Inclusive10` (canon-ported) |
| `…REC-xml-c14n-20010315#WithComments`                      | same, `with_comments: true`  |
| `http://www.w3.org/2006/12/xml-c14n11`                     | `Moxml::C14n::Inclusive11`   |
| `…xml-c14n11#WithComments`                                 | same, `with_comments: true`  |
| `http://www.w3.org/2001/10/xml-exc-c14n#`                  | `Moxml::C14n::Exclusive` (moxml-native) |
| `…xml-exc-c14n#WithComments`                               | same, `with_comments: true`  |

### Transforms (§6.6)

| URI                                                        | Class                          |
| ---------------------------------------------------------- | ------------------------------ |
| `http://www.w3.org/2000/09/xmldsig#base64`                 | `Base64Transform`              |
| `http://www.w3.org/2000/09/xmldsig#enveloped-signature`    | `EnvelopedSignatureTransform`  |

Canonicalization algorithms can also be used as transforms per §6.6.1.
The `TransformPipeline` looks them up in the canonicalization registry
as a fallback.

`ds:SignatureMethod` may carry a `more26:SignatureContext`
(`http://www.w3.org/2026/08/xmldsig-more#`) for the draft -12
algorithms. Parsing, serialization and application policy live in
`Moxml::Signature::ContextPolicy`; see
`docs/signature/post-quantum.md`.

## Adding a custom algorithm

```ruby
require "moxml/signature"

module MyAlgo
  class SHA3_256 < Moxml::Signature::Algorithms::DigestBase
    identifier "http://www.w3.org/2007/xmldsig-more#sha3-256"

    def compute_digest(data)
      OpenSSL::Digest.digest("SHA3-256", data)
    end
  end
end

# Now the URI resolves:
Moxml::Signature::Algorithms.lookup(
  :digest,
  "http://www.w3.org/2007/xmldsig-more#sha3-256",
)
# => MyAlgo::SHA3_256
```

The `identifier` declaration registers the class on load. No edits to
existing code are required — pure OCP.

## Key-info helpers

`Model::KeyValue` supports `ds:RSAKeyValue`, `ds:DSAKeyValue`,
`dsig11:ECKeyValue` and `dsig11:DEREncodedKeyValue` (base64 SPKI DER —
any algorithm OpenSSL understands, including Ed25519). `KeyExtractor`
reconstructs an OpenSSL key from any of them or from `ds:X509Data`;
`KeyInfoBuilder` builds a `Model::KeyInfo` from a real key or
certificate chain:

```ruby
builder = Moxml::Signature::KeyInfoBuilder.new
builder.from_key(key)                         # RSAKeyValue / ECKeyValue / DEREncodedKeyValue
builder.from_certificate(cert, chain: [ca])   # X509Data
```

`Parser` and `Serializer` parse and emit `dsig11:RSAPSSParams`
(`ds:DigestMethod`, `dsig11:MaskGenerationFunction`,
`dsig11:SaltLength`, `dsig11:TrailerField`) and the key-value /
X509Data structures above.

## XML Encryption and XAdES

XML Encryption 1.1 algorithms live in `Moxml::Encryption::Algorithms`
(`Moxml::Encryption`, see `docs/signature/encryption.md`). XAdES
baseline profiles are implemented in `Moxml::Signature::XAdES` (see
`docs/signature/xades.md`).

## API

```ruby
Algorithms.lookup(:digest, uri)       # → class, raises UnknownAlgorithm
Algorithms.registered?(:digest, uri)  # → bool
Algorithms[:digest]                   # → { uri => class, ... }
```

## Lazy loading

The registry autoloads built-in algorithm classes on first lookup
(`load_builtins!` references each constant, triggering autoload).
Custom algorithms register themselves on `require` of their file.
