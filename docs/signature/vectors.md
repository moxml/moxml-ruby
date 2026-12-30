# Signature and encryption test vectors

`docs/signature/vectors/signature-encryption-vectors.json` holds the
fixed cross-runtime vectors for XML Signature 1.1 and XML Encryption
1.1 (issue #920). Verify/decrypt inputs are fixed so every runtime can
agree on the model answer without depending on randomized signatures or
IVs.

`spec/moxml/signature/vectors_spec.rb` loads the JSON file and checks
every row against the Ruby implementation.

## `signature` family (16 rows)

| Kind | Row shape | What is pinned |
| ---- | --------- | -------------- |
| `digest` | `algorithm`, `input`, `digest_base64` | SHA-224/256/384/512 and SHA-3 (224/256/384/512) over `"abc"` |
| `signature_method` | `algorithm`, `message`, `signature_base64`, `public_key_pem`, `valid`, `wrong_message`, `wrong_valid` | RSA-PKCS1 SHA-256, RSA-PSS SHA-256/MGF1-SHA-256, ECDSA P-256/P-384/P-521, Ed25519 verify answers |
| `xml_signature` | `xml`, `key_pem`, `valid` | Enveloped RSA-SHA256 `ds:Signature` document and its tampered variant |

## `encryption` family (6 rows)

| Kind | Row shape | What is pinned |
| ---- | --------- | -------------- |
| `decrypt` | `xml`, `key_hex` or `key_pem`, `plaintext`, `algorithm` | AES-256-GCM, AES-128-CBC, RSA-OAEP-MGF1P (encrypted key + data) and ECDH-ES decrypt results |
| `key_wrap` | `algorithm`, `kek_hex`, `key_hex`, `wrapped_base64` | RFC 3394 AES-256 KeyWrap output |
| `concat_kdf` | `shared_secret_hex`, `algorithm_id`, `party_u_info`, `party_v_info`, `supp_pub_info`, `digest_method`, `key_length`, `derived_hex` | ConcatKDF (SHA-256) derived key |

## Verifying from Ruby

```ruby
require "json"
require "openssl"

vectors = JSON.parse(
  File.read("docs/signature/vectors/signature-encryption-vectors.json")
)

digest = vectors["families"]["signature"].find { |r| r["id"] == "digest-sha3-256" }
algo = Moxml::Signature::Algorithms.lookup(:digest, digest["algorithm"]).new
algo.digest_base64(digest["input"]) == digest["digest_base64"]  # => true

cipher = vectors["families"]["encryption"].find { |r| r["id"] == "aes256-gcm-decrypt" }
Moxml::Encryption.decrypt(cipher["xml"], key: [cipher["key_hex"]].pack("H*")) ==
  cipher["plaintext"]                                          # => true
```
