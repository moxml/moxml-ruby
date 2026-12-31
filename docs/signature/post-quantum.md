# Post-quantum XML security and 2027 conformance

This page covers the SOTA 2027 security tracks (moxml/moxml-ruby#963
post-quantum XML security, and #969 classical XMLDSig/XAdES conformance,
wrapping mitigations and the classical→PQ upgrade seam).

## Status and provisional identifiers

Post-quantum XML algorithm identifiers come from
`draft-eastlake-rfc9231bis-xmlsec-uris-12` (2026-12-16). The namespace
`http://www.w3.org/2026/08/xmldsig-more#` and the algorithm URIs are
**provisional**: they are not IANA-registered yet and may change before
RFC publication. Support is therefore explicit and fail-closed:

- Algorithms are registered by exact URI; unknown URIs raise
  `UnknownAlgorithm`.
- Keys are validated against the expected SubjectPublicKeyInfo OID
  (ML-DSA 17–19, SLH-DSA 20–31, ML-KEM 4.1–4.3); a key from another
  parameter set is rejected before signing or verification.
- No classical default changes to a PQ algorithm implicitly. Callers
  opt in by selecting the SignatureMethod/EncryptionMethod URI.
- Test material in `spec/fixtures/or13_rfc9231bis/` is public and must
  never be used to protect real data.

## SignatureContext (draft §3.3.17)

`Moxml::Signature::ContextPolicy` owns the parameter rules and is shared
by the parser, serializer, signer and verifier:

- `more:SignatureContext` is a simple element in
  `http://www.w3.org/2026/08/xmldsig-more#` under `ds:SignatureMethod`.
- Base64 accepts only XML whitespace (`\t`, `\r`, `\n`, space), rejects
  non-canonical padding, duplicate elements, element-bearing content
  and values over 255 octets.
- Context is permitted only for the explicitly enumerated draft
  algorithms (ML-DSA 44/65/87, all 12 SLH-DSA sets, and the EdDSA
  context variants). RSA, plain Ed25519 and unknown algorithms reject a
  present element even when empty.
- `ed25519ctx` requires a non-empty context.
- `application_context:` (String, including `""`) on
  `Moxml::Signature.verify` requires an exact match with the embedded
  context; `nil` applies no application policy.
- Absent and explicit-empty contexts decode to the same empty context
  for algorithm input.

Sign with `signature_context: "xmlsec"` (or put
`signature_context:` in `signature_method_parameters:`) and verify with
`application_context: "xmlsec"`:

```ruby
sig = Moxml::Signature.sign(
  context: ctx, document: doc, key: ml_dsa_private_key,
  signature_method: "http://www.w3.org/2026/08/xmldsig-more#ml-dsa-44",
  signature_context: "xmlsec",
  canonicalization_method: "http://www.w3.org/2001/10/xml-exc-c14n#",
  digest_method: "http://www.w3.org/2001/04/xmlenc#sha256",
  reference_uri: "",
  transforms: ["http://www.w3.org/2000/09/xmldsig#enveloped-signature"],
)

Moxml::Signature.verify(
  context: ctx, document: doc, key: ml_dsa_public_key,
  application_context: "xmlsec",
).valid? # => true
```

## Algorithm registry additions

| Family | URIs | Ruby class | Primitive |
| --- | --- | --- | --- |
| ML-DSA | `…#ml-dsa-44`, `-65`, `-87` | `Algorithms::MlDsa` | OpenSSL 3.5+ `ML-DSA-*` (pure operation; context via `hexcontext-string`) |
| SLH-DSA | 12 × `…#slh-dsa-{sha2,shake}-{128,192,256}{s,f}` | `Algorithms::SlhDsa` | OpenSSL 3.5+ `SLH-DSA-*` |
| ML-KEM | `…#ml-kem-512`, `-768`, `-1024` | `Encryption::Algorithms::MlKem` | OpenSSL 3.5+ `ML-KEM-*`, direct key transport (shared secret = CEK) |
| RSA-PSS fixed | `…#sha3-{224,256,384,512}-rsa-MGF1` | `Algorithms::RsaPss` | OpenSSL RSA-PSS |

