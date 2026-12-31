#!/usr/bin/env ruby
# frozen_string_literal: true

# Formula-heavy mutation + XPath position-index benchmark (moxml-ruby#970).
# Usage: ruby -Ilib benchmark/formula_xpath_cache.rb [formulas] [mutations]
# Prints the position-index rebuild count and elapsed seconds for a
# reference-engine (attribute-context) query after each mutation.
require "moxml"

count = (ARGV[0] || 1642).to_i
mutations = (ARGV[1] || count).to_i
ctx = Moxml.new(:leptris)
body = (1..count).map do |i|
  %(<m:math id="f#{i}"><m:mn>#{i}</m:mn></m:math>)
end.join
doc = ctx.parse(%(<r xmlns:m="urn:mathml">#{body}</r>))
attribute = doc.root.elements.first.attributes.first
formulas = doc.root.elements.to_a
started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
identity_results = 0
rebuilds = 0
last_index = doc.context.fresh_position_index
mutations.times do |i|
  formulas[i % formulas.size].prepend_child(doc.create_element("step"))
  result = attribute.xpath("//m:math[position() <= 17]", "m" => "urn:mathml")
  identity_results += 1 if result.document_order.equal?(result)
  current_index = doc.context.fresh_position_index
  if current_index && !current_index.equal?(last_index)
    rebuilds += 1
    last_index = current_index
  end
end
elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
puts "formulas=#{count} mutations=#{mutations} " \
     "rebuilds=#{rebuilds} " \
     "identity=#{identity_results}/#{mutations} seconds=#{elapsed.round(3)}"
