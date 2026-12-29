# frozen_string_literal: true

require "json"

# Loader and helpers for the untrusted-document profile attack corpus
# (conformance/attack-corpus.json). The same JSON file is mirrored to
# moxml-testsuite as language-neutral data.
module AttackCorpus
  PATH = File.expand_path("../../conformance/attack-corpus.json", __dir__)

  ERROR_CLASSES = {
    "doctype_forbidden" => "Moxml::DoctypeForbiddenError",
    "external_entity" => "Moxml::ExternalEntityError",
    "entity_limit" => "Moxml::EntityLimitError",
    "depth_limit" => "Moxml::DepthLimitError",
    "invalid_encoding" => "Moxml::InvalidEncodingError",
    "undefined_entity" => "Moxml::UndefinedEntityError",
    "unbound_prefix" => "Moxml::UnboundPrefixError",
    "duplicate_attribute" => "Moxml::DuplicateAttributeError",
    "namespace_violation" => "Moxml::NamespaceViolationError",
  }.freeze

  module_function

  def document
    @document ||= JSON.parse(File.read(PATH))
  end

  def cases
    document.fetch("cases")
  end

  def input_for(test_case)
    if (hex = test_case["input_hex"])
      [hex].pack("H*")
    else
      test_case.fetch("input").dup
    end
  end

  def policy_options(test_case)
    overrides = (test_case["policy"] || {}).each_with_object({}) do |(key, value), out|
      out[key.to_sym] = value
    end
    { policy: :untrusted }.merge(overrides)
  end

  def error_class_for(reason)
    name = ERROR_CLASSES.fetch(reason) do
      raise ArgumentError, "unknown attack-corpus reason: #{reason.inspect}"
    end
    Object.const_get(name)
  end

  # Every adapter that loads in this environment.
  def adapters
    @adapters ||= Moxml::Adapter::AVAILABLE_ADAPTERS.select do |name|
      Moxml::Adapter.load(name)
      true
    rescue StandardError, LoadError
      false
    end
  end

  # Observable snapshot shared by the allow rows (no engine wrappers).
  def snapshot(doc)
    root = doc.root
    {
      root_name: root&.name,
      element_count: element_count(root),
      attribute_count: root ? root.attributes.size : 0,
      text_length: root ? root.text.to_s.length : 0,
    }
  end

  def element_count(node)
    return 0 unless node

    1 + node.children.select(&:element?).sum { |child| element_count(child) }
  end
end
