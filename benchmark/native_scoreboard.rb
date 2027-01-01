# frozen_string_literal: true

# Native engine scoreboard (moxml-ruby#881).
#
# Compares three lanes on the same consumer-shaped catalog:
#   - baseline: raw Nokogiri
#   - native:   Moxml::Native (magnus 0.9.5 Rust engine over moxml-rs)
#   - leptris:  Moxml facade on the leptris adapter
#
# Protocol (same honesty gates as benchmark/scoreboard.rb):
#   - CPU time (CLOCK_PROCESS_CPUTIME_ID), not wall time;
#   - interleaved sampling: within every repetition the baseline and both
#     candidates run back to back in one thermal window, with the lane
#     order rotated each repetition;
#   - the harness refuses to report when the 1-minute load exceeds half
#     the CPU count (override with SCORE_FORCE=1 for a smoke run);
#   - warmup runs are discarded, GC is started before every sample;
#   - ratios are median(baseline) / median(candidate), so > 1.0 means the
#     lane is faster than raw Nokogiri.
#
# Usage:
#   bundle exec ruby benchmark/native_scoreboard.rb
#   SCORE_ROWS=parse,serialize bundle exec ruby benchmark/native_scoreboard.rb
#   SCORE_JSON=benchmark/native_scoreboard.json bundle exec ruby benchmark/native_scoreboard.rb
#   SCORE_LOCK=1 bundle exec ruby benchmark/native_scoreboard.rb
#   SCORE_FORCE=1 bundle exec ruby benchmark/native_scoreboard.rb  # smoke only
#
# SCORE_LOCK=1 exits non-zero when any native row is below 1.0x.
require "moxml"
require "moxml/native"
require "nokogiri"
require "json"
require "time"

