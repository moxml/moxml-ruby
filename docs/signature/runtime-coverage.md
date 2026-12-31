# Cross-runtime coverage

The signature and encryption faces are specified once as fixed model
vectors in
`docs/signature/vectors/signature-encryption-vectors.json` (see
`docs/signature/vectors.md`). The vectors are kept outside the shared
cross-runtime identity corpus, which is owned by `moxml-testsuite`.

* `signature`: SHA-224/256/384/512 and SHA-3 digests, RSA-PKCS1,
  RSA-PSS, ECDSA P-256/P-384/P-521 and Ed25519 signature-method
  verify/wrong-message answers, and an enveloped RSA-SHA256 XML
  Signature document plus its tampered variant.
* `encryption`: AES-256-GCM and AES-128-CBC decrypt vectors,
  RSA-OAEP-MGF1P and ECDH-ES decrypt vectors (with embedded
  `EncryptedKey`), RFC 3394 AES-256 KeyWrap and a ConcatKDF derivation
  vector.

`spec/moxml/signature/vectors_spec.rb` verifies every row against the
Ruby reference implementation.

| Face | moxml-ruby (reference) | moxml-rs | moxml-py | moxml-ts |
| ---- | ---------------------- | -------- | -------- | -------- |
| XML Signature (xmldsig-core-1.1) | implemented | existing signature layer | shared signature layer | shared signature layer |
| XML Signature 1.1 algorithms (RSA-PSS, EdDSA, SHA-3, ECKeyValue / DEREncodedKeyValue) | implemented | implemented (existing signature layer) | shared signature layer | shared signature layer |
| XML Encryption 1.1 (AES-GCM/CBC, RSA-OAEP/RSA-v1.5, ECDH-ES, CipherReference) | implemented | not yet bound; vectors available | not yet bound; vectors available | not yet bound; vectors available |
| XAdES baseline profiles B-B/B-T/B-LT/B-LTA | implemented | not yet bound | not yet bound | not yet bound |
| Post-quantum ML-DSA / SLH-DSA + SignatureContext (draft -12) | implemented (OR13 30/30) | implemented (OR13 30/30) | not yet implemented | not yet implemented |
| ML-KEM direct XML Encryption (draft -12) | implemented (OR13 6/6) | pending | pending | pending |
| XAdES RenewedDigestsV2 archive renewal | implemented | pending | pending | pending |

The vectors are the contract for binding the remaining faces: a runtime
that implements XML Encryption or XAdES should reproduce the committed
answers for the `signature` and `encryption` vectors.

## Classical XML security conformance snapshot (2027-01-01)

Measured against the vendored OR13 `rfc9231bis-test-vectors` commit
`5438aaf24693f82e71c93846f4e2f1d143c2ae2b` fixtures and committed
tests:

| Runtime | Classical XMLDSig (24 OR13 fixtures) | PQ ML-DSA/SLH-DSA (30 fixtures) | XML Encryption / XAdES |
| --- | --- | --- | --- |
| moxml-ruby 0.6.96 | **24 / 24** overall valid (RSA, ECDSA, RSA-PSS SHA-2/SHA-3 fixed URIs) | **30 / 30** + SignatureContext 18/18; ML-KEM 6/6; RenewedDigestsV2 tested | Full 1.1 + XAdES baseline profiles (B-B/B-T/B-LT/B-LTA) |
| moxml-rs / moxml-py 0.1.23 / 0.1.9 | **16 / 24** signature + reference valid via moxml-py; 8 fixed `…-rsa-MGF1` SHA-2/SHA-3 URIs report `Unknown signature_method algorithm` | moxml-rs **30 / 30** after #93 (Python binding pending next release) | Existing signature layer; XML Encryption/XAdES bindings pending |
| moxml-ts 0.1.18 | not supported (`signature: false` in generated capability matrix) | not supported | not supported |

Notes:
- OR13 fixtures sign a `Payload` element under an unsigned `Envelope`
  root; moxml-rs/Python's hardened `valid` includes root-coverage policy
  and returns `false` while `signature_valid` and every reference are
  `true`. Ruby reports enveloped-reference validity as overall valid for
  these fixtures.
- Classical wrapping mitigation: duplicate ID resolution is rejected in
  Ruby (`MalformedSignatureError`) and Rust (`AmbiguousId`); verify-before-
  transforms and offline deterministic verification are documented in
  `post-quantum.md` and `security.md`.
- Local `xmlsec1` 1.3.12 classical interop: 24/24 OR13 classical + 3/3
  controls (Ruby).
- Remaining Rust/Python/TypeScript classical parity work is tracked in
  https://github.com/moxml/moxml-rs/issues/96[moxml-rs#96].
