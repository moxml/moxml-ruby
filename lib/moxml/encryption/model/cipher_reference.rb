# frozen_string_literal: true

module Moxml
  module Encryption
    module Model
      # xenc:CipherReference. `transforms` is an array of algorithm URIs
      # (or Moxml::Signature::Model::Transform instances) applied to the
      # dereferenced octets.
      class CipherReference
        attr_accessor :uri, :transforms

        def initialize(uri:, transforms: [])
          @uri = uri
          @transforms = Array(transforms)
        end
      end
    end
  end
end
