# Performance scoreboard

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
| `xpath //field (each)` | iterate every result (wrapper materialization) | structural |
| `attr pairs listing` | collect `[name, value]` for every record | parity |
| `build add_element` | create + attach 300 records x 4 fields with attrs and text | structural |
| `walk+read (warm)` | traverse a pre-parsed document, read name + text | structural |
| `walk+read (cold)` | parse + the same traversal | structural |
| `children recursion (cold)` | parse + recurse via `children` filtering elements | structural |
| `plan records (typed)` | compiled `Moxml::Plan` vs the hand-written typed walk | data API |

**Parity rows** are the commitment: the lock fails below a 0.95
measurement floor. **Structural rows** are measured and trend-locked
(no row may regress >10% against the committed baseline), but they
are known to be below parity — the gaps are listed below. **Data
API** rows are informational: they show what consumers gain by using
the record APIs instead of node-by-node access.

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

Rows with a tracked upstream regression or a decided permanent trade
are logged as paused and do not fail the lock (`KNOWN_REGRESSIONS` in
`scoreboard.rb`); they stay measured and published. The structural
rows below parity are a decided permanent trade (moxml-ruby#834): the
mechanism is the per-node / per-result wrapper mint, not evaluator
work.

- `walk+read (cold)` / `children recursion (cold)`: every node the
  facade hands a consumer is a contract-carrying wrapper with its own
  identity/invalidation state (the leptris C mint allocates the
  wrapper; the first `prime_contract` write allocates its ivar table),
  while nokogiri hands out thin handles. StackProf on the cold walk:
  54% `Leptris::XML::NativeNode#children` (engine mint), 29.5%
  `NodeSet#adopt_prewrapped` + `prime_contract`, 99.95% of CPU samples
  in GC marking/sweeping — GC/churn-bound. The engine asks
  leptris-ruby#527/#622 answered (hot C readers, klass-injected mint,
  set-attribute) and lifted the parity rows; a non-allocating wrapper
  or GC-surviving bulk mint is tracked at leptris-ruby#808.
- `xpath //field (each)`: the NodeSet machinery itself is at parity or
  better (iterating a materialized set ~55 us vs nokogiri ~90 us; a
  fresh lazy `xpath` eval is 3x nokogiri's). The gap is the per-result
  engine C bulk mint (`xpath_result_rows_bulk`) that the scoreboard's
  per-sample `GC.start` makes every sample re-pay — the weakly-held
  wrappers drop between samples, while nokogiri re-creates nodes with
  plain allocations.
- `build add_element`: the engine's `NativeNode#add_element_full`
  construction crossing is 59% of the build time (0.82x-0.91x across
  runs).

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

Facade-side wins already landed for the structural rows: single-crossing
`add_element` construction, native `set_binding_text` without a
binding-twin mint per write, the generation memo no longer writing on
every `children` read, and the per-visit adoption probes collapsed to
first-touch. The remaining floor is the wrapper mint itself
(leptris-ruby#808).

Numbers move by a few percent between runs; the lock's 10% tolerance
is the regression tripwire, not a claim of precision. The committed
baseline is a reference measured on a shared machine — regenerate it
on a quiet machine (the `performance` workflow uploads its measured
`scoreboard.json` as an artifact) before treating a lock failure as
a regression.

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
