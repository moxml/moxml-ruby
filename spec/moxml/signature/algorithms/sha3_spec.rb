# frozen_string_literal: true

require "spec_helper"
require "moxml/signature"
require "openssl"

RSpec.describe "SHA-3 digest algorithms" do
  {
    "http://www.w3.org/2007/05/xmldsig-more#sha3-224" => "SHA3-224",
    "http://www.w3.org/2007/05/xmldsig-more#sha3-256" => "SHA3-256",
    "http://www.w3.org/2007/05/xmldsig-more#sha3-384" => "SHA3-384",
    "http://www.w3.org/2007/05/xmldsig-more#sha3-512" => "SHA3-512",
  }.each do |uri, openssl_name|
    it "computes #{openssl_name} for #{uri}" do
      algo = Moxml::Signature::Algorithms.lookup(:digest, uri).new
      expect(algo.digest("abc")).to eq(OpenSSL::Digest.digest(openssl_name,
                                                              "abc"))
    end
  end

  it "reports the digest bit length" do
    klass = Moxml::Signature::Algorithms.lookup(
      :digest, "http://www.w3.org/2007/05/xmldsig-more#sha3-384"
    )
    expect(klass.digest_size_bits).to eq(384)
  end
end
