# Delta Kernel protocol checks with Specular

These are bounded checks of hand-translated algorithms, not verification of Rust. Each finding
below has a Rust regression at the affected API. Read [FINDINGS.md](FINDINGS.md) before continuing
the search. It records known reports, candidate dispositions, completed checks, and limitations.
Keep that ledger and the reproduction artifacts committed on this branch so a fresh checkout
retains the investigation state.

## Statistics, incremental listings, and DV/CDF

The [broader survey](broad-survey.md) adds real-API differential tests for statistics/skipping,
incremental file-list caches, and CDF changes compared with successive snapshots. It found no new
correctness bug. `CdfDvBatches.tla` checks every DV transition and batch partition for files of up
to six rows; its two artificial mutation controls demonstrate why the existing paired-mask
extension and exhaustion guards are necessary. Exact results and limits are in
[broad-survey-results.json](broad-survey-results.json).

## Snapshot building and compacted replay

The [snapshot continuation](snapshot-building.md) checks full and incremental construction,
exported hints, checkpoint and CRC positions, cached CRCs, transaction retention, domain
tombstones, and overlapping reconciled compactions:

```bash
cargo test --locked -p delta_kernel --lib --all-features \
  specular_snapshot_build_paths_agree_on_state_changes
```

`ReplayCover.tla` checks the compaction-selection algorithm against an independent interval-graph
oracle. `replay-cover.cfg` preserves the implementation's viable-suffix fallback.
`replay-cover-greedy-control.cfg` removes that fallback to demonstrate a greedy dead end. The
control must violate `CoversReachableRange`; it does not represent a current-code bug.

## Publication retry after cleanup

The [Delta protocol's cleanup rule][cleanup] lets a writer remove the staged file at a retained
checkpoint version while keeping the published JSON. A retry could stop at that version: the
default engine tried to read the missing source before checking for the existing destination.
It now returns `FileAlreadyExists` if the destination exists, without replacing it. If neither
file exists, it still returns the source error. A regression retries a partially published batch
after staged-file cleanup and verifies that publication resumes without skipping a version.

```bash
cargo test -p delta-kernel-unity-catalog --all-features publish_retries_after_cleanup_of_an_already_published_staged_commit
```

`PublishRetry.tla` models publication and cleanup. `publish-retry.cfg` passes 80 distinct
states; `publish-retry-source-first.cfg` reproduces the old behavior and must exit 12.

## Publication order at the batch boundary

A batch can be contiguous internally and still start after a gap. To enforce the
[publication order rule][publishing], Unity Catalog checks the first commit's published
predecessor before copying. If cleanup removed the predecessor, publication may continue only
if the first commit is already published. The regression verifies both rejection before any
copy and successful retry after cleanup. This check adds one storage HEAD to the usual path.

```bash
cargo test -p delta-kernel-unity-catalog --all-features publish_requires_a_predecessor_for_the_first_new_commit
```

`publish-retry-prefix.cfg` passes 8 states; `publish-retry-prefix-unchecked.cfg` reproduces the
missing-predecessor counterexample and must exit 12.

## Add-column identity reuse

`AddColumnIdentityReuse.tla` models a column dropped through `with_schema`, followed by an
`add_column` call that either receives a fresh identity or preserves the dropped column's
identity. The checked contract is that the logically new column is absent from files written
before it existed. `add-column-identity-fresh.cfg` passes. `add-column-identity-reuse.cfg`
violates `NewColumnAbsentFromOldFiles` and must exit 12.

The Rust reproduction uses a real column-mapped write, a documented `with_schema` drop, an
incremental `add_column`, and fresh scans. Name-mode full-identity reuse, ID-mode full-identity
reuse, and ID-mode dropped-ID-only reuse all return the dropped value; a fresh-identity control
passes. Filed as [issue 4686](https://github.com/delta-io/delta-kernel-rs/issues/4686).

```bash
cargo test --locked --offline -p delta_kernel --test integration --all-features \
  specular_add_column_rejects_dropped_identity_reuse -- --ignored --nocapture
```

## In-commit timestamp boundary

A protocol-valid previous commit can carry `inCommitTimestamp=i64::MAX`. The next commit computes
`prev_ict + 1` without checked arithmetic. Checked arithmetic panics. With wrapping arithmetic,
the wrapped candidate loses `max` to the wall time, so the commit publishes a lower ICT and
breaks monotonic metadata.

```bash
cargo test --locked --offline -p delta_kernel --test integration --all-features \
  specular_ict_max_rejects_next_commit -- --ignored --nocapture
cargo test --config profile.test.package.delta_kernel.overflow-checks=false \
  --locked --offline -p delta_kernel --test integration --all-features \
  specular_ict_max_rejects_next_commit -- --ignored --nocapture
```

Both runs currently fail as reproductions. Filed as
[issue 4688](https://github.com/delta-io/delta-kernel-rs/issues/4688); exact logs and outcomes
are in [`ict-max-results.json`](ict-max-results.json).

## Concurrent publication and cleanup

`ConcurrentPublish.tla` separates the two prefix HEADs, the source GET, the destination HEAD,
and the create-only PUT. Two publishers can retry the same or overlapping batches while
cleanup deletes staged sources and older JSONs one object at a time. A buffered source remains
available to its pending PUT after the staged object is removed.

`concurrent-publish.cfg` starts both publishers at version 1;
`concurrent-publish-overlap.cfg` starts the second at version 2. Both check historical
publication order, success through the target, and preservation of retained history. Cleanup
may remove older JSONs, so a gap in the files currently present is not itself a violation.
The source-first and prefix-unchecked configurations are negative controls for the already-fixed
bugs and must exit 12. The model assumes immutable content and does not check byte equality or
establish an unconditional progress guarantee under repeated failures.

The Rust retry test also covers one or two concurrent callers, with and without cleanup of an
already-published staged source. It checks commit bytes and scans through every returned snapshot
after staged-file deletion:

```bash
cargo test -p delta-kernel-unity-catalog --all-features --test e2e_in_memory \
  test_publish_retries_after_partial_copy_failure
```

## Run the models

With a [Specular](https://github.com/specular-org/Specular) checkout and its TLC jars installed,
set `SPECULAR_REPO` to the absolute checkout path and run from the repository root:

```bash
out=$(mktemp -d)
cp verification/specular/*.{tla,cfg} "$out/"
(
  cd "$out" || exit 1
  for cfg in *.cfg; do
    case "$cfg" in
      add-column-identity*) spec=AddColumnIdentityReuse.tla ;;
      concurrent-publish*) spec=ConcurrentPublish.tla ;;
      incremental-metadata-cache*) spec=IncrementalMetadataCache.tla ;;
      replay-cover*) spec=ReplayCover.tla ;;
      row-id-reservation*) spec=RowIdReservation.tla ;;
      cdf-dv-batches*) spec=CdfDvBatches.tla ;;
      *) spec=PublishRetry.tla ;;
    esac
    bash "$SPECULAR_REPO/scripts/tlc/run_model_check.sh" \
      -s "$spec" -c "$cfg" -w 2 -m 512M -M 128M -t 2
    printf '%s: exit %s\n' "$cfg" "$?"
  done
)
```

[cleanup]: https://github.com/delta-io/delta/blob/813d5e0feb857aa2f40960d18440ef54ed0cf34e/PROTOCOL.md#metadata-cleanup
[publishing]: https://github.com/delta-io/delta/blob/813d5e0feb857aa2f40960d18440ef54ed0cf34e/PROTOCOL.md#publishing-commits
