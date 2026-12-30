# frozen_string_literal: true

module Moxml
  module Encryption
    module Model
      # xenc:ReferenceList — DataReference / KeyReference entries.
      class ReferenceList
        attr_accessor :data_references, :key_references

        def initialize(data_references: [], key_references: [])
          @data_references = Array(data_references)
          @key_references = Array(key_references)
        end
      end
    end
  end
end
