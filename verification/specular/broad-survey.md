# Statistics, incremental listings, and DV/CDF survey

Investigated source: `327400c79863c55f5f3778c419625d7b2d5d9520` on
`research/specular-current-main`. This extends the [snapshot pass](snapshot-building.md).
No new correctness bug was reproduced, and production behavior was not changed.

## Executed Rust API checks

| Area | Check | Result |
| --- | --- | --- |
| Statistics and data skipping | Write real Parquet data; compare a predicate evaluated on the original rows with the same predicate reapplied to scan output after skipping. Vary JSON/checkpoint reads, none/name/id column mapping, and enabled/disabled statistics indexing. | 48 cases passed, containing 3,288 predicate comparisons. |
| Incremental file-list cache | Generate every three-operation history from re-add, remove, and two-file replacement operations. Apply each returned `removes U duplicate_adds` mask and streamed Add rows to the corresponding base; compare membership and multiplicity with chronological replay. | 64 histories, six version ranges, three JSON batch sizes: 1,152 comparisons passed. |
| CDF with deletion vectors | Derive changes from successive ordinary snapshot reads of the existing `cdf-table-with-dv` fixture, then compare every inclusive CDF range with the derived insert/delete/version tuples. | 28 ranges at four batch sizes: 112 comparisons passed. |

The statistics values include empty and NUL strings, ASCII/Unicode truncation boundaries,
unrepresentable truncated string upper bounds, microsecond timestamps on both sides of the epoch,
decimal(38,6) values whose unscaled values exceed 64 bits, infinities, subnormals, signed zero, and
positive/negative NaNs. Null-only files are included. The row oracle uses DefaultEngine's ordinary
predicate evaluator without consulting file statistics; it checks skipping and persistence against
that engine's semantics, not against another SQL engine.

The incremental cache test intentionally keeps row multiplicity in the reconstructed listing:
turning both sides into sets before comparison would hide a missing duplicate-Add mask. This new
generated matrix covers ordinary file keys, without predicates or metadata evolution. Existing
DV-key and predicate tests remain separate coverage.

The CDF fixture includes deletes, restores, and a transition that restores some rows while deleting
others. The ordinary scan and CDF reconstruction use different mask algorithms. Comparing each
range with successive snapshot membership also checks change direction, commit version, and
duplicate rows, rather than comparing only total row counts or two CDF batch sizes.

Run the added tests from the repository root:

```bash
cargo test --locked --offline -p delta_kernel --test integration --all-features \
  specular_stats_skipping_preserves_matching_rows
cargo test --locked --offline -p delta_kernel --test incremental_scan --all-features \
  specular_incremental_cache_matches_chronological_replay
cargo test --locked --offline -p delta_kernel --test integration --all-features \
  specular_cdf_dv_ranges_match_snapshot_row_differences
```

## DV/CDF bounded model

[`CdfDvBatches.tla`](CdfDvBatches.tla) translates:

- `resolve_scan_file_dv` in `kernel/src/table_changes/resolve_dvs.rs`: paired DV set differences,
  ordinary Add/Remove deletion masks, and omission of empty change sets.
- `treemap_to_bools_with` and `split_vector` in `kernel/src/actions/deletion_vector.rs`: finite
  masks ending at their last marked row, splitting, extension, and exhausted `None` masks.
- `read_scan_file` in `kernel/src/table_changes/scan.rs`: preserving physical row positions,
  extending paired masks with false, and retaining select-none after a paired mask is exhausted.

For each file size from one through six, the current configuration enumerates every before/after
DV subset, paired and ordinary Add/Remove modes, and every positive-size partition into read
batches. The invariant compares every emitted prefix with an independent visible-row membership
oracle. The resolved sides can advance in either order because their mask state is independent.
Empty read batches are stutters. No fairness or unconditional liveness property is claimed.

| Configuration | Outcome |
| --- | --- |
| `cdf-dv-batches.cfg` | Completed: 1,169,832 generated states, 241,594 distinct states, no violation. |
| `cdf-dv-batches-extension-control.cfg` | Expected `EmitsExactlyVisibleChanges` violation, two-state trace. Artificially extends paired masks with true. |
| `cdf-dv-batches-exhaustion-control.cfg` | Expected `EmitsExactlyVisibleChanges` violation, three-state trace. Artificially removes the exhausted-pair guard. |

