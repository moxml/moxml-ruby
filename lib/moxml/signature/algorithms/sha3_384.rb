# frozen_string_literal: true

module Moxml
  module Signature
    module Algorithms
      # rubocop:disable-next Naming/ClassAndModuleCamelCase -- SHA-3 names are standard
      class SHA3_384 < DigestBase
        identifier "http://www.w3.org/2007/05/xmldsig-more#sha3-384"
        digest_bits 384
        openssl_digest_name "SHA3-384"
      end
    end
  end
end
