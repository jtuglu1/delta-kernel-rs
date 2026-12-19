# Snapshot building continuation

Source baseline: `b4e09a23af50a478052fdbf81b816238cbbc1826`.
Read [FINDINGS.md](FINDINGS.md) before investigating a candidate.

## Scope and assumptions

This pass checks full and incremental snapshot reconstruction, legitimate exported hints,
checkpoints, CRC selection and advancement, transaction retention, domain tombstones, and
compacted commit coverage. The target is storage-backed state reconstruction (Specular category
A), with immutable, protocol-correct commit contents. The model focuses on replay-source selection;
Rust tests cover reconstructed table state.

The tests use real Kernel APIs and an in-memory object store. They compare the same target
version, using a hand-specified history as the state oracle. The matrix varies checkpoint/CRC
positions, cleanup, overlapping compactions, disabled/unlimited CRC replay, transaction retention,
and CRCs retained only by cached snapshots. An expired newest transaction must suppress an older
transaction for the same app. A transaction without `lastUpdated` is retained by the existing
snapshot lookup and imperative checkpoint APIs.

The first retention run incorrectly expected transactions without `lastUpdated` to expire. Its
failures were a test-oracle error. The expectation was corrected against `SetTransaction::is_expired`
and the imperative reconciliation contract; production code was not changed.

The declarative checkpoint predicate has different missing-timestamp behavior. That difference
was explicitly discussed in [PR 3816](https://github.com/delta-io/delta-kernel-rs/pull/3816), and
related CRC behavior is under discussion in
[PR 4387](https://github.com/delta-io/delta-kernel-rs/pull/4387). It is recorded as known behavior,
not a new finding from this pass.

## Replay-cover model

`ReplayCover.tla` translates `LogSegment::find_commit_cover_paths_in_range` and
`LogSegment::complete_commit_cover`. The checked inventory contains every subset of original
commits and compactions on versions 0 through 3, every nonempty range ending at version 3,
and required-original selections at either endpoint. Required originals must be present in the
supplied inventory. Compactions remain whole and cannot contain required originals.

The model separates ascending greedy selection, descending viable-suffix construction, and
following the suffix choices. An independent interval-graph oracle determines whether a complete
non-overlapping cover exists. The substantive invariant requires the implementation to find one
whenever the oracle can. Other invariants check range boundaries, replay overlap, and required
originals. The caller still validates the requested lower bound when inventories contain gaps.

`replay-cover.cfg` preserves the implementation's fallback.
`replay-cover-greedy-control.cfg` removes that existing guard to check sensitivity to a greedy
dead end. Its counterexample is a mutation control, not evidence of a current implementation bug.

The model does not interpret file contents, prove CRC arithmetic, model catalog ratification,
enumerate concurrent I/O schedules, or check liveness. The snapshot matrix and publication models
provide separate concrete and bounded coverage; combining their results is not a whole-Kernel
correctness proof. Implementation trace validation was not performed.

## Coverage audit

The corrected snapshot matrix passed all 192 cases. SANY parsed the replay-cover model, and
`replay-cover.cfg` completed with 42,537 generated/distinct states and no violation. The
greedy-only mutation control violated `CoversReachableRange` in a five-state counterexample.
Specular's output reader parsed that counterexample. No new correctness bug was reproduced.
Workspace Clippy with warnings denied and strict rustdoc passed. The all-features workspace
test/doctest run passed with 26,712 passed, zero failed, and 84 ignored. See
[the structured results](snapshot-building-results.json) for commands and model outcomes.

| Requested behavior | Evidence |
| --- | --- |
| Full and incremental snapshot construction | `specular_snapshot_build_paths_agree_on_state_changes` in `kernel/src/snapshot/incremental.rs` |
| Hints | Legitimate export/restore paths in the same matrix; existing compaction-backed hint regressions |
| Checkpoints and cleanup | Checkpoints before/at the target and deletion of older original commits in the matrix |
| CRC state | On-disk CRCs, CRCs at the target, cached CRCs without their disk files, and disabled/unlimited advancement |
| Transactions and domains | Live/expired/missing-timestamp transaction lookups and deleted/live domain assertions |
| Compacted commits | Matrix with reconciled overlapping compactions; all replay-cover invariants enabled in both configurations |
| Catalog-tail publication | Separate `ConcurrentPublish.tla` suite and expanded Rust publication regression; tracked publication-refresh TODOs are excluded from novelty claims |
