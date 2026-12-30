# frozen_string_literal: true

module Moxml
  module Signature
    module XAdES
      # ETSI EN 319 132-1 baseline profile levels.
      module Profile
        B_B = :xades_b_b
        B_T = :xades_b_t
        B_LT = :xades_b_lt
        B_LTA = :xades_b_lta

        LEVELS = {
          B_B => 0,
          B_T => 1,
          B_LT => 2,
          B_LTA => 3,
        }.freeze

        LABELS = {
          B_B => "XAdES-B-B",
          B_T => "XAdES-B-T",
          B_LT => "XAdES-B-LT",
          B_LTA => "XAdES-B-LTA",
        }.freeze

        ALIASES = {
          "xades-b-b" => B_B, "b-b" => B_B, "bb" => B_B,
          "xades-bb" => B_B, "basic" => B_B,
          "xades-b-t" => B_T, "b-t" => B_T, "bt" => B_T,
          "xades-bt" => B_T,
          "xades-b-lt" => B_LT, "b-lt" => B_LT, "blt" => B_LT,
          "xades-blt" => B_LT,
          "xades-b-lta" => B_LTA, "b-lta" => B_LTA, "blta" => B_LTA,
          "xades-blta" => B_LTA
        }.freeze

        class << self
          def normalize(value)
            return value if LEVELS.key?(value)

            key = value.to_s.strip.downcase.tr("_", "-")
            ALIASES[key] ||
              raise(ProfileError,
                    "unknown XAdES baseline profile #{value.inspect}; " \
                    "expected one of xades-b-b, xades-b-t, xades-b-lt, " \
                    "xades-b-lta")
          end

          def label(level)
            LABELS.fetch(level)
          end

          def at_least?(actual, required)
            LEVELS.fetch(actual) >= LEVELS.fetch(required)
          end

          # Highest level whose required features are satisfied, given a
          # hash of booleans: { b_b:, b_t:, b_lt:, b_lta: }.
          def detect(satisfied)
            return B_LTA if satisfied[B_LTA]
            return B_LT if satisfied[B_LT]
            return B_T if satisfied[B_T]
            return B_B if satisfied[B_B]

            nil
          end
        end
      end
    end
  end
end
