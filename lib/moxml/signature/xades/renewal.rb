# frozen_string_literal: true

require "openssl"

module Moxml
  module Signature
    module XAdES
      # XAdES archive digest renewal (ETSI EN 319 132-1 clause 5.5.3,
      # xades:RenewedDigestsV2 in the XAdES 1.4.1 namespace).
      #
      # A long-lived archive can add a RenewedDigestsV2 unsigned property
      # carrying a newer digest algorithm for detached objects protected
      # by a signed ds:Manifest, without invalidating the original
      # signature. For each ds:Reference inside the signed Manifest:
      #
      #   NewSDODigestValue = digest(new algorithm, detached object after
      #                       reference processing/transforms)
      #   OriginalRefDigest = digest(new algorithm, canonicalized
      #                       ds:Reference element)
      #
      # No network access is ever performed: detached objects come from a
      # caller-supplied resolver (Hash/Proc/Method).
      module Renewal
        DEFAULT_C14N = "http://www.w3.org/2001/10/xml-exc-c14n#"
        DEFAULT_DIGEST = "http://www.w3.org/2001/04/xmlenc#sha256"

        EntryResult = Struct.new(
          :uri, :original_ref_digest, :new_sd_digest_value,
          :reference_matched, :digest_matched,
          keyword_init: true
        ) do
          def valid?
            reference_matched == true && digest_matched == true
          end
        end

        VerificationResult = Struct.new(
          :valid, :entries, :errors, keyword_init: true # rubocop:disable Lint/StructNewOverride -- the verification entry list
        ) do
          def valid?
            valid == true
          end
        end

        module_function

        # Compute and add a RenewedDigestsV2 unsigned property to the
        # target signature in `document`. Returns the model.
        def add_renewed_digests_v2(context:, document:, digest_method: DEFAULT_DIGEST,
                                   canonicalization_method: DEFAULT_C14N,
                                   id: nil, resolver: nil,
                                   signature_id: nil)
          doc = document.is_a?(String) ? context.parse(document) : document
          signature_el = locate_signature(doc, signature_id)
          unless signature_el
            raise MalformedSignatureError, "no ds:Signature element found"
          end

          model = build_model(
            context: context, document: doc,
            digest_method: digest_method,
            canonicalization_method: canonicalization_method,
            id: id, resolver: resolver, signature_id: signature_el["Id"]
          )
          append_model(context: context, document: doc,
                       signature_el: signature_el, model: model)
          model
        end

        # Compute a RenewedDigestsV2 model without mutating the document.
        def build_model(context:, document:, digest_method: DEFAULT_DIGEST,
                        canonicalization_method: DEFAULT_C14N, id: nil,
                        resolver: nil, signature_id: nil)
          doc = document.is_a?(String) ? context.parse(document) : document
          signature_el = locate_signature(doc, signature_id)
          unless signature_el
            raise MalformedSignatureError, "no ds:Signature element found"
          end

          validate_methods!(digest_method, canonicalization_method)
          manifests = signed_manifests(doc, signature_el)
          if manifests.empty?
            raise MalformedSignatureError,
                  "signature has no signed ds:Manifest to renew"
          end

          values = manifests.flat_map do |manifest|
            reference_elements(manifest).map do |ref_el|
              recompute_entry(context: context, document: doc,
                              signature_el: signature_el, ref_el: ref_el,
                              digest_method: digest_method,
                              canonicalization_method: canonicalization_method,
                              resolver: resolver)
            end
          end
          if values.empty?
            raise MalformedSignatureError,
                  "signed ds:Manifest contains no ds:Reference"
          end

          Model::RenewedDigestsV2.new(
            id: id,
            canonicalization_method: canonicalization_method,
            digest_method: digest_method,
            values: values,
          )
        end

        # Verify every RenewedDigestsV2 property present in the target
        # signature. `resolver` supplies detached object bytes (Hash of
        # URI => bytes or Proc/Method URI => bytes); same-document
        # references resolve without it.
        def verify(context:, document:, signature_id: nil, resolver: nil)
          doc = document.is_a?(String) ? context.parse(document) : document
          signature_el = locate_signature(doc, signature_id)
          unless signature_el
            return VerificationResult.new(
              valid: false, entries: [],
              errors: ["no ds:Signature element found"]
            )
          end

          parser = Parser.new(context: context)
          qp_el = parser.find_qualifying_properties(signature_el)
          qp = qp_el ? parser.parse_qualifying_properties(qp_el) : nil
          usp = qp&.unsigned_properties&.unsigned_signature_properties
          renewals = usp&.renewed_digests_v2 || []
          if renewals.empty?
            return VerificationResult.new(valid: true, entries: [], errors: [])
          end

          manifests = signed_manifests(doc, signature_el)
          ref_els = manifests.flat_map { |m| reference_elements(m) }
          errors = []
          entries = []
          seen = {}

          if ref_els.empty?
            errors << "signature has no signed ds:Manifest references to renew"
          end

          renewals.each do |renewal|
            begin
              validate_methods!(renewal.digest_method,
                                renewal.canonicalization_method)
            rescue SignatureError => e
              errors << e.message
              next
            end

            renewal.values.each do |value| # rubocop:disable Style/HashEachMethods -- RenewedDigestsV2#values, not a Hash
              match, match_error = match_reference(
                context: context, ref_els: ref_els, value: value,
                digest_method: renewal.digest_method,
                canonicalization_method: renewal.canonicalization_method
              )
              if match_error
                errors << match_error
                entries << EntryResult.new(
                  uri: nil,
                  original_ref_digest: value.original_ref_digest,
                  new_sd_digest_value: value.new_sd_digest_value,
                  reference_matched: false, digest_matched: false
                )
                next
              end

              if seen[match["index"]]
                errors << "duplicate RenewedDigestsV2 entry for #{match['uri'].inspect}"
                entries << EntryResult.new(
                  uri: match["uri"],
                  original_ref_digest: value.original_ref_digest,
                  new_sd_digest_value: value.new_sd_digest_value,
                  reference_matched: false, digest_matched: false
                )
                next
              end
              seen[match["index"]] = true

              begin
                computed = compute_reference_digest(
                  context: context, document: doc,
                  signature_el: signature_el, ref_el: match["element"],
                  digest_method: renewal.digest_method, resolver: resolver
                )
                digest_ok = secure_compare_base64?(
                  computed, value.new_sd_digest_value
                )
                unless digest_ok
                  errors << "NewSDODigestValue mismatch for #{match['uri'].inspect}"
                end
                entries << EntryResult.new(
                  uri: match["uri"],
                  original_ref_digest: value.original_ref_digest,
                  new_sd_digest_value: value.new_sd_digest_value,
                  reference_matched: true, digest_matched: digest_ok
                )
              rescue SignatureError => e
                errors << "cannot verify #{match['uri'].inspect}: #{e.message}"
                entries << EntryResult.new(
                  uri: match["uri"],
                  original_ref_digest: value.original_ref_digest,
                  new_sd_digest_value: value.new_sd_digest_value,
                  reference_matched: true, digest_matched: false
                )
              end
            end
          end

          ref_els.each_with_index do |el, index|
            next if seen[index]

            errors << "signed Manifest Reference #{el['URI'].inspect} has no RenewedDigestsV2 entry"
          end

          VerificationResult.new(
            valid: errors.empty? && entries.all?(&:valid?),
            entries: entries,
            errors: errors,
          )
        rescue SignatureError, MalformedSignatureError, ArgumentError => e
          VerificationResult.new(valid: false, entries: [],
                                 errors: [e.message])
        end

        # ---- internals -------------------------------------------------

        def locate_signature(document, signature_id)
          xpath = "//ds:Signature"
          signatures = document.xpath(xpath, "ds" => DSIG_NS)
            .grep(::Moxml::Element)
          if signature_id
            signatures.find { |el| el["Id"] == signature_id }
          else
            parser = Parser.new(context: document.context)
            signatures.find { |el| parser.find_qualifying_properties(el) } ||
              signatures.first
          end
        end

        def validate_methods!(digest_method, canonicalization_method)
          Algorithms.lookup(:digest, digest_method)
          Algorithms.lookup(:canonicalization, canonicalization_method)
        end

        # ds:Manifest elements covered by a SignedInfo Reference of the
        # target signature (directly, or as descendants of the referenced
        # ds:Object).
        def signed_manifests(document, signature_el)
          signed_info = find_child(signature_el, "SignedInfo", DSIG_NS)
          return [] unless signed_info

          resolver = ReferenceResolver.new(context: document.context,
                                           document: document)
          seen = []
          reference_elements(signed_info).each do |ref_el|
            uri = ref_el["URI"].to_s
            next unless uri.empty? || uri.start_with?("#")

            begin
              target = resolver.resolve(uri)
            rescue MalformedSignatureError
              next
            end
            next unless target.is_a?(::Moxml::Element)

            if target.name == "Manifest" && target.namespace_uri == DSIG_NS
              seen << target
            else
              target.xpath(".//ds:Manifest", "ds" => DSIG_NS)
                .grep(::Moxml::Element).each { |m| seen << m }
            end
          end
          seen.uniq(&:to_xml)
        end

        def reference_elements(parent)
          find_children(parent, "Reference", DSIG_NS)
        end

        def recompute_entry(context:, document:, signature_el:, ref_el:,
                            digest_method:, canonicalization_method:,
                            resolver:)
          original = digest_base64(
            digest_method,
            canonicalize_element(context, ref_el, canonicalization_method),
          )
          new_digest = compute_reference_digest(
            context: context, document: document, signature_el: signature_el,
            ref_el: ref_el, digest_method: digest_method, resolver: resolver
          )
          Model::RecomputedDigestValue.new(
            new_sd_digest_value: new_digest,
            original_ref_digest: original,
          )
        end

        def compute_reference_digest(context:, document:, signature_el:, ref_el:,
                                     digest_method:, resolver:)
          uri = ref_el["URI"].to_s
          input = resolve_reference_input(
            context: context, document: document, uri: uri, resolver: resolver,
          )
          model_ref = reference_model(context, ref_el)
          pipeline = TransformPipeline.new(
            context: context, signature_element: signature_el,
          )
          transformed = pipeline.apply(input, model_ref.transforms)
          octets = pipeline.to_octets(transformed, model_ref)
          digest_base64(digest_method, octets.to_s.b)
        end

        def resolve_reference_input(context:, document:, uri:, resolver:)
          if uri.empty? || uri.start_with?("#")
            return ReferenceResolver.new(context: context, document: document)
                .resolve(uri)
          end

          if resolver.nil?
            raise MalformedSignatureError,
                  "detached reference #{uri.inspect} requires a resolver"
          end

          value = case resolver
                  when Hash
                    resolver.fetch(uri) do
                      raise MalformedSignatureError,
                            "resolver has no entry for #{uri.inspect}"
                    end
                  when Proc, Method
                    resolver.call(uri)
                  else
                    raise ArgumentError,
                          "resolver must be a Hash, Proc or Method"
                  end
          if value.nil?
            raise MalformedSignatureError,
                  "resolver returned nil for #{uri.inspect}"
          end

          value.to_s.b
        end

        def reference_model(_context, ref_el)
          transforms_el = find_child(ref_el, "Transforms", DSIG_NS)
          transforms = []
          if transforms_el
            transforms = find_children(transforms_el, "Transform", DSIG_NS)
              .map do |t|
                xpaths = find_children(t, "XPath", DSIG_NS).map(&:text)
                ::Moxml::Signature::Model::Transform.new(
                  algorithm: t["Algorithm"],
                  parameters: xpaths.empty? ? {} : { xpaths: xpaths },
                )
              end
          end
          digest_el = find_child(ref_el, "DigestMethod", DSIG_NS)
          ::Moxml::Signature::Model::Reference.new(
            id: ref_el["Id"],
            uri: ref_el["URI"],
            type: ref_el["Type"],
            transforms: if transforms.empty?
                          nil
                        else
                          ::Moxml::Signature::Model::Transforms.new(transforms: transforms)
                        end,
            digest_method: digest_el &&
              ::Moxml::Signature::Model::DigestMethod.new(
                algorithm: digest_el["Algorithm"],
              ),
            digest_value: find_child(ref_el, "DigestValue", DSIG_NS)&.text || "",
          )
        end

        def match_reference(context:, ref_els:, value:, digest_method:,
                            canonicalization_method:)
          matches = []
          ref_els.each_with_index do |el, index|
            original = digest_base64(
              digest_method,
              canonicalize_element(context, el, canonicalization_method),
            )
            if original == value.original_ref_digest
              matches << [index, el]
            end
          end
          if matches.empty?
            return [nil,
                    "OriginalRefDigest #{value.original_ref_digest.inspect} " \
                    "matches no signed Manifest Reference"]
          end
          if matches.length > 1
            return [nil,
                    "OriginalRefDigest #{value.original_ref_digest.inspect} " \
                    "is ambiguous (#{matches.length} References)"]
          end

          index, element = matches.first
          [{
            "index" => index,
            "uri" => element["URI"],
            "element" => element,
          }, nil]
        end

        def append_model(context:, document:, signature_el:, model:)
          parser = Parser.new(context: context)
          qp_el = parser.find_qualifying_properties(signature_el)
          unless qp_el
            raise MalformedSignatureError,
                  "signature has no xades:QualifyingProperties"
          end

          usp_el = find_usp_el(qp_el)
          unless usp_el
            serializer = Serializer.new(context: context)
            usp_el = serializer.append_unsigned_signature_properties(
              qp_el, document
            )
          end
          serializer = Serializer.new(context: context)
          usp_el.add_child(
            serializer.build_unsigned_signature_property(model, document),
          )
          model
        end

        def find_usp_el(qp_el)
          unsigned = find_child(qp_el, "UnsignedProperties", XADES_NS)
          find_child(unsigned, "UnsignedSignatureProperties", XADES_NS)
        end

        def canonicalize_element(_context, element, c14n_uri)
          Algorithms.lookup(:canonicalization, c14n_uri)
            .new(identifier_uri: c14n_uri)
            .canonicalize(element)
        end

        def digest_base64(digest_uri, bytes)
          Algorithms.lookup(:digest, digest_uri).new
            .digest_base64(bytes.to_s.b)
        end

        def secure_compare_base64?(left, right)
          return false if left.nil? || right.nil?

          a = left.to_s.strip.b
          b = right.to_s.strip.b
          return false unless a.bytesize == b.bytesize

          OpenSSL.fixed_length_secure_compare(a, b)
        end

        def find_child(parent, local_name, namespace_uri)
          return nil unless parent

          parent.children.find do |node|
            node.is_a?(::Moxml::Element) &&
              node.name == local_name &&
              node.namespace_uri == namespace_uri
          end
        end

        def find_children(parent, local_name, namespace_uri)
          return [] unless parent

          parent.children.select do |node|
            node.is_a?(::Moxml::Element) &&
              node.name == local_name &&
              node.namespace_uri == namespace_uri
          end
        end
      end
    end
  end
end
