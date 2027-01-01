# frozen_string_literal: true

module Moxml
  module Introspection
    # Schematron introspection (moxml#1004): a compiled ISO/IEC
    # 19757-3 schema as Schema IR v1 — query binding, XPath version,
    # phases, namespace bindings and the pattern/rule/assert structure
    # with structured message parts.
    module SchematronIntrospector
      module_function

      def introspect(source, context: nil)
        compiled = Moxml::Schematron.compile(source, context: context).compiled
        schema = {
          "query_binding" => compiled.query_binding,
          "xpath_version" => compiled.xpath_version,
          "default_phase" => compiled.default_phase,
          "phases" => compiled.phases,
          "namespaces" => compiled.namespaces,
          "patterns" => compiled.patterns.map { |pattern| pattern(pattern) },
        }.compact
        Introspection.envelope(
          "schematron",
          schema: schema,
          dialect: Moxml::Schematron::SCHEMATRON_NS,
        )
      end

      def pattern(pattern)
        {
          "id" => pattern.id,
          "role" => pattern.role,
          "documents" => pattern.documents,
          "rules" => pattern.rules.map { |rule| rule(rule) },
        }.compact
      end

      def rule(rule)
        {
          "id" => rule.id,
          "context" => rule.context,
          "flag" => rule.flag,
          "role" => rule.role,
          "abstract" => (true if rule.abstract),
          "asserts" => rule.assertions.map { |item| assertion(item) },
        }.compact
      end

      def assertion(assertion)
        {
          "kind" => assertion.kind.to_s,
          "id" => assertion.id,
          "role" => assertion.role,
          "flag" => assertion.flag,
          "test" => assertion.test,
          "message" => message_parts(assertion.message),
        }.compact
      end

      def message_parts(parts)
        Array(parts).map do |part|
          kind, value = part
          case kind
          when :text then { "kind" => "text", "text" => value.to_s }
          when :value_of then { "kind" => "value_of", "select" => value }
          when :name then { "kind" => "name", "select" => value }.compact
          else { "kind" => kind.to_s, "value" => value }
          end
        end
      end
    end
  end
end
