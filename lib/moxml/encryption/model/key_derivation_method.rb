# frozen_string_literal: true

module Moxml
  module Encryption
    module Model
      # xenc11:KeyDerivationMethod. For ConcatKDF it carries
      # ConcatKDFParams.
      class KeyDerivationMethod
        attr_accessor :algorithm, :concat_kdf_params

        def initialize(algorithm:, concat_kdf_params: nil)
          @algorithm = algorithm
          @concat_kdf_params = concat_kdf_params
        end
      end
    end
  end
end
