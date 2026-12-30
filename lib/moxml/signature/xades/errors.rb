# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      class Error < ::Moxml::Signature::Error; end

      class TimestampError < Error; end

      class ProfileError < ArgumentError; end
    end
  end
end
