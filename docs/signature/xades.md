# XAdES baseline profiles (`Moxml::Signature::XAdES`)

XAdES baseline signatures per ETSI EN 319 132-1: **B-B**, **B-T**,
**B-LT** and **B-LTA**. The XAdES namespace structures ride on the
existing XML Signature engine (`Moxml::Signature`), so every adapter
(Nokogiri, REXML, LibXML, Leptris) and every signature algorithm
(RSA-PKCS1, RSA-PSS, ECDSA, EdDSA, …) is available.

No network access is performed by `sign` or `verify`: timestamp tokens,
certificates, CRLs and OCSP responses are injected by the caller.

On the `:native` adapter (`Moxml.new(:native)`), the facade delegates
XAdES signing, verification, renewal and timestamp-token verification to
the moxml-rs 0.1.31 `signature::xades` engine; results still expose the
same facade models and result classes described below. The engine also
has a direct binding under `Moxml::Native::XAdES` (aliased as
`Moxml::Native::Signature::XAdES`): `Profile`, `Certificate`,
`TimestampToken`, `sign`, `verify`, `renew_digests`,
`build_renewed_digests_v2` and `verify_renewed_digests`. moxml-rs
0.1.31 `Key` carries RSA, ECDSA, DSA and PQ key material, not
Ed25519/Ed448; use a non-native adapter for EdDSA signing keys.

## Signing and verifying

```ruby
require "moxml"
require "moxml/signature"
require "openssl"

ctx = Moxml.new(:nokogiri)
doc = ctx.parse("<doc><greeting>Hello</greeting></doc>")

result = Moxml::Signature::XAdES.sign(
  context: ctx,
  document: doc,
  key: signing_key,                 # private RSA/EC/EdDSA key
  certificate: signer_certificate,  # OpenSSL::X509::Certificate (or PEM/DER)
  profile: :xades_b_b,              # "xades-b-lt", :b_t, ... also accepted
)
result.profile_label  # => "XAdES-B-B"
```

The `ds:Signature` element (with `ds:Object/xades:QualifyingProperties`)
is appended to the document root and returned as `result.signature_element`.

B-B emits `xades:SignedProperties` (inside `ds:Object`) and a
`ds:Reference` of `Type="http://uri.etsi.org/01903#SignedProperties"`
in `SignedInfo`:

* `xades:SigningTime` (UTC `YYYY-MM-DDThh:mm:ssZ`; override with
  `signing_time:`)
* `xades:SigningCertificateV2` with `xades:CertDigest` (SHA-256 by
  default; `certificate_digest_method:`) and `xades:IssuerSerialV2`
  (base64 DER `IssuerAndSerialNumber`)

`ds:KeyInfo` carries `ds:X509Data` with the certificate and any
`chain:` certificates.

```ruby
verification = Moxml::Signature::XAdES.verify(
  context: ctx, document: doc,
  profile: :xades_b_b,   # optional: required minimum level
)
verification.valid?             # => true
verification.detected_profile   # => :xades_b_b
verification.profile_label      # => "XAdES-B-B"
verification.summary            # => hash of all checks
```

`verify` without `key:` extracts the verification key from the embedded
`ds:X509Certificate` (as `Moxml::Signature.verify` does). Pass `key:` to
override, or `certificates:` to supply candidate certificates for the
`SigningCertificateV2` digest check when no certificate is embedded.

## Profile levels

| Profile | Requirement | Caller inputs |
| ------- | ----------- | ------------- |
| `xades-b-b` | SignedProperties, SigningTime, SigningCertificateV2 | `key:`, `certificate:` |
| `xades-b-t` | B-B + `xades:SignatureTimeStamp` over `ds:SignatureValue` | + `timestamp_provider:` |
| `xades-b-lt` | B-T + `xades:CertificateValues` + `xades:RevocationValues` | + `crls:` and/or `ocsp_responses:`, plus `chain:` |
| `xades-b-lta` | B-LT + `xades:ArchiveTimeStamp` | + `archive_timestamp_provider:` |

Profiles are cumulative (`B-LTA ⊃ B-LT ⊃ B-T ⊃ B-B`). Signing at a
profile always includes the prerequisites from lower profiles.

### Timestamp providers

`timestamp_provider:` and `archive_timestamp_provider:` are callables
receiving the exact octets to be timestamped and returning the DER bytes
of an RFC 3161 `TimeStampToken` (obtained from a TSA by the caller).

```ruby
result = Moxml::Signature::XAdES.sign(
  context: ctx, document: doc, key: signing_key,
  certificate: signer_cert, chain: [intermediate, root],
  profile: :xades_b_lt,
  timestamp_provider: ->(data) { my_tsa.token(data) },
  crls: [issuer_crl],
)
```

* `SignatureTimeStamp` covers the canonicalized `ds:SignatureValue`
  element. The canonicalization method is recorded in the
  timestamp's `ds:CanonicalizationMethod` child (same as the signature's
  `CanonicalizationMethod`, default exclusive C14N 1.0).
* `ArchiveTimeStamp` covers the concatenation of the canonicalized
  `ds:SignatureValue`, every `xades:SignatureTimeStamp`, and any
  pre-existing `xades:ArchiveTimeStamp` elements.
