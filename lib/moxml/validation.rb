# frozen_string_literal: true

require "json"
require "stringio"

module Moxml
  # Multi-schema validation runner and diagnostic renderers (JSON and
  # SARIF 2.1.0) for the vertical recipes and the `moxml-validate` CLI.
  #
  # One document may be validated against any combination of XSD, RELAX
  # NG and Schematron schemas; findings are normalized and deterministically
  # ordered so CI output and golden tests are stable.
  module Validation
    VALIDATOR_ORDER = %w[parse xsd relaxng schematron].freeze
    INVALID_KINDS = %w[
      parse-error validation-error failed-assert
    ].freeze

    # Normalized finding. +to_h+ is the Struct-provided conversion.
    Finding = Struct.new(
      :validator, :message, :path, :line, :column, :id, :role, :flag,
      :kind, :pattern, :rule, :test, :severity,
      keyword_init: true
    )

    # Validation outcome: +valid+ is false when any error-level finding is
    # present (including parse failures and failed Schematron asserts).
    Result = Struct.new(:file, :valid, :findings, keyword_init: true)

    class UsageError < Moxml::Error; end

    module_function

    # Validate +file+ (a path, or "-" for stdin) against the supplied
    # schema paths. Returns a {Result}.
    def validate(file, xsd: [], relaxng: [], schematron: [],
                 phase: nil, adapter: nil)
      context = Moxml.new(adapter)
      source, label = read_source(file)
      parsed = parse_document(context, source, label)
      return parsed if parsed.is_a?(Result)

      findings = []
      findings.concat(validate_xsd(context, parsed, xsd))
      findings.concat(validate_relaxng(context, parsed, relaxng))
      findings.concat(validate_schematron(context, parsed, schematron, phase))
      ordered = order_findings(findings)
      valid = ordered.none? do |finding|
        INVALID_KINDS.include?(finding.kind)
      end
      Result.new(file: label, valid: valid, findings: ordered)
    end

    # Parses the instance, or answers the parse-error Result.
    def parse_document(context, source, label)
      context.parse(source)
    rescue Moxml::ParseError => e
      finding = Finding.new(
        validator: "parse",
        message: e.message.to_s.lines.first.to_s.strip,
        path: nil,
        line: e.line,
        column: e.column,
        kind: "parse-error",
        severity: "error",
      )
      Result.new(file: label, valid: false, findings: [finding])
    end

    # Render a Result as a SARIF 2.1.0 Hash.
    def sarif(result)
      rules = {}
      results = result.findings.map do |finding|
        rule_id = rule_id_for(finding)
        rules[rule_id] ||= {
          "id" => rule_id,
          "name" => rule_name_for(finding),
          "shortDescription" => { "text" => rule_description_for(finding) },
          "defaultConfiguration" => { "level" => finding.severity },
        }
        entry = {
          "ruleId" => rule_id,
          "level" => finding.severity,
          "message" => { "text" => finding.message.to_s },
        }
        location = physical_location(result.file, finding)
        entry["locations"] = [location] if location
        properties = finding_properties(finding)
        entry["properties"] = properties unless properties.empty?
        entry
      end

      {
        "$schema" => "https://json.schemastore.org/sarif-2.1.0.json",
        "version" => "2.1.0",
        "runs" => [
          {
            "tool" => {
              "driver" => {
                "name" => "moxml-validate",
                "version" => Moxml::VERSION,
                "informationUri" => "https://www.moxml.org",
                "rules" => rules.values,
              },
            },
            "results" => results,
          },
        ],
      }
    end

    # Deterministic JSON string for a Result (the CLI --format json shape).
    def json(result)
      payload = {
        "file" => result.file,
        "valid" => result.valid,
        "findings" => result.findings.map do |finding|
          hash = {
            "validator" => finding.validator,
            "message" => finding.message.to_s,
            "path" => finding.path,
            "line" => finding.line,
            "column" => finding.column,
          }
          hash["id"] = finding.id if finding.id
          hash["role"] = finding.role if finding.role
          hash["flag"] = finding.flag if finding.flag
          hash["kind"] = finding.kind if finding.kind
          hash["pattern"] = finding.pattern if finding.pattern
          hash["rule"] = finding.rule if finding.rule
          hash["test"] = finding.test if finding.test
          hash["severity"] = finding.severity
          hash
        end,
      }
      ::JSON.pretty_generate(payload)
    end

    # Human-readable text lines for a Result.
    def text(result)
      lines = result.findings.map do |finding|
        location = finding.line ? "#{finding.line}:" : ""
        location += "#{finding.column}:" if finding.line && finding.column
        label = finding.id ? "#{finding.validator}[#{finding.id}]" : finding.validator
        prefix = location.empty? ? "" : "#{location} "
        "#{prefix}#{label}: #{finding.message}"
      end
      lines << (result.valid ? "valid" : "invalid")
      lines.join("\n")
    end

    # --- validation lanes ------------------------------------------------

    def validate_xsd(context, document, paths)
      Array(paths).flat_map do |path|
        schema = context.xsd_file(File.expand_path(path)) if path
        next [] unless schema

        schema.validate(document).map do |error|
          Finding.new(
            validator: "xsd",
            message: error.message.to_s,
            path: error.path,
            line: error.line,
            column: error.column,
            kind: "validation-error",
            severity: "error",
          )
        end
      end
    end

    def validate_relaxng(context, document, paths)
      Array(paths).flat_map do |path|
        schema = context.relaxng_file(File.expand_path(path)) if path
        next [] unless schema

        schema.validate_errors(document).map do |error|
          Finding.new(
            validator: "relaxng",
            message: error[:message].to_s,
            path: nil,
            line: error[:line],
            column: error[:column],
            kind: "validation-error",
            severity: "error",
          )
        end
      end
    end

    def validate_schematron(context, document, paths, phase)
      Array(paths).flat_map do |path|
        schema = context.schematron_file(File.expand_path(path), phase: phase) if path
        next [] unless schema

        schema.validate(document).map do |finding|
          Finding.new(
            validator: "schematron",
            message: finding.message.to_s,
            path: finding.path,
            line: finding.line,
            column: finding.column,
            id: finding.id,
            role: finding.role,
            flag: finding.flag,
            kind: finding.kind == :successful_report ? "successful-report" : "failed-assert",
            pattern: finding.pattern,
            rule: finding.rule,
            test: finding.test,
            severity: schematron_severity(finding),
          )
        end
      end
    end

    def schematron_severity(finding)
      return "note" if finding.kind == :successful_report

      case finding.flag.to_s.downcase
      when "warning", "warn" then "warning"
      when "information", "info", "note" then "note"
      else "error"
      end
    end

    # --- helpers ---------------------------------------------------------

    def read_source(file)
      return [Moxml::Validation.stdin_source, "standard input"] if file == "-"
      if file.is_a?(IO) || file.is_a?(StringIO)
        return [file.read, "standard input"]
      end

      path = file.to_s
      [File.read(path), path]
    rescue Errno::ENOENT => e
      raise UsageError, "input not found: #{e.message}"
    end

    def stdin_source
      $stdin.read
    end

    def order_findings(findings)
      findings.each_with_index.sort_by do |finding, index|
        [
          VALIDATOR_ORDER.index(finding.validator) || VALIDATOR_ORDER.length,
          finding.line || 0,
          finding.column || 0,
          finding.path.to_s,
          finding.id.to_s,
          finding.message.to_s,
          index,
        ]
      end.map(&:first)
    end

    def rule_id_for(finding)
      base = finding.validator
      id = finding.id.to_s
      id.empty? ? base : "#{base}/#{id}"
    end

    def rule_name_for(finding)
      id = finding.id.to_s
      id.empty? ? finding.validator : id
    end

    def rule_description_for(finding)
      case finding.validator
      when "schematron" then "Schematron assertion"
      when "xsd" then "XSD schema validation"
      when "relaxng" then "RELAX NG schema validation"
      when "parse" then "XML well-formedness"
      else "validation finding"
      end
    end

    def physical_location(file, finding)
      physical = { "artifactLocation" => { "uri" => file.to_s } }
      if finding.line.is_a?(Integer) && finding.line >= 1
        region = { "startLine" => finding.line }
        if finding.column.is_a?(Integer) && finding.column >= 1
          region["startColumn"] = finding.column
        end
        physical["region"] = region
      end
      { "physicalLocation" => physical }
    end

    def finding_properties(finding)
      properties = {}
      properties["validator"] = finding.validator
      properties["path"] = finding.path if finding.path
      properties["id"] = finding.id if finding.id
      properties["role"] = finding.role if finding.role
      properties["flag"] = finding.flag if finding.flag
      properties["kind"] = finding.kind if finding.kind
      properties["pattern"] = finding.pattern if finding.pattern
      properties["rule"] = finding.rule if finding.rule
      properties["test"] = finding.test if finding.test
      properties
    end
  end
end
