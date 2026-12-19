# Specular correctness investigation ledger

Read this file before continuing the investigation on `research/specular-current-main`.
Update it when a candidate is identified, ruled out, matched to a prior report, or reproduced.
Keep the ledger, reproduction tests, models, and their validation summaries committed to this
branch so another checkout can continue without relying on a previous agent conversation.

The investigation covers full, incremental, and hint-based snapshot building, compacted commit
files, checkpoints, CRC state, and catalog-provided log tails, with continuations into statistics,
data skipping, incremental file listings, and DV/CDF behavior. Reproduce caller-visible errors
through Rust APIs. Investigation changes must not repair production behavior.

## Continuation status

Source baseline: `b4e09a23af50a478052fdbf81b816238cbbc1826`.
The continuation has not confirmed a new correctness bug.

The verification README previously referred to a local `research/specular-pre-main-rebase`
audit branch. That branch and its findings document were not available in the continuation
checkout or the fork's advertised remote branches. This ledger records the evidence available
in this checkout; it does not reconstruct or supersede that unavailable audit.

## Known findings and regression controls

Use the maintainer's impact scale:

- **P0:** incorrect data can be written to disk, including incorrect persisted table metadata.
- **P1:** incorrect data can be read from disk.
- **P2:** another issue that does not affect the correctness of data read or written.

Assign priorities from demonstrated consequences. A protocol-ordering violation or failed request
does not establish wrong data by itself. Unconfirmed candidates and intentional policy differences
do not receive a confirmed-bug priority. Do not substitute the Specular severity taxonomy.

