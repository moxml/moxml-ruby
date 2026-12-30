# frozen_string_literal: true

module Moxml
  module Encryption
    class Error < ::Moxml::Error; end

    class EncryptionError < Error; end

    class DecryptionError < EncryptionError; end

    class EncryptionKeyError < EncryptionError; end

    class CipherReferenceError < DecryptionError; end

    class UnknownAlgorithm < EncryptionError
      attr_reader :category, :uri

      def initialize(category, uri)
        @category = category
        @uri = uri
        super("Unknown XML Encryption #{category} algorithm: #{uri}")
      end
    end
  end
end
