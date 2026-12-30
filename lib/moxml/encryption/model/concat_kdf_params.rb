# frozen_string_literal: true

module Moxml
  module Encryption
    module Model
      # xenc11:ConcatKDFParams. The five hexBinary attributes are kept
      # exactly as they appear on the wire (the XML Encryption 1.1
      # padding-bits-octet encoding); ConcatKdf decodes them.
      class ConcatKDFParams
        attr_accessor :algorithm_id, :party_u_info, :party_v_info,
                      :supp_pub_info, :supp_priv_info, :digest_method

        def initialize(algorithm_id: nil, party_u_info: nil,
                       party_v_info: nil, supp_pub_info: nil,
                       supp_priv_info: nil, digest_method: nil)
          @algorithm_id = algorithm_id
          @party_u_info = party_u_info
          @party_v_info = party_v_info
          @supp_pub_info = supp_pub_info
          @supp_priv_info = supp_priv_info
          @digest_method = digest_method
        end
      end
    end
  end
end
