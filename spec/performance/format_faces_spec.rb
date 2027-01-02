# frozen_string_literal: true

require "spec_helper"
require "support/allocation_helper"

# Format-face performance gates (moxml#1002).
#
# The format faces are the model layer canon consumes instead of
# calling the engine gems directly, so their hot operations (parse and
# serialize) stay within a declared gate of the direct engine call:
#
# * allocation budgets are deterministic — the facade pays a small
#   constant over the engine call (argument coercion, UTF-8 gate,
#   error translation), never a per-value wrapper;
# * wall-clock ratios are best-of rounds against the direct engine
#   call in the same process, with generous ceilings that trip only on
#   an asymptotic regression.
#
# JSON serialization's higher ratio ceiling is the non-finite policy
# scan: NaN/Infinity refusal is model-side until the engine exposes a
# configurable policy (leptris/yeptris#2032). The scan is a single
# iterative walk bounded by the engine's 1000-level depth cap, and it
# costs nothing on values without floats beyond that walk.
RSpec.describe "format face performance gates (moxml#1002)", :performance do
  if ENV["RUN_PERFORMANCE"]
    let(:json_small) do
      '{"name":"Ada","n":1,"f":1.5,"ok":true,"list":[1,"two"],' \
        '"nested":{"k":"v"}}'
    end
    let(:json_large) do
      rows = Array.new(2000) do |i|
        %({"id":#{i},"name":"item #{i}","tags":["a","b"],"v":#{i}.5})
      end
      "[#{rows.join(',')}]"
    end
    let(:yaml_small) { "name: Ada\nitems:\n  - one\n  - two\ncount: 3\n" }
    let(:yaml_large) do
      rows = Array.new(1000) do |i|
        "item#{i}: {id: #{i}, name: \"n#{i}\", ok: true}"
      end
      "#{rows.join("\n")}\n"
    end
    let(:toml_small) { "title = \"T\"\n[server]\nport = 8080\n" }
    let(:value) { { "name" => "Ada", "items" => [1, 2] } }
    let(:pretty_value) do
      Array.new(2000) do |i|
        { "id" => i, "name" => "item #{i}", "tags" => %w[a b],
          "v" => i + 0.5 }
      end
    end

    before do
      # Warm every face (autoloads, engine constants) before any
      # allocation or timing window opens.
      Moxml::JSON.parse(json_small)
      Moxml::JSON.serialize(value)
      Moxml::YAML.parse(yaml_small)
      Moxml::TOML.parse(toml_small)
      Moxml::JSON.parse(json_large)
      Moxml::JSON.serialize_pretty(pretty_value)
      Yeptris::JSON.load(json_small)
      Yeptris::JSON.dump(value)
      Yeptris::JSON.dump(pretty_value, pretty: true, indent: "  ")
      Yeptris::YAML.load(yaml_small, schema: yaml_schema)
      Teptris::TOML.load(toml_small)
    end

    def yaml_schema
      :core_12 # rubocop:disable Naming/VariableNumber
    end

    def best_of(rounds = 5)
      best = nil
      rounds.times do
        GC.start
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        yield
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        best = elapsed if best.nil? || elapsed < best
      end
      best
    end

    def assert_ratio(label, direct, facade, ceiling)
      direct_time = best_of { direct.call }
      facade_time = best_of { facade.call }
      ratio = facade_time / direct_time
      expect(ratio).to be <= ceiling,
                       "#{label}: facade #{format('%.3f', facade_time * 1000)}ms " \
                       "vs direct #{format('%.3f', direct_time * 1000)}ms " \
                       "(#{format('%.2f', ratio)}x, ceiling #{ceiling}x)"
    end

    it "stays within the allocation gate against direct engine calls" do
      direct_parse = AllocationHelper.count_allocations do
        Yeptris::JSON.load(json_small)
      end
      facade_parse = AllocationHelper.count_allocations do
        Moxml::JSON.parse(json_small)
      end
      expect(facade_parse).to be <= direct_parse + 20

      direct_dump = AllocationHelper.count_allocations do
        Yeptris::JSON.dump(value)
      end
      facade_dump = AllocationHelper.count_allocations do
        Moxml::JSON.serialize(value)
      end
      expect(facade_dump).to be <= direct_dump + 20

      direct_yaml = AllocationHelper.count_allocations do
        Yeptris::YAML.load(yaml_small, schema: yaml_schema)
      end
      facade_yaml = AllocationHelper.count_allocations do
        Moxml::YAML.parse(yaml_small)
      end
      expect(facade_yaml).to be <= ((direct_yaml * 3) + 20)

      direct_toml = AllocationHelper.count_allocations do
        Teptris::TOML.load(toml_small)
      end
      facade_toml = AllocationHelper.count_allocations do
        Moxml::TOML.parse(toml_small)
      end
      expect(facade_toml).to be <= ((direct_toml * 3) + 10)
    end

    it "keeps JSON parse within the gate of the direct engine call" do
      assert_ratio("json parse small",
                   -> { Yeptris::JSON.load(json_small) },
                   -> { Moxml::JSON.parse(json_small) }, 6)
      assert_ratio("json parse large",
                   -> { Yeptris::JSON.load(json_large) },
                   -> { Moxml::JSON.parse(json_large) }, 3)
    end

    it "keeps JSON serialize within the gate of the direct engine call" do
      assert_ratio("json serialize",
                   -> { Yeptris::JSON.dump(value) },
                   -> { Moxml::JSON.serialize(value) }, 15)
    end

    it "keeps the pretty-document lane within the native speed and allocation gate" do
      direct = lambda do
        Yeptris::JSON.dump(pretty_value, pretty: true, indent: "  ")
      end
      native = lambda { Moxml::JSON.serialize_pretty(pretty_value) }

      expect(native.call).to eq(direct.call)

      direct_allocations = AllocationHelper.count_allocations { direct.call }
      native_allocations = AllocationHelper.count_allocations { native.call }
      message = "json pretty allocations: native #{native_allocations} vs " \
                "per-node #{direct_allocations} (expected at least 5x fewer)"
      expect(native_allocations).to be <= (direct_allocations / 5), message

      assert_ratio("json pretty document", direct, native, 0.5)
    end

    it "keeps YAML parse within the gate of the direct engine call" do
      assert_ratio("yaml parse small",
                   -> { Yeptris::YAML.load(yaml_small, schema: yaml_schema) },
                   -> { Moxml::YAML.parse(yaml_small) }, 5)
      assert_ratio("yaml parse large",
                   -> { Yeptris::YAML.load(yaml_large, schema: yaml_schema) },
                   -> { Moxml::YAML.parse(yaml_large) }, 5)
    end

    it "keeps TOML parse within the gate of the direct engine call" do
      assert_ratio("toml parse",
                   -> { Teptris::TOML.load(toml_small) },
                   -> { Moxml::TOML.parse(toml_small) }, 5)
    end
  else
    it "skips format face performance gates unless RUN_PERFORMANCE is set" do
      skip "Format face gates run only with RUN_PERFORMANCE=1 (rake spec:performance)"
    end
  end
end
