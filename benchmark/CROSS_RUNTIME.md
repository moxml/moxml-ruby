# Cross-runtime performance and memory budgets (moxml-ruby#970)

`benchmark/cross_runtime_budgets.rb` runs the same generated XML catalogs
(50 / 500 / 5,000 records) across the available moxml runtimes and records:

- parse, serialize and XPath latency (median and p99) per workload;
- peak allocation bytes where the runtime can measure it (Rust counting
  allocator, Python `tracemalloc`, Node heap delta);
- Ruby GC allocation count and process RSS;
- runtime startup latency (require/import/load);
- WASM bundle size when a `moxml_bg.wasm` bundle is present.

The ceilings live in `benchmark/cross_runtime_budgets.json`. `--check`
exits non-zero when a measured value exceeds its budget; the default report
is human-readable markdown, `--json` emits the machine-readable schema
`moxml-cross-runtime-budgets/1`.

**Load gate (same policy as `benchmark/scoreboard.rb`):** when the 1-minute
load average exceeds half the CPU count, `publishable` is `false`,
`load_gate` records `overloaded`, measurements are informational and budget
violations are not enforced; set `BENCH_FORCE=1` only for smoke runs on
loaded machines (it still leaves `publishable: false`). Publish budget
results from a quiet runner (or the scheduled CI lane). The testsuite-side
copy lives at `moxml-testsuite/benchmarks/cross_runtime_budgets.rb`.

## Run

```sh
# Ruby lane in-process (default runtimes list, unavailable runtimes skipped)
bundle exec ruby benchmark/cross_runtime_budgets.rb

# Enforce budgets in CI / release checks
bundle exec ruby benchmark/cross_runtime_budgets.rb --check

# Include Rust/Python/TypeScript when the runners/installations exist
MOXML_RS_BENCH=/path/to/cross_runtime_bench \
MOXML_PYTHON=/path/to/venv-with-moxml/bin/python \
MOXML_NODE_DIR=/path/to/dir-with-@moxml/node_modules \
  bundle exec ruby benchmark/cross_runtime_budgets.rb --runtimes ruby,rust,python,typescript --json
```

Rust runner: `examples/cross_runtime_bench.rs` in `moxml/moxml-rs` (build with
`cargo build --release --example cross_runtime_bench`), or set
`MOXML_RS_DIR` to a moxml-rs checkout to invoke it through Cargo.
Python/Node lanes run when `python3 -c 'import moxml'` and
`node -e 'require("@moxml/moxml")'` succeed; otherwise they are reported in
`skipped` with a reason.

## Relationship to the existing scoreboards

- `benchmark/scoreboard.rb` remains the parity/regression lock for the Ruby
  lanes against Nokogiri (`rake benchmark:lock`, weekly `performance`
  workflow).
- `benchmark/native_scoreboard.rb` compares the native Rust lane, leptris
  adapter and Nokogiri within Ruby.
- `bench/compare/` in moxml-rs compares Rust parsers and libxml2 directly.
- This runner adds the cross-runtime workload/budget contract: the same
  inputs, metric shape and ceilings across Ruby, Rust, Python and
  TypeScript/WASM, plus startup and WASM size.

Budgets are intentionally conservative ceilings for regression detection,
not a claim of identical performance across runtimes. Publish measurements
with the commit, hardware, runtime versions and budget file revision.
