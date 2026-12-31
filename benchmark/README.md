# Performance scoreboard

See [CROSS_RUNTIME.md](CROSS_RUNTIME.md) for the cross-runtime performance and memory budget contract (`benchmark/cross_runtime_budgets.rb`, moxml-ruby#970).

See [docs/_pages/xslt.adoc](../docs/_pages/xslt.adoc) and `benchmark/xslt_streaming_results.json` for the bounded-memory XSLT record-streaming benchmark (`benchmark/xslt_streaming_bench.rb`, moxml-ruby#964).

`benchmark/scoreboard.rb` is the published performance surface
(TODO.sota/04). It answers one question for every operation a
consumer runs: **how does moxml on its fastest engine lane compare
with raw nokogiri on the same operation?**

## Protocol

- **CPU time medians** (`CLOCK_PROCESS_CPUTIME_ID`), not wall time —
  scheduler noise never becomes a performance claim.
- **Interleaved A/B**: baseline and candidate alternate every
  repetition in the same thermal window; warmups are discarded and
  GC runs between samples. The ratio is `median(baseline) /
  median(candidate)`; `> 1.0x` means moxml is faster.
- **Load gate**: the harness refuses to report when the 1-minute
  load exceeds half the CPU count. `SCORE_FORCE=1` overrides for
  smoke runs only — such numbers are not publishable.
- Rows name the exact operation measured; lazy and materialized
  XPath results are separate rows because they cost different things.
- The pair is **moxml + leptris latest**; the baseline is raw
  nokogiri on the same document.

## Rows

| Row | Operation | Kind |
| --- | --------- | ---- |
| `parse` | `Nokogiri::XML` vs `ctx.parse` on the catalog document | parity |
| `serialize` | `doc.to_xml` | parity |
| `xpath //field (count)` | node-set cardinality, nothing materialized | parity |
| `xpath //field (each)` | iterate every result (lazy identity rows) | parity |
| `attr pairs listing` | collect `[name, value]` for every record | parity |
| `build add_element` | create + attach 300 records x 4 fields with attrs and text | parity |
| `build Builder DSL` | the `Moxml::Builder` DSL against `Nokogiri::XML::Builder` | parity |
| `walk+read (warm)` | traverse a pre-parsed document, read name + text | parity |
| `walk+read (cold)` | parse + the same traversal | parity |
| `children recursion (cold)` | parse + recurse via `children` filtering elements | parity |
| `plan records (typed)` | compiled `Moxml::Plan` vs the hand-written typed walk | data API |

**Parity rows** are the commitment: the lock fails below a 0.95
measurement floor and trend-locks every row against the committed
baseline (10% regression tolerance). The structural traversal and
build rows joined parity with moxml-ruby#921. **Data API** rows are
informational: they show what consumers gain by using the record
APIs instead of node-by-node access. The committed
`benchmark/scoreboard.json` baseline predates #921, so its generated
block below still lists those rows as structural and has no Builder
row; a publishable re-measure (the `performance` or release workflow)
refreshes both the JSON and the blocks.

## Commands

```bash
# Every row, human-readable
bundle exec rake benchmark:scoreboard

# One or more rows
SCORE_ROWS="parse,serialize" bundle exec ruby benchmark/scoreboard.rb

# Another engine lane
SCORE_ADAPTER=nokogiri bundle exec ruby benchmark/scoreboard.rb

# Machine-readable results (protocol metadata + rows)
SCORE_JSON=benchmark/scoreboard.json bundle exec ruby benchmark/scoreboard.rb

# CI lock: parity rows >= 1.0x, and no row > 10% below the baseline
SCORE_LOCK=1 SCORE_BASELINE=benchmark/scoreboard.json \
  bundle exec ruby benchmark/scoreboard.rb
```

Rows whose ratio swings with the runner window (the tiny count and
attribute-pairs rows) are logged as paused and stay published without
failing the lock (`KNOWN_REGRESSIONS` in `scoreboard.rb`); every other
row is parity-gated.

What closed the structural gap (leptris-ruby#808, moxml-ruby#921):

- `walk+read (cold)` / `children recursion (cold)`: on bindings with
  the embedded contract slots (leptris-ruby#808) the wrapper state
  (native self, context, adapter, parent link, document-state stamp,
  children memo and generation) lives in native struct slots and the
  hot `children`/`text` and prewrapped `NodeSet#each` faces run in C
  (measured 1.00x / 1.23x on the 300-record catalog). The pure-Ruby
  lane serves lazy identity rows — C-minted wrappers with no Ruby
  ivar table until touched. Document-level entity/keep flags and the
  context live in one shared per-document state word that rows read
  by reference; a flag flip updates it in place, and a clean-parsed
  document that later turns entity-bearing deopts the hot raw text
  reader so `text` restores markers. `NodeSet::IdentityRowSet` serves
  children/elements rows without per-node adoption or priming, and
  element lists filter the primed child memo instead of crossing to
  the C element-children fetch.
- `xpath //field (each)`: compiled handles and expression gate
  verdicts are cached per `Context` (one Hash lookup instead of the
  shared LRU Mutex probes), namespace evaluation reuses the cached
  pairs-set pointer, and the deferred bulk row mint is promoted once
  on iteration.
- `build add_element`: single-crossing unprimed construction (no
  contract ivars per node), `attach` skips the wrapper-side parent
  link the engine resolves natively, childless text writes skip the
  document-wide wrapper-cache clear, and the name-validation cache is
  a main-Ractor memo.
- `build Builder DSL`: the markup-accumulating face writes tag and
  attribute markup straight into one buffer (no per-element hash copy
  or temporary open-tag string) and skips the escape gsub when a
  value carries no escapable character.
- `elements` accessor: warm traversal is ~1.6x nokogiri, while cold
  recursion stays ~0.6x — the C `element_children` face has no
  version memo and every leaf pays a NodeSet boundary. Tracked as the
  remaining pure-Ruby gap; `children` is the parity row.

A smoke run on a loaded machine:

```bash
SCORE_FORCE=1 SCORE_REPS=5 bundle exec ruby benchmark/scoreboard.rb
```

## Honest status

Reference run (generated; do not edit by hand — `SCORE_PUBLISH=1`
rewrites this block and `docs/_pages/performance.adoc`):

<!-- SCOREBOARD:BEGIN -->
| Row | Ratio | Kind | Status |
| --- | ----- | ---- | ------ |
| `parse` | 5.71x | parity | met |
| `serialize` | 2.06x | parity | met |
| `xpath //field (count)` | 1.23x | parity | met |
| `xpath //field (each)` | 0.40x | structural | tracked (below parity), paused: permanent trade #834: per-result wrapper mint repaid per sample after GC.start (engine C bulk mint; a materialized set iterates at parity) |
| `attr pairs listing` | 6.79x | parity | met |
| `build add_element` | 0.91x | structural | tracked (below parity), paused: permanent trade #834: engine add_element_full construction crossing (59% of the build; 0.82x-0.91x across runs) |
| `walk+read (warm)` | 1.02x | structural | tracked (at parity), paused: runner-window variance (2026-10-26/27: 0.54x-0.76x across runs) |
| `walk+read (cold)` | 0.26x | structural | tracked (below parity), paused: permanent trade #834: per-node wrapper mint + GC churn (engine children mint; ask leptris-ruby#808) |
| `children recursion (cold)` | 0.30x | structural | tracked (below parity), paused: permanent trade #834: per-node wrapper mint + GC churn (engine children mint; ask leptris-ruby#808) |
| `plan records (typed)` | 1.21x | data | informational |
<!-- SCOREBOARD:END -->

The parity claim is gated: `spec/performance/structural_parity_spec.rb`
(run by `rake spec:performance` in CI) locks the cold-walk, children,
build, Builder and repeated-XPath allocation budgets and the
per-context cache reuse, so a regression that brings back per-node
adoption, priming or per-query cache churn fails the performance
leg.

A `SCORE_FORCE=1` smoke run of the moxml-ruby#921 branch on a busy
shared M1 (Ruby 4.1.0, leptris 1.10.27.0, 1-minute load 92.8, 9
repetitions) measured every parity row at or above the 0.95 floor
(directional only — `SCORE_FORCE=1` overrides the load gate, so these
are not publishable):

| Row | Ratio | Kind |
| --- | ----- | ---- |
| `parse` | 2.98x | parity |
| `serialize` | 1.95x | parity |
| `xpath //field (count)` | 1.76x | parity |
| `xpath //field (each)` | 1.46x | parity |
| `attr pairs listing` | 7.33x | parity |
| `build add_element` | 1.09x | parity |
| `build Builder DSL` | 2.15x | parity |
| `walk+read (warm)` | 1.26x | parity |
| `walk+read (cold)` | 0.97x | parity |
| `children recursion (cold)` | 1.23x | parity |
| `plan records (typed)` | 1.09x | data |

The committed `benchmark/scoreboard.json` baseline remains the
2026-12-28 quiet-machine reference; regenerate it on a quiet machine
(the `performance` workflow uploads its measured `scoreboard.json` as
an artifact, and the release workflow commits the refreshed baseline
and blocks) before treating a lock failure as a regression.

Numbers move by a few percent between runs; the lock's 10% tolerance
is the regression tripwire, not a claim of precision.

## Native engine scoreboard (moxml-ruby#881)

`benchmark/native_scoreboard.rb` applies the same protocol to the
opt-in `Moxml::Native` Rust lane (magnus 0.9.5 / moxml-rs 0.1.19)
against raw Nokogiri and the leptris adapter lane. Every repetition
runs all three lanes back to back in a rotated order; warmups are
discarded, GC runs between samples, and the same load gate applies
(`SCORE_FORCE=1` is a smoke override only). The rows are the same
operations as above; the native ratio is `median(nokogiri) /
median(native)` and the leptris ratio is `median(nokogiri) /
median(leptris)`.

```bash
bundle exec rake native:build
bundle exec ruby benchmark/native_scoreboard.rb
SCORE_ROWS="parse,serialize" bundle exec ruby benchmark/native_scoreboard.rb
SCORE_JSON=/tmp/native-scoreboard.json bundle exec ruby benchmark/native_scoreboard.rb
SCORE_LOCK=1 bundle exec ruby benchmark/native_scoreboard.rb  # native rows >= 1.0x
```