EdDSA context variants (`ed25519ctx`, `ed25519ph`, `ed448ph`) are
accepted by `ContextPolicy` for wire compatibility, but Ruby's OpenSSL
3.5 provider does not expose those pure operations; signing/verifying
them fails closed with a key/algorithm error. X-Wing and other hybrid
KEMs are not exposed by OpenSSL 3.5; no claim of hybrid support is made
here.

### Ruby OpenSSL gem compatibility for ML-KEM

The `openssl` gem 4.x binding exposes `PKey#encapsulate` /
`#decapsulate`. Projects pinned to `openssl ~> 3.0` (the moxml dev
Gemfile) still work on an OpenSSL 3.5+ shared library: `MlKem` detects
the missing binding and drives the same library through the `openssl
pkeyutl -encap/-decap` executable via array-form `Open3` and
0600-mode temp files. Set `OPENSSL=/path/to/openssl` to select a
specific binary. If neither the gem API nor the executable is
available, the operation fails with an explicit `EncryptionError`.

## Verified vector results

Vendored subset of `OR13/rfc9231bis-test-vectors` commit
`5438aaf24693f82e71c93846f4e2f1d143c2ae2b` (draft -12, 2026-12-19).
Run with Ruby 4.0.7, OpenSSL 3.5.5 (`openssl` gem 3.3.3 under the dev
bundle), RSpec specs in `spec/moxml/signature/` and
`spec/moxml/encryption/`:

| Suite | Result |
| --- | --- |
| Extended PQ XML signatures (30 ML-DSA + SLH-DSA fixtures, empty/non-empty context) | **30 / 30 verified** |
| Signed PQ boundary fixtures (explicit empty, binary, 255-byte, wrapped SignatureValue/DigestValue) | **10 / 10 verified** |
| Wrong-prehash negative PQ fixtures | **2 / 2 rejected** |
| SignatureContext policy cases (`contexts.json`) | **18 / 18 pass** |
| Classical XML signatures (RSA, RSA-PSS/SHA-3, ECDSA) | **24 / 24 verified** |
| Matched classical controls on the PQ XML template | **3 / 3 verified** |
| Direct ML-KEM XML Encryption fixtures (512/768/1024 × rust/libxmlsec) | **6 / 6 decrypted** |
| Sign/verify round trips (ML-DSA-44/65/87, SLH-DSA-SHA2-128f) | pass, context-bound |
| Local `xmlsec1` 1.3.12 classical interop smoke | **24 / 24** OR13 classical + **3 / 3** controls verify |

`xmlsec1` 1.3.12 predates the PQ algorithms; libxmlsec 1.3.13+ and Rust
`xml-sec` PQ interoperability is recorded by the upstream OR13 corpus
(`docs/native-xml.md`, `docs/pq-interop-audit.md`) against these same
fixtures. Ruby's output is wire-identical to those fixtures and is
verified through the full engine (canonical SignedInfo + reference
digests + context + algorithm OID).

## XML Encryption: direct ML-KEM profile

OR13's native ML-KEM fixtures use the direct profile:

- `EncryptedData/EncryptionMethod` = `http://www.w3.org/2009/xmlenc11#aes256-gcm`
- `EncryptedKey/EncryptionMethod` = `…#ml-kem-{512,768,1024}`
- `EncryptedKey/CipherData/CipherValue` = KEM ciphertext
- `EncryptedData/CipherData/CipherValue` = 12-byte GCM nonce ||
  ciphertext || tag, keyed by the 32-byte decapsulated shared secret

