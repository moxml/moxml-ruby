# frozen_string_literal: true

require "spec_helper"
require "json"
require "openssl"

RSpec.describe "signature and encryption test vectors" do
  let(:vectors) do
    path = File.expand_path(
      "../../../docs/signature/vectors/signature-encryption-vectors.json",
      __dir__,
    )
    JSON.parse(File.read(path))
  end

  it "pins the signature digest, method and XML vectors" do
    failures = []
    vectors["families"]["signature"].each do |row|
      failures.concat(signature_failures(row))
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    expect(failures).to be_empty, "signature vector failures:\n#{failures.join("\n")}"
  end

  it "pins the encryption decrypt, key-wrap and ConcatKDF vectors" do
    failures = []
    vectors["families"]["encryption"].each do |row|
      failures.concat(encryption_failures(row))
    rescue StandardError => e
      failures << "#{row['id']}: errored #{e.class}: #{e.message.lines.first}"
    end
    expect(failures).to be_empty, "encryption vector failures:\n#{failures.join("\n")}"
  end

  def signature_failures(row)
    case row["kind"]
    when "digest" then signature_digest_failures(row)
    when "signature_method" then signature_method_failures(row)
    when "xml_signature" then xml_signature_failures(row)
    else ["#{row['id']}: unknown kind #{row['kind'].inspect}"]
    end
  end

  def signature_digest_failures(row)
    algo = Moxml::Signature::Algorithms.lookup(:digest, row["algorithm"]).new
    got = algo.digest_base64(row["input"])
    return [] if got == row["digest_base64"]

    ["#{row['id']}: digest got #{got.inspect}, want #{row['digest_base64'].inspect}"]
  end

  def signature_method_failures(row)
    algo = Moxml::Signature::Algorithms.lookup(
      :signature_method, row["algorithm"]
    ).new(identifier_uri: row["algorithm"])
    key = OpenSSL::PKey.read(row["public_key_pem"])
    signature = Moxml::Signature.decode64(row["signature_base64"])
    failures = []
    got = algo.verify(row["message"], key, signature)
    unless got == row["valid"]
      failures << "#{row['id']}: verify got #{got.inspect}, want #{row['valid']}"
    end
    wrong = algo.verify(row["wrong_message"], key, signature)
    unless wrong == row["wrong_valid"]
      failures << "#{row['id']}: wrong message got #{wrong.inspect}, " \
                  "want #{row['wrong_valid']}"
    end
    failures
  end

  def xml_signature_failures(row)
    ctx = Moxml.new
    key = OpenSSL::PKey.read(row["key_pem"])
    got = Moxml::Signature.verify(
      context: ctx, document: ctx.parse(row["xml"]), key: key,
    ).valid?
    return [] if got == row["valid"]

    ["#{row['id']}: valid got #{got.inspect}, want #{row['valid'].inspect}"]
  end

  def encryption_failures(row)
    case row["kind"]
    when "decrypt" then encryption_decrypt_failures(row)
    when "key_wrap" then encryption_key_wrap_failures(row)
    when "concat_kdf" then encryption_concat_kdf_failures(row)
    else ["#{row['id']}: unknown kind #{row['kind'].inspect}"]
    end
  end

  def encryption_decrypt_failures(row)
    key = if row["key_hex"]
            [row["key_hex"]].pack("H*")
          else
            OpenSSL::PKey.read(row["key_pem"])
          end
    got = Moxml::Encryption.decrypt(row["xml"], key: key)
    return [] if got == row["plaintext"]

    ["#{row['id']}: plaintext got #{got.inspect}, want #{row['plaintext'].inspect}"]
  end

  def encryption_key_wrap_failures(row)
    algo = Moxml::Encryption::Algorithms.lookup(
      :key_wrap, row["algorithm"]
    ).new(identifier_uri: row["algorithm"])
    wrapped = algo.wrap(
      [row["key_hex"]].pack("H*"), [row["kek_hex"]].pack("H*")
    )
    got = Moxml::Signature.encode64(wrapped)
    return [] if got == row["wrapped_base64"]

    ["#{row['id']}: wrapped got #{got.inspect}, want #{row['wrapped_base64'].inspect}"]
  end

  def encryption_concat_kdf_failures(row)
    params = Moxml::Encryption::Model::ConcatKDFParams.new(
      algorithm_id: row["algorithm_id"],
      party_u_info: row["party_u_info"],
      party_v_info: row["party_v_info"],
      supp_pub_info: row["supp_pub_info"],
      digest_method: row["digest_method"],
    )
    uri = row["algorithm"]
    kdf = Moxml::Encryption::Algorithms.lookup(:key_derivation, uri)
      .new(identifier_uri: uri)
    derived = kdf.derive(
      shared_secret: [row["shared_secret_hex"]].pack("H*"),
      key_length: row["key_length"],
      params: params,
    )
    got = derived.unpack1("H*")
    return [] if got == row["derived_hex"]

    ["#{row['id']}: derived got #{got}, want #{row['derived_hex']}"]
  end
end