module NativeScoreboard
  REPS = (ENV["SCORE_REPS"] || 9).to_i
  WARMUP = (ENV["SCORE_WARMUP"] || 2).to_i
  ROW_FILTER = ENV["SCORE_ROWS"]&.split(",")&.map(&:strip)
  FORCE = ENV["SCORE_FORCE"] == "1"
  LOCK = ENV["SCORE_LOCK"] == "1"
  JSON_PATH = ENV.fetch("SCORE_JSON", nil)
  MARKDOWN_PATH = ENV.fetch("SCORE_MARKDOWN", nil)
  FLOOR = 1.0
  LANES = %i[baseline native leptris].freeze

  module_function

  # The same catalog fixture as benchmark/scoreboard.rb: 300 records,
  # 4 fields each, mixed text and attributes.
  def xml
    @xml ||= begin
      parts = [%(<?xml version="1.0"?><catalog>)]
      300.times do |i|
        parts << %(<record id="r#{i}" kind="k#{i % 3}">)
        4.times do |j|
          parts << %(<field name="f#{j}" unit="u#{j}">value #{i}.#{j}</field>)
        end
        parts << %(</record>)
      end
      parts << %(</catalog>)
      parts.join
    end
  end

  def cpu_now
    Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  end

  def load_average
    if File.exist?("/proc/loadavg")
      File.read("/proc/loadavg").split[0].to_f
    else
      `sysctl -n vm.loadavg 2>/dev/null`.split[1].to_f
    end
  end

  def ncpu
    require "etc"
    Etc.nprocessors
  rescue StandardError
    1
  end

  def check_load!
    return if FORCE

    load = load_average
    budget = ncpu * 0.5
    return if load <= budget

    warn format(
      "native scoreboard: refusing to measure — 1-minute load %<load>.1f " \
      "exceeds %<budget>.1f (half of %<ncpu>d CPUs). Stop background work or " \
      "set SCORE_FORCE=1 for a smoke run (numbers are not publishable).",
      load: load, budget: budget, ncpu: ncpu,
    )
    exit 2
  end

  def median(values)
    sorted = values.sort
    sorted[sorted.size / 2]
  end

  # Warmups discarded; each repetition runs every lane in a rotated order
  # so drift and scheduler bursts spread across all three medians.
  def measure
    LANES.each { |lane| WARMUP.times { yield lane } }
    samples = LANES.to_h { |lane| [lane, []] }
    allocs = {}
    REPS.times do |rep|
      order = LANES.rotate(rep % LANES.size)
      order.each do |lane|
        GC.start
        a0 = GC.stat(:total_allocated_objects)
        t0 = cpu_now
        yield lane
        dt = cpu_now - t0
        samples[lane] << (dt * 1e6)
        allocs[lane] = GC.stat(:total_allocated_objects) - a0
      end
    end
    LANES.to_h do |lane|
      [lane, [median(samples[lane]), allocs[lane]]]
    end
  end

  # --- shared fixtures ------------------------------------------------

  def baseline_doc
    @baseline_doc ||= Nokogiri::XML(xml)
  end

  def native_doc
    @native_doc ||= Moxml::Native.parse(xml)
  end

  def leptris_ctx
    @leptris_ctx ||= Moxml.new(:leptris)
  end

  def leptris_doc
    @leptris_doc ||= leptris_ctx.parse(xml)
  end

  def baseline_records
    @baseline_records ||= baseline_doc.xpath("//record")
  end

  def native_records
    @native_records ||= native_doc.xpath("//record").to_a
  end

  def leptris_records
    @leptris_records ||= leptris_doc.xpath("//record").to_a
  end

  def rows
    @rows ||= begin
      definition = {
        "parse" => [
          -> { Nokogiri::XML(xml) },
          -> { Moxml::Native.parse(xml) },
          -> { leptris_ctx.parse(xml) },
        ],
        "serialize" => [
          -> { baseline_doc.to_xml },
          -> { native_doc.to_xml },
          -> { leptris_doc.to_xml },
        ],
        "xpath //field (count)" => [
          -> { baseline_doc.xpath("//field").size },
          -> { native_doc.xpath("//field").size },
          -> { leptris_doc.xpath("//field").size },
        ],
        "xpath //field (each)" => [
          -> { baseline_doc.xpath("//field").each(&:name) },
          -> { native_doc.xpath("//field").each(&:name) },
          -> { leptris_doc.xpath("//field").each(&:name) },
        ],
        "attr pairs listing" => [
          -> { baseline_records.each { |e| e.attributes.map { |k, v| [k, v.value] } } },
          -> { native_records.each(&:attribute_pairs) },
          -> { leptris_records.each(&:attribute_pairs) },
        ],
        "build add_element" => [
          -> { build_nokogiri },
          -> { build_native },
          -> { build_moxml(leptris_ctx) },
        ],
        "walk+read (warm)" => [
          -> { walk_nokogiri(baseline_doc) },
          -> { walk_native(native_doc) },
          -> { walk_moxml(leptris_doc) },
        ],
        "walk+read (cold)" => [
          -> { walk_nokogiri(Nokogiri::XML(xml)) },
          -> { walk_native(Moxml::Native.parse(xml)) },
          -> { walk_moxml(leptris_ctx.parse(xml)) },
        ],
        "children recursion (cold)" => [
          -> { children_nokogiri(Nokogiri::XML(xml)) },
          -> { children_native(Moxml::Native.parse(xml)) },
          -> { children_moxml(leptris_ctx.parse(xml)) },
        ],
      }
      definition.select { |name, _| ROW_FILTER.nil? || ROW_FILTER.include?(name) }
    end
  end

  # --- row implementations -------------------------------------------

  def build_nokogiri
    doc = Nokogiri::XML::Document.new
    root = Nokogiri::XML::Node.new("catalog", doc)
    doc.root = root
    300.times do |i|
      record = Nokogiri::XML::Node.new("record", doc)
      record["id"] = "r#{i}"
      record["kind"] = "k#{i % 3}"
      4.times do |j|
        field = Nokogiri::XML::Node.new("field", doc)
        field["name"] = "f#{j}"
        field["unit"] = "u#{j}"
        field.content = "value #{i}.#{j}"
        record.add_child(field)
      end
      root.add_child(record)
    end
    doc
  end

  def build_native
    doc = Moxml::Native::Document.new("catalog")
    root = doc.root
    300.times do |i|
      record = root.add_element("record", { "id" => "r#{i}", "kind" => "k#{i % 3}" })
      4.times do |j|
        field = record.add_element("field", { "name" => "f#{j}", "unit" => "u#{j}" })
        field.add_text("value #{i}.#{j}")
      end
    end
    doc
  end

  def build_moxml(ctx)
    doc = ctx.create_document
    root = doc.add_element("catalog")
    300.times do |i|
      record = root.add_element("record", "id" => "r#{i}", "kind" => "k#{i % 3}")
      4.times do |j|
        field = record.add_element("field", "name" => "f#{j}", "unit" => "u#{j}")
        field.content = "value #{i}.#{j}"
      end
    end
    doc
  end

  def walk_nokogiri(doc)
    walk = lambda do |node|
      node.element_children.each do |child|
        child.name
        child.text
        walk.call(child)
      end
    end
    walk.call(doc.root)
  end

  def walk_native(doc)
    walk = lambda do |node|
      node.children.each do |child|
        next unless child.element?

        child.name
        child.text
        walk.call(child)
      end
    end
    walk.call(doc.root)
  end

  def walk_moxml(doc)
    walk = lambda do |node|
      node.children.each do |child|
        next unless child.is_a?(Moxml::Element)

        child.name
        child.text
        walk.call(child)
      end
    end
    walk.call(doc.root)
  end

  def children_nokogiri(doc)
    walk = lambda do |node|
      node.children.each do |child|
        next unless child.element?

        child.name
        walk.call(child)
      end
    end
    walk.call(doc.root)
  end

  def children_native(doc)
    walk = lambda do |node|
      node.children.each do |child|
        next unless child.element?

        child.name
        walk.call(child)
      end
    end
    walk.call(doc.root)
  end

  def children_moxml(doc)
    walk = lambda do |node|
      node.children.each do |child|
        next unless child.is_a?(Moxml::Element)

        child.name
        walk.call(child)
      end
    end
    walk.call(doc.root)
  end

  # --- run ------------------------------------------------------------

  def validate_fixtures!
    raise "native parse shape" unless native_doc.root.name == "catalog"
    raise "native xpath shape" unless native_doc.xpath("//field").size == 1200
    raise "native record shape" unless native_records.size == 300
    raise "nokogiri record shape" unless baseline_records.size == 300
    raise "leptris record shape" unless leptris_records.size == 300
  end

  def run
    check_load!
    validate_fixtures!
    results = []
    rows.each do |name, (baseline_op, native_op, leptris_op)|
      ops = { baseline: baseline_op, native: native_op, leptris: leptris_op }
      m = measure { |lane| ops.fetch(lane).call }
      b = m[:baseline][0]
      results << {
        "row" => name,
        "baseline_us" => b.round(1),
        "native_us" => m[:native][0].round(1),
        "native_ratio" => (b / m[:native][0]).round(3),
        "native_allocs" => m[:native][1],
        "leptris_us" => m[:leptris][0].round(1),
        "leptris_ratio" => (b / m[:leptris][0]).round(3),
        "leptris_allocs" => m[:leptris][1],
      }
    end
    report(results)
    write_json(results) if JSON_PATH
    write_markdown(results) if MARKDOWN_PATH
    enforce_lock(results) if LOCK
    results
  end

  def report(results)
    puts "row                          nokogiri us    native us native x   leptris us leptris x"
    results.each do |row|
      puts format(
        "%-28<row>s %12.1<base>f %12.1<nat>f %7.2<nr>fx " \
        "%12.1<lep>f %7.2<lr>fx",
        row: row["row"], base: row["baseline_us"], nat: row["native_us"],
        nr: row["native_ratio"], lep: row["leptris_us"],
        lr: row["leptris_ratio"]
      )
    end
    puts format(
      "(ruby %<ruby>s; nokogiri %<nokogiri>s; native %<native>s; " \
      "leptris %<leptris>s; load %<load>.2f; reps %<reps>d; " \
      "CPU medians, interleaved)",
      ruby: RUBY_VERSION, nokogiri: Nokogiri::VERSION,
      native: "magnus 0.9.5",
      leptris: (defined?(Leptris::VERSION) ? Leptris::VERSION : "?"),
      load: load_average, reps: REPS
    )
  end

  def write_json(results)
    payload = {
      "protocol" => {
        "measured" => Time.now.utc.iso8601,
        "ruby" => RUBY_VERSION,
        "nokogiri" => Nokogiri::VERSION,
        "magnus" => "0.9.5",
        "moxml_rs" => "0.1.30",
        "leptris" => (defined?(Leptris::VERSION) ? Leptris::VERSION : nil),
        "reps" => REPS,
        "warmup" => WARMUP,
        "clock" => "CLOCK_PROCESS_CPUTIME_ID",
        "load" => load_average.round(2),
      },
      "rows" => results,
    }
    File.write(JSON_PATH, "#{JSON.pretty_generate(payload)}\n")
    warn "native scoreboard: wrote #{JSON_PATH}"
  end

  def write_markdown(results)
    lines = [
      "## Native engine scoreboard",
      "",
      "CPU-time medians of an interleaved three-lane run against raw " \
      "Nokogiri on the same catalog document (ratio > 1.0 means the lane " \
      "is faster). Native = Moxml::Native (magnus 0.9.5 / moxml-rs " \
      "0.1.30); leptris = Moxml facade on the leptris adapter. " \
      "Ruby #{RUBY_VERSION}, #{REPS} repetitions, load " \
      "#{load_average.round(2)}.",
      "",
      "| Row | Nokogiri us | Native us | Native x | Leptris us | Leptris x |",
      "| --- | ----------- | --------- | -------- | ---------- | --------- |",
    ]
    results.each do |row|
      lines << format(
        "| `%<row>s` | %<base>.1f | %<nat>.1f | %<nr>.2fx | %<lep>.1f | %<lr>.2fx |",
        row: row["row"], base: row["baseline_us"], nat: row["native_us"],
        nr: row["native_ratio"], lep: row["leptris_us"],
        lr: row["leptris_ratio"]
      )
    end
    File.write(MARKDOWN_PATH, "#{lines.join("\n")}\n")
    warn "native scoreboard: wrote #{MARKDOWN_PATH}"
  end

  def enforce_lock(results)
    failures = results.select { |row| row["native_ratio"] < FLOOR }
    return if failures.empty?

    warn "native scoreboard lock FAILED (native rows below #{FLOOR}x):"
    failures.each do |row|
      warn format("  %-28<row>s %6.2<ratio>fx",
                  row: row["row"], ratio: row["native_ratio"])
    end
    exit 1
  end
end

NativeScoreboard.run