| Mechanism | Priority | Evidence | Disposition |
| --- | --- | --- | --- |
| CRC counts a metadata-only re-add of an existing file as a new file | P0: incorrect persisted checksum statistics; row corruption was not demonstrated | [Issue 3858](https://github.com/delta-io/delta-kernel-rs/issues/3858), [PR 4141](https://github.com/delta-io/delta-kernel-rs/pull/4141) | Known report. Do not count a re-add/count discrepancy as a new finding. The issue and PR discussion propose explicit `commitInfo.incremental` semantics; PR 4141 was closed in favor of that design discussion. |
| Publication retry reads a cleaned-up staged source before checking the published destination | P2: retry fails; no incorrect data demonstrated | Commit `1ea9f494`; `PublishRetry.tla` and its source-first negative control | Already fixed on this branch; retained as a historical regression control. |
| A publication batch starts after a missing published predecessor | P2 on established impact: invalid publication ordering; incorrect values read/written were not established | Commit `b4e09a23`; `PublishRetry.tla` and its unchecked-prefix negative control | Already fixed on this branch; retained as a historical regression control. |
| Incremental snapshot reuse does not preserve newly observed publication evidence | Unranked: not reproduced or impact-classified in this continuation | `kernel/src/snapshot/incremental.rs`, existing TODO references to issue 3845 | Already tracked in source. Check the existing issue before claiming a new publication-refresh finding. |
| Same-version cached reuse does not promote freshness | Unranked: not reproduced or impact-classified in this continuation | `kernel/src/snapshot/incremental.rs`, existing TODO reference to issue 3833 | Already tracked in source. A freshness-only discrepancy is not a new finding here. |
| Declarative checkpoint retention drops transactions without `lastUpdated`, while lookup and imperative checkpoints retain them | Not classified as a new bug | [PR 3816 discussion](https://github.com/delta-io/delta-kernel-rs/pull/3816#discussion_r4788547697); related [PR 4387 discussion](https://github.com/delta-io/delta-kernel-rs/pull/4387) | Explicitly discussed policy difference. Not a new finding from this continuation. The snapshot matrix below exercises the existing imperative checkpoint API. |

The CRC re-add concern was raised again during continuation before completing the duplicate
check. It was matched to issue 3858 and dropped without writing a duplicate reproduction.

## Completed continuation checks

The publication continuation checks two concurrent publishers of identical or overlapping
batches, retries, and staged-file cleanup. The two current-code configurations completed with
25,558 and 18,854 distinct states respectively. The historical controls produced their expected
invariant violations. The expanded Rust publication filter passed eight tests. These checks
do not establish correctness of snapshot building generally.

The snapshot state-change matrix passed 192 parameterized cases. It combines ordinary commits,
stale and newer CRCs, checkpoint adoption, post-checkpoint cleanup, overlapping reconciled
compactions, disabled or unlimited incremental CRC replay, transaction retention, and in-memory
CRC bases whose on-disk files have been removed. It compares full builds,
incremental builds from several versions, and exported-hint round trips. Its assertions cover
schema and properties, active file paths, application transaction versions, deleted and live
domains, and available aggregate file statistics.

The replay-cover model completed 42,537 distinct states without a violation. It checks every
inventory of original/compacted paths on versions 0 through 3, with required-original and
lower-bound variations, against an independent cover-existence oracle. Removing the existing
fallback in a separate mutation control produced the expected five-state
`CoversReachableRange` counterexample. That control is not a new implementation bug.

These results are from finite models and concrete tests. Implementation trace validation was
not performed. Stable formatting was available; nightly-only formatter settings were not.
Workspace Clippy and strict rustdoc passed. The all-features workspace test/doctest command
completed with 26,712 passed, zero failed, and 84 ignored. The ignored cases remain outside the
executed coverage. Exact commands and model outcomes are in
[snapshot-building-results.json](snapshot-building-results.json).

## Candidate ledger

| Candidate | Source evidence | Current disposition and required next step |
| --- | --- | --- |
| An Add with missing required `size` is not recognized by CRC replay | `CrcReplayAccumulator::apply_shared_columns` detects an Add using `add.size`; the Delta Add schema requires `size` | Excluded from this valid-history pass. It remains a malformed-input robustness question, without a demonstrated caller-visible defect or a reproduction claim. |
| A newest empty commit may leave CRC timestamp provenance attached to an older observed commit | `CommitCrcVisitor` discovers commit boundaries from nonempty engine batches; the protocol requires a first-position `commitInfo.inCommitTimestamp` on every ICT-enabled commit | Excluded as a valid-history timestamp candidate: an empty ICT-enabled commit violates that requirement; ICT-disabled lookup returns no ICT. Malformed-input handling was not claimed verified. |
| Newest transaction with no timestamp was expected to expire in the first retention test run | Existing `SetTransaction::is_expired` and imperative checkpoint reconciliation explicitly preserve missing timestamps | Test-oracle artifact, corrected before the passing 192-case run. Production code was not changed. |

See [snapshot-building.md](snapshot-building.md) for scope, source correspondence, model bounds,
and the coverage audit.

## Broader survey

The [statistics, incremental listing, and DV/CDF survey](broad-survey.md) continues from
`327400c79863c55f5f3778c419625d7b2d5d9520`. It confirmed no new P0, P1, or P2 bug.

- Statistics/skipping: 48 real-write/read cases, containing 3,288 predicate comparisons, passed
  across JSON/checkpoint sources, all column mapping modes, and enabled/disabled indexing.
- Incremental listings: 1,152 cache-versus-chronological-replay comparisons passed, including
  repeated Adds, removals, replacements, and JSON batch splitting.
- CDF/DVs: 112 range/batch comparisons agreed with changes derived from ordinary snapshots.
- DV/CDF mask model: 241,594 distinct states completed without a violation. Both artificial
  guard-removal controls produced the expected counterexamples; they are not new bugs.

Duplicate checks covered issues 2945, 3060, 3996, 4632, 4657, 2198, and 2869. In particular, full
scan source still acknowledges 2945; its parse-error retry does not fix ordinary pruning before
deduplication. Declarative DV commit assembly is explicitly unsupported on this source revision.
Do not claim either an already-reported mechanism or an unreachable successful commit as a new
finding. Source-level candidates and limits are preserved in the survey report.

Workspace Clippy and strict rustdoc passed. The expanded workspace test/doctest run completed with
26,767 passed, zero failed, and 84 ignored. Stable formatting passed; nightly-only formatter
settings were unavailable. Exact commands and model outcomes are in
[broad-survey-results.json](broad-survey-results.json).

## Next investigation

Prioritize concrete behavior not already covered by the known findings above:

- Transaction retention and domain tombstones across checkpoints, stale CRC roots, and compactions.
- Exact replay boundaries when original commits coexist with overlapping compacted files.
- Checkpoint replacement and cleanup while an incremental base retains older paths.
- Full, incremental, and legitimate exported-hint reconstruction of the same target version.
- Predicate-filtered incremental cache composition when an active file's logical metadata changes;
  establish a valid history and an actual row consequence before assigning a bug priority.
- Nested statistics and schema evolution across write/read boundaries beyond the scalar boundary
  matrix in the broader survey.

Treat `OriginalCommitsUnavailable` and other documented unsupported operations as expected
outcomes when their preconditions apply. A model counterexample must preserve the implementation's
guards and be reproduced through real APIs before it becomes a confirmed bug.