Both controls use two physical rows, a transition deleting row 0, and incorrectly emit a deletion
for unchanged row 1. The first does so within a single read batch; the second does so after the
one-element mask has been consumed by an earlier batch. Current Rust contains both guards.
These controls are not reports of implementation defects.

DV serialization, I/O failures, invalid descriptors, schema evolution, and row-group pruning are
outside this model. The actual CDF data-file read passes no Parquet predicate, so the model keeps
physical row positions. This checks a hand translation, not Rust itself. Implementation trace
validation was not performed.

## Prior reports and candidate dispositions

Full bodies and comment threads for these seven issues were checked before investing in duplicate
reproductions. They are not new findings from this pass:

| Report | Disposition |
| --- | --- |
| [2945](https://github.com/delta-io/delta-kernel-rs/issues/2945): a pruned newer Add allows an older Add to survive full replay | Still acknowledged in `AddRemoveDedupVisitor::is_valid_add`. The parse-error fallback is separate; it does not fix successful pruning before deduplication. Incremental replay does record pruned keys. No duplicate reproduction was added. |
| [3060](https://github.com/delta-io/delta-kernel-rs/issues/3060): restoring DV rows can invalidate preserved bounds | Known replacement-DV statistics problem; excluded from novelty. |
| [3996](https://github.com/delta-io/delta-kernel-rs/issues/3996): DV cardinality versus physical record count | Known validation report; excluded from novelty. |
| [4632](https://github.com/delta-io/delta-kernel-rs/issues/4632): unmatched declarative DV requests | Known report. This revision's declarative commit assembly explicitly rejects nonempty DV updates, so a successful declarative DV commit is not an admissible trigger here. |
| [4657](https://github.com/delta-io/delta-kernel-rs/issues/4657): a growing DV with `dataChange=false` and no compensating Add | Known write-validation report; excluded from novelty. |
| [2198](https://github.com/delta-io/delta-kernel-rs/issues/2198): raw versus encoded path identity | Known replay-identity report; excluded from novelty. |
| [2869](https://github.com/delta-io/delta-kernel-rs/issues/2869): write-validation tracker | Its latest comment says the concrete required-field, partition-key, and uniqueness checks are implemented; the stale checkbox is not a new gap. |

Additional source-review dispositions:

- A max string bound may be omitted for a multibyte string whose byte length exceeds the cap while
  its character length does not. Omission is conservative; incorrect rows were not demonstrated.
- `duplicate_adds` contains only emitted live Adds. A predicate-pruned metadata re-add can therefore
  leave a stale base entry under the documented mask composition. With unchanged row membership,
  valid conservative statistics, and predicate reapplication, this does not establish an incorrect
  row read. Metadata changes affecting logical values require a separate reachability and protocol
  analysis; this pass assigns no confirmed-bug priority.
- Checkpoint partition cast rewrites are not sufficient evidence of unsound skipping: the Parquet
  statistics evaluator rejects unsupported cast evaluation.
- Ordinary scan and CDF physical reads omit the Parquet predicate. Row-group pruning therefore
  does not shift the physical positions used by the DV masks in these paths.

The maintainer's P0/P1/P2 rankings in [FINDINGS.md](FINDINGS.md) remain unchanged. No new P0, P1, or
P2 was confirmed by this pass; no priority is inferred merely from an unchecked suspicion or the
fact that a prior issue remains open.

## Validation and retained evidence

The focused test commands above passed. SANY parsed the model, and TLC completed the recorded
configuration and both expected controls. Workspace validation is recorded in
[`broad-survey-results.json`](broad-survey-results.json).

Workspace Clippy and strict rustdoc passed. The all-features workspace test/doctest run completed
with 26,767 passed, zero failed, and 84 ignored. Stable formatting passed; nightly-only formatter
settings were not checked. The separate `integration-tests` workspace and alternate Arrow-version
matrix were not run.

Raw execution receipts, logs, issue discussions, control traces, the modeling brief, and a source
restore patch are retained with the investigation archive. Only public source and public issue
information support the branch artifacts. The temporary investigation directory is
`.specular-lite/broad-survey/`; the committed tests, model, report, and results retain the work in a
fresh checkout of the research branch.
