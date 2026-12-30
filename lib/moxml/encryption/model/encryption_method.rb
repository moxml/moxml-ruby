# frozen_string_literal: true

module Moxml
  module Encryption
    module Model
      # xenc:EncryptionMethod. The typed children cover the XML
      # Encryption 1.1 parameters used by the supported algorithms:
      # ds:KeySize, xenc:OAEPparams, ds:DigestMethod and xenc11:MGF.
      class EncryptionMethod
        attr_accessor :algorithm, :key_size, :digest_method, :mgf_algorithm,
                      :oaep_params

        def initialize(algorithm:, key_size: nil, digest_method: nil,
                       mgf_algorithm: nil, oaep_params: nil)
          @algorithm = algorithm
          @key_size = key_size
          @digest_method = digest_method
          @mgf_algorithm = mgf_algorithm
          @oaep_params = oaep_params
        end
      end
    end
  end
end