* `SignatureTimeStamp`, `SigAndRefsTimeStamp`, `RefsOnlyTimeStamp` and
  `ArchiveTimeStamp` are all modelled, serialized and parsed.
  `ArchiveTimeStamp` is emitted in the EN 319 132-1 XAdES 1.3.2
  namespace (`{http://uri.etsi.org/01903/v1.3.2#}ArchiveTimeStamp`) and
  parsed in both 1.3.2 and 1.4.1 namespaces.

### Validation data (B-LT)

`xades:CertificateValues` contains the signing certificate plus `chain:`
certificates by default; override with `validation_certificates:`
(certificate objects or PEM/DER). `xades:RevocationValues` carries
`xades:CRLValues/xades:EncapsulatedCRLValue` and
`xades:OCSPValues/xades:EncapsulatedOCSPValue` from the injected
`crls:` (OpenSSL CRLs or DER) and `ocsp_responses:` (OpenSSL OCSP
responses or DER). At least one CRL or OCSP response is required.

## Verification and profile reporting

`verify` never raises on tampered input; failures are reported in the
result:

```ruby
verification.valid?                       # Boolean
verification.detected_profile             # :xades_b_b / :xades_b_t / :xades_b_lt / :xades_b_lta / nil
verification.profile_label                # "XAdES-B-B" ...
verification.requested_profile_label      # when profile: was given
verification.profile_satisfied?(:xades_b_t)
verification.signature_valid?             # SignatureValue
verification.references_valid?            # all Reference digests
verification.signed_properties_valid?     # SignedProperties reference + binding + Target + SigningTime
verification.signing_certificate_valid?   # SigningCertificateV2 digests/IssuerSerialV2 vs certificates
verification.signature_timestamp_valid?   # SignatureTimeStamp imprint (and TSA signature if supplied)
verification.validation_data_valid?       # CertificateValues/RevocationValues parse
verification.archive_timestamp_valid?     # ArchiveTimeStamp imprint (and TSA signature if supplied)
verification.timestamp_results            # array of TimestampVerification
verification.archive_timestamp_results
verification.errors                       # human-readable failures
verification.summary                      # Hash of the above
```

`detected_profile` is the highest profile whose checks all pass. When
`profile:` is given, `valid?` additionally requires the detected level to
be at least the requested one and reports
`"XAdES-B-… not satisfied (detected …)"` otherwise.

### Timestamp token verification

`xades:EncapsulatedTimeStamp` is parsed as a CMS `SignedData` carrying a
TSTInfo (`xades/timestamp_token.rb`):

* `TimestampToken.parse(der)` exposes `policy`, `digest_name`,
  `hashed_message`, `serial_number`, `gen_time`.
* `message_imprint_valid?(data)` re-hashes `data` and compares the
  message imprint — always checked, without any network or TSA trust.
* `signature_valid?(tsa_certificates)` verifies the CMS signature
  against caller-supplied TSA certificates. Supply them via
  `tsa_certificates:`; when absent, the timestamp's `signature_valid?`
  is `nil` ("not checked") and only the imprint is enforced.

An untrusted TSA certificate or a corrupted CMS signature fails the
timestamp check when `tsa_certificates:` is supplied.

### Tamper detection

* Payload or `SignedProperties` changes break the Reference digests
  (`references_valid? == false`).
* `SignatureValue` changes fail `signature_valid?`.
* A `QualifyingProperties/@Target` mismatch fails
  `signed_properties_valid?`.
* The `SignedProperties` Reference must resolve to the exact
  `xades:SignedProperties` element inside `QualifyingProperties`
  (canonical comparison), preventing wrapping attacks.
* A timestamp token over different data fails the imprint check.
* Malformed embedded certificates, CRLs or OCSP responses fail
  `validation_data_valid?`.

## Models and serialization

`Moxml::Signature::XAdES::Model`: `QualifyingProperties`,
`SignedProperties`, `SignedSignatureProperties`, `SigningCertificateV2`,
`Cert`, `CertDigest`, `UnsignedProperties`,
`UnsignedSignatureProperties`, `SignatureTimeStamp`,
`SigAndRefsTimeStamp`, `RefsOnlyTimeStamp`, `ArchiveTimeStamp`,
`CertificateValues`, `RevocationValues`.

`XAdES::Serializer` builds the XML with moxml primitives;
`XAdES::Parser` reads it back (namespace URI matching, prefix-agnostic).

```ruby
qp = Moxml::Signature::XAdES::Parser.new(context: ctx)
  .parse_qualifying_properties(qp_element)
```

## Archive digest renewal (`RenewedDigestsV2`)

For long-lived archives whose signed `ds:Manifest` references detached
objects, `XAdES.renew_digests` adds an unsigned
`xades141:RenewedDigestsV2` element (ETSI EN 319 132-1 clause 5.5.3,
XAdES 1.4.1 namespace) without changing the original signature or
timestamps:

```ruby
model = Moxml::Signature::XAdES.renew_digests(
  context: ctx, document: doc,
  digest_method: "http://www.w3.org/2007/05/xmldsig-more#sha3-256",
  resolver: ->(uri) { detached_objects.fetch(uri) },
)
check = Moxml::Signature::XAdES.verify_renewed_digests(
  context: ctx, document: doc, resolver: ->(uri) { detached_objects.fetch(uri) }
)
check.valid? # => true
```

The renewal computes `NewSDODigestValue` (detached object after
reference processing) and `OriginalRefDigest` (canonicalized
Manifest `ds:Reference`) under the new digest algorithm. No network
access is performed; detached objects come from the caller's resolver.
See `docs/signature/post-quantum.md`.