```ruby
model = Moxml::Encryption.encrypt(
  "secret", context: ctx, encryption_key: ml_kem_public_key
)
xml = Moxml::Encryption.to_xml(model, context: ctx)
plaintext = Moxml::Encryption.decrypt(xml, context: ctx, key: ml_kem_private_key)
```

## XAdES archive digest renewal (RenewedDigestsV2)

`XAdES.renew_digests` adds an unsigned `xades141:RenewedDigestsV2`
element (ETSI EN 319 132-1 clause 5.5.3, XAdES 1.4.1 namespace) for a
signed `ds:Manifest` whose detached objects need a newer digest:

- `CanonicalizationMethod` + `DigestMethod` identify the new algorithm.
- One `RecomputedDigestValue` per Manifest `ds:Reference`:
  - `NewSDODigestValue` — new digest of detached object bytes after
    reference processing/transforms;
  - `OriginalRefDigest` — new digest of the canonicalized
    `ds:Reference` element. (`NewSDDigestValue` is accepted on parse as
    an older schema spelling; the 202107 XSD emits
    `NewSDODigestValue`.)
- The original signature and existing timestamps are untouched.
- Detached objects are supplied only via a caller resolver (Hash of URI
  ⇒ bytes / Proc / Method); no network access is performed.
- `XAdES.verify_renewed_digests` checks structural rules, unique
  Reference matching and (with the resolver) recomputed digests;
  mismatches and duplicate/missing entries fail closed.

## Classical conformance, wrapping mitigations and trust boundaries

- **Reference resolution** now rejects any ID that resolves to more
  than one element (`xml:id`, `Id`, `ID`), raising
  `MalformedSignatureError` instead of accepting the first match. That
  closes the classic signature-wrapping vector where a decoy element is
  prepended with the signed ID. Existing reference-scope behavior
  (`#id`, `xpointer(id(...))`, bare octet URIs) is unchanged.
- **Verify before transforms** (Best Practice 1) remains: hostile
  reference transforms are never evaluated unless `SignatureValue`
  authenticates.
- **X.509/timestamp trust is caller policy.** The library never fetches
  certificates, CRLs, OCSP responses or timestamps; XAdES callers inject
  `certificates:`, `tsa_certificates:`, `crls:` and `ocsp_responses:`.
  Trust-anchor validation remains the application's job (see
  `docs/signature/security.md`). Timestamp imprint is always checked;
  CMS signature checking is enforced when TSA certificates are supplied.
- **Offline deterministic verification recipe:**

```ruby
result = Moxml::Signature.verify(
  context: ctx, document: ctx.parse(xml_bytes), key: pinned_public_key,
  application_context: "xmlsec", # when policy requires it
)
result.valid? # no network, no ambient key lookup
```

For XAdES, pass `certificates:`/`tsa_certificates:` and check
`result.valid?`; for archives, call
`XAdES.verify_renewed_digests(context: ctx, document: doc, resolver: detached_map)`.

## Cross-runtime support matrix (updated 2026-12-31)

| Capability | moxml-ruby | moxml-rs | moxml-py | moxml-ts |
| --- | --- | --- | --- | --- |
| Classical XMLDSig 1.1 / XMLENC / XAdES baseline | implemented | existing signature layer | shared layer | shared layer |
| Fixed SHA-3 RSA-PSS URIs | implemented | pending binding | pending | pending |
| ML-DSA / SLH-DSA + SignatureContext | implemented (verified 30/30) | see runtime tracker | pending | pending |
| ML-KEM direct XML Encryption | implemented (verified 6/6) | pending | pending | pending |
| XAdES RenewedDigestsV2 | implemented | pending | pending | pending |
| Duplicate-ID wrapping refusal | implemented | implemented (`AmbiguousId`) | pending parity | pending parity |

Unsupported cells must fail clearly rather than silently ignoring an
algorithm URI or context element; the Ruby implementation raises
`UnknownAlgorithm` or returns an invalid verification result with an
explicit error.
