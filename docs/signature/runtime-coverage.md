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
