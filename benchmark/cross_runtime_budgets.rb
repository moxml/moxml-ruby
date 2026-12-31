#!/usr/bin/env ruby
# frozen_string_literal: true

# Cross-runtime performance and memory budget runner (moxml-ruby#970).
#
# Measures the same generated XML workloads across available moxml runtimes
# (Ruby, Rust, Python, TypeScript/Node) and checks documented budgets:
# parse/serialize/XPath latency, peak allocation bytes, runtime startup, and
# WASM bundle size. Runtimes not installed (or without a known runner) are
# reported as "skipped" with a reason rather than silently dropped.
#
# Usage:
#   bundle exec ruby benchmark/cross_runtime_budgets.rb
#   bundle exec ruby benchmark/cross_runtime_budgets.rb --check --json
#   bundle exec ruby benchmark/cross_runtime_budgets.rb --runtimes ruby,rust
#
# Rust requires MOXML_RS_BENCH pointing at the compiled
# `cross_runtime_bench` example from moxml-rs (see examples/cross_runtime_bench.rs),
# or MOXML_RS_DIR pointing at a moxml-rs checkout (built with cargo run).
# Python/Node are used when `import moxml` / `require("@moxml/moxml")` works.

require "etc"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "time"
require "moxml"

ROOT = File.expand_path("..", __dir__)
BUDGETS_PATH = File.join(__dir__, "cross_runtime_budgets.json")
BUDGETS = JSON.parse(File.read(BUDGETS_PATH))
OPERATIONS = %w[parse serialize xpath].freeze
KNOWN_RUNTIMES = %w[ruby python typescript rust].freeze
PYTHON_BIN = ENV.fetch("MOXML_PYTHON", "python3")
NODE_BIN = ENV.fetch("MOXML_NODE_BIN", "node")
NODE_DIR = ENV.fetch("MOXML_NODE_DIR", nil)

def monotonic_ns
  Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
end

def percentile(samples, pct)
  sorted = samples.sort
  return 0 if sorted.empty?

  sorted[[(sorted.length * pct / 100.0).ceil - 1, 0].max]
end

def median(samples)
  percentile(samples, 50)
end

def rss_bytes
  rss_kb = `ps -o rss= -p #{Process.pid}`.to_i
  rss_kb * 1024
end

