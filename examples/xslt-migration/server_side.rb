#!/usr/bin/env ruby
# frozen_string_literal: true

# Server-side replacement for browser XSLTProcessor() / <?xml-stylesheet?>.
#
#   ruby examples/xslt-migration/server_side.rb            # whole-document transform
#   ruby examples/xslt-migration/server_side.rb --stream   # bounded-memory record stream
require "stringio"
lib_dir = File.expand_path("../../lib", __dir__)
$LOAD_PATH.unshift(lib_dir) if File.directory?(lib_dir)
require "moxml"

dir = __dir__
context = Moxml.new(:nokogiri)

if ARGV.include?("--stream")
  sheet = Moxml::XSLT.compile(File.read(File.join(dir, "record-feed.xsl")), context: context)
  sink = StringIO.new
  result = sheet.stream_records(
    File.read(File.join(dir, "feed.xml")),
    sink: sink,
    record: "record",
    prolog: "<rows>",
    epilog: "</rows>",
  )
  puts sink.string
  warn "transformed #{result.records} records (largest #{result.largest_record_bytes} bytes)"
else
  sheet = Moxml::XSLT.compile(File.read(File.join(dir, "catalog.xsl")), context: context)
  document = context.parse(File.read(File.join(dir, "catalog.xml")))
  puts sheet.apply_to_string(document)
end
