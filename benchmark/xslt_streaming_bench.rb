#!/usr/bin/env ruby
# frozen_string_literal: true

# Benchmark record-window XSLT streaming against a whole-document DOM
# transform. Run both arms in separate processes so peak RSS is not
# shared:
#
#   ruby benchmark/xslt_streaming_bench.rb --records 200 --record-size 4096
#   ruby benchmark/xslt_streaming_bench.rb --mode stream --records 200 --record-size 4096
#
# Output is a JSON object (for the parent summary) or a Markdown table.

require "json"
require "open3"
require "optparse"
require "etc"
require "rbconfig"
require "stringio"
require "time"
lib_dir = File.expand_path("../lib", __dir__)
$LOAD_PATH.unshift(lib_dir) if File.directory?(lib_dir)
require "moxml"

STREAM_STYLESHEET = <<~XSL
  <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
    <xsl:template match="/"><xsl:apply-templates select="*"/></xsl:template>
    <xsl:template match="record">
      <out id="{@id}"><xsl:value-of select="normalize-space(name)"/>:<xsl:value-of select="string-length(payload)"/></out>
    </xsl:template>
  </xsl:stylesheet>
XSL

DOM_STYLESHEET = <<~XSL
  <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
    <xsl:template match="/">
      <xsl:for-each select="/feed/record">
        <out id="{@id}"><xsl:value-of select="normalize-space(name)"/>:<xsl:value-of select="string-length(payload)"/></out>
      </xsl:for-each>
    </xsl:template>
  </xsl:stylesheet>
XSL

module XsltStreamingBench
  module_function

  def parse_options(argv)
    options = {
      mode: "both",
      records: 200,
      record_size: 4096,
      adapter: "nokogiri",
      out: nil,
    }
    OptionParser.new do |opts|
      opts.banner = "Usage: ruby benchmark/xslt_streaming_bench.rb [options]"
      opts.on("--mode MODE", %w[both dom stream], "both (default), dom or stream") { |v| options[:mode] = v }
      opts.on("--records N", Integer, "Number of record elements (default 200)") { |v| options[:records] = v }
      opts.on("--record-size N", Integer, "Approximate payload bytes per record (default 4096)") { |v| options[:record_size] = v }
      opts.on("--adapter NAME", "moxml adapter (default nokogiri)") { |v| options[:adapter] = v }
      opts.on("--out PATH", "Write the JSON result to PATH") { |v| options[:out] = v }
    end.parse!(argv)
    options
  end

  def build_record(prefix, index, record_size)
    payload = prefix[index % prefix.length] * record_size
    %(<record id="#{index}"><name>Record #{index}</name><payload>#{payload}</payload></record>)
  end

  def build_string(options)
    prefix = ["a", "b", "c", "d"].freeze
    out = +"<feed>"
    options[:records].times do |index|
      out << build_record(prefix, index, options[:record_size])
    end
    out << "</feed>"
  end

  def build_chunks(options)
    prefix = ["a", "b", "c", "d"].freeze
    Enumerator.new do |yielder|
      yielder << "<feed>"
      options[:records].times do |index|
        yielder << build_record(prefix, index, options[:record_size])
      end
      yielder << "</feed>"
    end
  end

  def current_rss_kb
    if File.exist?("/proc/self/status")
      text = File.read("/proc/self/status")
      return text[/VmRSS:\s+(\d+)/, 1].to_i
    end

    IO.popen(["ps", "-o", "rss=", "-p", Process.pid.to_s], &:read).to_i
  end

  def run_child(options)
    context = Moxml.new(options[:adapter].to_sym)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    bytes = 0
    records = options[:records]
    if options[:mode] == "dom"
      sheet = Moxml::XSLT.compile(DOM_STYLESHEET, context: context)
      document = context.parse(build_string(options))
      output = sheet.apply_to_string(document)
      bytes = output.bytesize
    else
      sheet = Moxml::XSLT.compile(STREAM_STYLESHEET, context: context)
      File.open(File::NULL, "w") do |sink|
        result = sheet.stream_records(
          build_chunks(options),
          sink: sink,
          record: "record",
        )
        records = result.records
        bytes = result.bytes_written
      end
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    {
      "mode" => options[:mode],
      "adapter" => options[:adapter],
      "records" => records,
      "record_size" => options[:record_size],
      "input_bytes" => options[:records] * (options[:record_size] + 96),
      "output_bytes" => bytes,
      "seconds" => elapsed.round(3),
      "rss_kb" => current_rss_kb,
    }.to_json
  end

  def run_both(options)
    results = %w[dom stream].map do |mode|
      stdout, stderr, status = Open3.capture3(
        RbConfig.ruby, __FILE__,
        "--mode", mode,
        "--records", options[:records].to_s,
        "--record-size", options[:record_size].to_s,
        "--adapter", options[:adapter].to_s
      )
      unless status.success?
        warn "#{mode} benchmark failed: #{stderr}"
        exit 1
      end
      JSON.parse(stdout)
    end
    dom, stream = results
    puts <<~MARKDOWN
      | Mode | Records | Input bytes | Output bytes | Seconds | RSS (KiB) |
      |---|---:|---:|---:|---:|---:|
      | DOM (`apply_to_string`) | #{dom['records']} | #{dom['input_bytes']} | #{dom['output_bytes']} | #{dom['seconds']} | #{dom['rss_kb']} |
      | Record streaming (`stream_records`) | #{stream['records']} | #{stream['input_bytes']} | #{stream['output_bytes']} | #{stream['seconds']} | #{stream['rss_kb']} |
    MARKDOWN
    load1 = if Process.respond_to?(:getloadavg)
              Process.getloadavg[0].to_f
            elsif File.readable?("/proc/loadavg")
              File.read("/proc/loadavg").split.first.to_f
            else
              `uptime`.scan(/load averages?: ([\d.]+)/).flatten.first.to_f
            end
    cpus = Etc.nprocessors
    record = {
      "schema" => "moxml-xslt-streaming-bench/1",
      "measured_at" => Time.now.utc.iso8601,
      "publishable" => load1 <= cpus * 0.5,
      "load_1m" => load1.round(2),
      "cpu_count" => cpus,
      "ruby" => RUBY_VERSION,
      "adapter" => options[:adapter],
      "dom" => dom,
      "stream" => stream,
    }
    File.write(options[:out], "#{JSON.pretty_generate(record)}\n") if options[:out]
    puts
    puts JSON.pretty_generate("dom" => dom, "stream" => stream)
  end
end

if $PROGRAM_NAME == __FILE__
  options = XsltStreamingBench.parse_options(ARGV)
  if options[:mode] == "both"
    XsltStreamingBench.run_both(options)
  else
    puts XsltStreamingBench.run_child(options)
  end
end