def generate_workload(records)
  out = +"<?xml version=\"1.0\"?>\n<catalog xmlns=\"urn:bench\" xmlns:m=\"urn:meta\">\n"
  records.times do |i|
    out << %(  <record id="r#{i}" m:seq="#{i}"><name>Item #{i}</name>) <<
      %(<value>#{(i * 17) % 1000}</value>) <<
      %(<note>Lorem ipsum dolor sit amet &amp; consectetur</note></record>\n)
  end
  out << "</catalog>\n"
  out
end

def workload_paths(dir)
  BUDGETS.fetch("workloads").transform_values do |cfg|
    path = File.join(dir, "workload-#{cfg.fetch('records')}.xml")
    File.write(path, generate_workload(cfg.fetch("records"))) unless File.exist?(path)
    path
  end
end

# ---- runners ---------------------------------------------------------------

def ruby_samples(operation, path, iterations)
  ctx = Moxml.new(:leptris)
  xml = File.read(path)
  doc = ctx.parse(xml)
  samples = []
  alloc_before = GC.stat(:total_allocated_objects)
  GC.start
  iterations.times do
    start = monotonic_ns
    case operation
    when "parse" then ctx.parse(xml)
    when "serialize" then doc.to_xml
    when "xpath" then doc.xpath("count(//record)").to_s
    end
    samples << (monotonic_ns - start)
  end
  allocs = GC.stat(:total_allocated_objects) - alloc_before
  { "runtime" => "ruby", "op" => operation, "samples_ns" => samples,
    "peak_alloc_bytes" => nil, "allocations" => allocs, "rss_bytes" => rss_bytes }
end

def command_available?(*cmd)
  out, status = Open3.capture2e(*cmd)
  (status.success? && !out.to_s.empty?) || status.success?
rescue StandardError
  false
end

def python_runner_available?
  _, status = Open3.capture2e(PYTHON_BIN, "-c", "import moxml")
  status.success?
rescue StandardError
  false
end

PYTHON_RUNNER = <<~PY
  import json, sys, time, tracemalloc
  import moxml
  op, path, n = sys.argv[1], sys.argv[2], int(sys.argv[3])
  xml = open(path, encoding="utf-8").read()
  doc = moxml.parse(xml)
  samples = []
  tracemalloc.start()
  for _ in range(n):
      t0 = time.perf_counter_ns()
      if op == "parse":
          moxml.parse(xml)
      elif op == "serialize":
          doc.to_xml()
      else:
          doc.xpath("count(//record)").number
      samples.append(time.perf_counter_ns() - t0)
  _, peak = tracemalloc.get_traced_memory()
  print(json.dumps({"runtime": "python", "op": op, "samples_ns": samples, "peak_alloc_bytes": peak}))
PY

def python_samples(operation, path, iterations)
  out, status = Open3.capture2(PYTHON_BIN, "-c", PYTHON_RUNNER, operation, path, iterations.to_s)
  return nil unless status.success?

  JSON.parse(out)
rescue StandardError
  nil
end

def node_options
  NODE_DIR && Dir.exist?(NODE_DIR) ? { chdir: NODE_DIR } : {}
end

def node_runner_available?
  _, status = Open3.capture2e(NODE_BIN, "--input-type=module", "-e",
                              "await import('@moxml/moxml')", **node_options)
  status.success?
rescue StandardError
  false
end

NODE_RUNNER = <<~JS
  const [op, path, nRaw] = process.argv.slice(1);
  const fs = await import("node:fs");
  const { initEngine, initModel, parse } = await import("@moxml/moxml");
  await initEngine();
  await initModel();
  const n = Number(nRaw);
  const xml = fs.readFileSync(path, "utf8");
  const doc = await parse(xml);
  const samples = [];
  for (let i = 0; i < n; i++) {
    const t0 = process.hrtime.bigint();
    if (op === "parse") await parse(xml);
    else if (op === "serialize") doc.toXml();
    else doc.xpathCount("//record");
    samples.push(Number(process.hrtime.bigint() - t0));
  }
  console.log(JSON.stringify({ runtime: "typescript", op, samples_ns: samples, peak_alloc_bytes: null }));
JS

def node_samples(operation, path, iterations)
  out, _err, status = Open3.capture3(
    NODE_BIN, "--input-type=module", "-e", NODE_RUNNER,
    operation, path, iterations.to_s, **node_options
  )
  return nil unless status.success?

  JSON.parse(out.lines.reverse.find { |line| line.start_with?("{") } || "{}")
rescue StandardError
  nil
end

def rust_samples(operation, path, iterations)
  bench = ENV.fetch("MOXML_RS_BENCH", nil)
  command =
    if bench && File.executable?(bench)
      [bench]
    elsif ENV["MOXML_RS_DIR"]
      ["cargo", "run", "--quiet", "--release", "--manifest-path",
       File.join(ENV.fetch("MOXML_RS_DIR"), "Cargo.toml"),
       "--example", "cross_runtime_bench", "--"]
    end
  return nil unless command

  out, status = Open3.capture2(*command, operation, path, iterations.to_s)
  return nil unless status.success?

  JSON.parse(out.lines.reverse.find { |line| line.start_with?("{") } || "{}")
rescue StandardError
  nil
end

def startup_ms(cmd, chdir: nil)
  samples = []
  opts = chdir && Dir.exist?(chdir) ? { chdir: chdir } : {}
  3.times do
    start = monotonic_ns
    _, status = Open3.capture2e(*cmd, **opts)
    break unless status.success?

    samples << ((monotonic_ns - start) / 1_000_000.0)
  end
  samples.empty? ? nil : median(samples).round(2)
end

def startup_commands(requested)
  commands = {
    "ruby" => [RbConfig.ruby, "-I#{File.join(ROOT, 'lib')}", "-rmoxml", "-e", "exit 0"],
    "rust" => (ENV["MOXML_RS_BENCH"] ? [ENV["MOXML_RS_BENCH"], "--version"] : nil),
  }
  commands["python"] = [PYTHON_BIN, "-c", "import moxml"] if requested.include?("python") && python_runner_available?
  if requested.include?("typescript") && node_runner_available?
    commands["typescript"] = [NODE_BIN, "--input-type=module", "-e", "await import('@moxml/moxml')"]
  end
  commands.compact
end

def wasm_bytes
  candidates = [ENV.fetch("MOXML_WASM_PATH", nil),
                File.join(ROOT, "..", "moxml-ts", "pkg", "moxml_bg.wasm"),
                File.join(ROOT, "..", "moxml-rs", "pkg", "moxml_bg.wasm")].compact
  path = candidates.find { |p| File.file?(p) }
  path ? File.size(path) : nil
end

# ---- execution -------------------------------------------------------------

run_only = if (idx = ARGV.index("--runtimes"))
             ARGV[idx + 1].to_s.split(",").map(&:strip)
           else
             %w[ruby rust python typescript]
           end
check = ARGV.include?("--check")
as_json = ARGV.include?("--json")

results = []
skipped = []
Dir.mktmpdir("moxml-perf") do |dir|
  paths = workload_paths(dir)
  python_ok = run_only.include?("python") && python_runner_available?
  node_ok = run_only.include?("typescript") && node_runner_available?
  BUDGETS.fetch("workloads").each do |size, cfg|
    path = paths.fetch(size)
    iterations = cfg.fetch("iterations")
    OPERATIONS.each do |operation|
      next if operation != "parse" && size != "medium"

      run_only.each do |runtime|
        data =
          case runtime
          when "ruby" then ruby_samples(operation, path, iterations)
          when "python" then python_ok ? python_samples(operation, path, iterations) : nil
          when "typescript" then node_ok ? node_samples(operation, path, iterations) : nil
          when "rust" then rust_samples(operation, path, iterations)
          end
        if data.nil?
          skipped << { "runtime" => runtime, "op" => operation, "size" => size,
                       "reason" => "runner or package unavailable" }
          next
        end
        samples = data.fetch("samples_ns")
        med = median(samples)
        results << {
          "runtime" => data.fetch("runtime"),
          "size" => size,
          "input_bytes" => File.size(path),
          "op" => operation,
          "iterations" => samples.length,
          "median_ms" => (med / 1_000_000.0).round(3),
          "p99_ms" => (percentile(samples, 99) / 1_000_000.0).round(3),
          "peak_alloc_bytes" => data["peak_alloc_bytes"],
          "allocations" => data["allocations"],
          "rss_bytes" => data["rss_bytes"],
        }
      end
    end
  end
end

startups = {}
if run_only.any? { |r| KNOWN_RUNTIMES.include?(r) }
  startup_commands(run_only).each do |runtime, cmd|
    next unless run_only.include?(runtime)

    ms = startup_ms(cmd, chdir: runtime == "typescript" ? NODE_DIR : nil)
    startups[runtime] = ms if ms
  end
end

wasm = wasm_bytes
budgets = BUDGETS.fetch("budgets")
load1 = if Process.respond_to?(:getloadavg)
          Process.getloadavg[0].to_f
        elsif File.readable?("/proc/loadavg")
          File.read("/proc/loadavg").split.first.to_f
        else
          `uptime`.scan(/load averages?: ([\d.]+)/).flatten.first.to_f
        end
cpus = Etc.nprocessors
overloaded = load1 > cpus * 0.5
enforce = !overloaded || ENV["BENCH_FORCE"] == "1"
violations = []
results.each do |row|
  key = "#{row['op']}_#{row['size']}_median_ms"
  limit = budgets[key] || budgets["#{row['op']}_median_ms"]
  if limit && row["median_ms"] > limit
    violations << "#{row['runtime']} #{key}=#{row['median_ms']}ms > #{limit}ms"
  end
  if row["peak_alloc_bytes"] && row["peak_alloc_bytes"] > budgets.fetch("peak_alloc_bytes")
    violations << "#{row['runtime']} peak_alloc_bytes=#{row['peak_alloc_bytes']} > #{budgets['peak_alloc_bytes']}"
  end
end
startups.each do |runtime, ms|
  violations << "#{runtime} startup=#{ms}ms > #{budgets['startup_median_ms']}ms" if ms > budgets["startup_median_ms"]
end
if wasm && wasm > budgets.fetch("wasm_bytes")
  violations << "wasm_bytes=#{wasm} > #{budgets['wasm_bytes']}"
end
observed_violations = violations.dup
violations = [] unless enforce

report = {
  "schema" => "moxml-cross-runtime-budgets/1",
  "measured_at" => Time.now.utc.iso8601,
  "publishable" => !overloaded,
  "ruby" => RUBY_VERSION,
  "budgets" => budgets,
  "results" => results,
  "startup_ms" => startups,
  "wasm_bytes" => wasm,
  "load_1m" => load1.round(2),
  "cpu_count" => cpus,
  "load_gate" => (overloaded ? "overloaded: measurements informational (set BENCH_FORCE=1 to enforce)" : "ok"),
  "skipped" => skipped,
  "observed_violations" => observed_violations,
  "violations" => violations,
}

if as_json
  puts JSON.pretty_generate(report)
else
  puts "| Runtime | Size | Op | Input bytes | median ms | p99 ms | Peak alloc bytes | Allocs |"
  puts "| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |"
  results.each do |r|
    puts format(
      "| %<runtime>s | %<size>s | %<op>s | %<bytes>s | %<median>.3f | %<p99>.3f | %<peak>s | %<allocs>s |",
      runtime: r["runtime"], size: r["size"], op: r["op"], bytes: r["input_bytes"],
      median: r["median_ms"], p99: r["p99_ms"], peak: r["peak_alloc_bytes"] || "—",
      allocs: r["allocations"] || "—"
    )
  end
  puts
  puts "Startup (median ms): #{startups.map { |k, v| "#{k}=#{v}" }.join(', ')}" unless startups.empty?
  puts "WASM bytes: #{wasm || 'not found'}"
  puts "Skipped: #{skipped.map { |s| "#{s['runtime']}/#{s['op']}/#{s['size']} (#{s['reason']})" }.join('; ')}" unless skipped.empty?
  if enforce
    puts violations.empty? ? "Budgets: PASS" : "Budgets: FAIL — #{violations.join('; ')}"
  else
    puts "Budgets: SKIPPED — load #{load1.round(2)} on #{cpus} CPUs exceeds 50% gate (measurements informational)"
  end
end
exit(1) if check && !violations.empty?
