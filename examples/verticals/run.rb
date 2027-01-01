#!/usr/bin/env ruby
# frozen_string_literal: true

require "digest"
require "json"
lib_dir = File.expand_path("../../lib", __dir__)
$LOAD_PATH.unshift(lib_dir) if File.directory?(lib_dir)
require "moxml"

# Runs the vertical recipes in examples/verticals/recipes.json.
#
#   ruby examples/verticals/run.rb [--json] [--filter SUBSTRING]
#
# Exit status: 0 when every recipe matches its expectation, 1 otherwise.
module VerticalRecipes
  BASE = File.expand_path(__dir__)

  module_function

  def load_manifest(path = File.join(BASE, "recipes.json"))
    JSON.parse(File.read(path))
  end

  def path_for(relative)
    File.expand_path(relative, BASE)
  end

  def run(filter: nil)
    manifest = load_manifest
    manifest.fetch("recipes").filter_map do |recipe|
      next if filter && !recipe["id"].include?(filter)

      evaluate(recipe)
    end
  end

  def evaluate(recipe)
    outcome = case recipe.fetch("kind")
              when "validate" then run_validation(recipe)
              when "canonicalize" then run_canonicalize(recipe)
              when "xpath" then run_xpath(recipe)
              else raise "unknown recipe kind #{recipe['kind'].inspect}"
              end
    {
      "id" => recipe["id"],
      "title" => recipe["title"],
      "ok" => outcome[:ok],
      "detail" => outcome[:detail],
    }
  rescue StandardError => e
    {
      "id" => recipe["id"],
      "title" => recipe.fetch("title", recipe["id"]),
      "ok" => false,
      "detail" => "#{e.class}: #{e.message}",
    }
  end

  def run_validation(recipe)
    document = path_for(recipe.fetch("document"))
    result = Moxml::Validation.validate(
      document,
      xsd: Array(recipe["xsd"]).map { |p| path_for(p) },
      relaxng: Array(recipe["relaxng"]).map { |p| path_for(p) },
      schematron: Array(recipe["schematron"]).map { |p| path_for(p) },
      phase: recipe["phase"],
      adapter: recipe["adapter"]&.to_sym,
    )
    expect = recipe.fetch("expect")
    expected_valid = expect.fetch("valid")
    expected_ids = Array(expect["finding_ids"]).map(&:to_s)
    failed_ids = result.findings.filter_map do |finding|
      finding.id if finding.kind == "failed-assert"
    end
    problems = []
    if result.valid != expected_valid
      problems << "expected valid=#{expected_valid}, got valid=#{result.valid}"
    end
    expected_ids.each do |id|
      problems << "missing expected finding #{id}" unless failed_ids.include?(id)
    end
    if expected_ids.empty? && expect["valid"] && !failed_ids.empty?
      problems << "unexpected findings #{failed_ids.inspect}"
    end
    if problems.empty?
      detail = "valid=#{result.valid}"
      detail += " findings=#{failed_ids.uniq.inspect}" unless failed_ids.empty?
      { ok: true, detail: detail }
    else
      { ok: false, detail: problems.join("; ") }
    end
  end

  def run_canonicalize(recipe)
    context = Moxml.new(:leptris)
    document = context.parse(File.read(path_for(recipe.fetch("document"))))
    canonical = Moxml::C14n.canonicalize(document)
    digest = Digest::SHA256.hexdigest(canonical)
    problems = []
    if recipe["digest"] && digest != recipe["digest"]
      problems << "digest expected #{recipe['digest']}, got #{digest}"
    end
    if recipe["canonical_bytes"] && canonical.bytesize != recipe["canonical_bytes"]
      problems << "canonical bytes expected #{recipe['canonical_bytes']}, got #{canonical.bytesize}"
    end
    if problems.empty?
      { ok: true, detail: "sha256=#{digest} bytes=#{canonical.bytesize}" }
    else
      { ok: false, detail: problems.join("; ") }
    end
  end

  def run_xpath(recipe)
    context = Moxml.new(:leptris)
    document = context.parse(File.read(path_for(recipe.fetch("document"))))
    value = Moxml::XPath.evaluate(
      document,
      recipe.fetch("expression"),
      recipe.fetch("namespaces", {}),
    )
    expected = recipe.fetch("expect")
    if value == expected
      { ok: true, detail: "xpath=#{value.inspect}" }
    else
      { ok: false, detail: "expected #{expected.inspect}, got #{value.inspect}" }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  json = ARGV.delete("--json")
  filter = nil
  if (index = ARGV.index("--filter"))
    filter = ARGV[index + 1]
    ARGV.slice!(index, 2)
  end
  if ARGV.any?
    warn "Usage: ruby examples/verticals/run.rb [--json] [--filter SUBSTRING]"
    exit 2
  end

  results = VerticalRecipes.run(filter: filter)
  failures = results.reject { |result| result["ok"] }
  if json
    puts JSON.pretty_generate(
      "total" => results.size,
      "failed" => failures.size,
      "recipes" => results,
    )
  else
    results.each do |result|
      marker = result["ok"] ? "ok" : "FAIL"
      puts format("%<marker>-4s %<id>-40s %<detail>s",
                  marker: marker, id: result["id"],
                  detail: result["detail"])
    end
    puts "#{results.size} recipes, #{failures.size} failed"
  end
  exit(failures.empty? ? 0 : 1)
end
