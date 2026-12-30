# frozen_string_literal: true

module Moxml
  module Encryption
    module Algorithms
      # Base class for symmetric key wrap algorithms (RFC 3394).
      class KeyWrapBase
        class << self
          def identifier(uri)
            @identifier_uris = ((@identifier_uris || []) + [uri]).freeze
            Algorithms.register(:key_wrap, uri, self)
          end

          def identifier_uris
            @identifier_uris || [].freeze
          end
        end

        attr_reader :identifier_uri

        def initialize(identifier_uri:)
          @identifier_uri = identifier_uri
        end

        def key_bytes
          self.class::KEY_BYTES.fetch(@identifier_uri) do
            raise UnknownAlgorithm.new(:key_wrap, @identifier_uri)
          end
        end

        def wrap(_key, _kek)
          raise NotImplementedError, "#{self.class} must implement #wrap"
        end

        def unwrap(_wrapped, _kek)
          raise NotImplementedError, "#{self.class} must implement #unwrap"
        end
      end
    end
  end
end
