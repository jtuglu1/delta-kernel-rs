# Specular correctness investigation ledger

Read this file before continuing the investigation on `research/specular-current-main`.
Update it when a candidate is identified, ruled out, matched to a prior report, or reproduced.
Keep the ledger, reproduction tests, models, and their validation summaries committed to this
branch so another checkout can continue without relying on a previous agent conversation.

The investigation covers full, incremental, and hint-based snapshot building, compacted commit
files, checkpoints, CRC state, and catalog-provided log tails. Reproduce caller-visible errors
through Rust APIs. Investigation changes must not repair production behavior.

## Continuation status

Source baseline: `b4e09a23af50a478052fdbf81b816238cbbc1826`.
The continuation has not confirmed a new correctness bug.

The verification README previously referred to a local `research/specular-pre-main-rebase`
audit branch. That branch and its findings document were not available in the continuation
checkout or the fork's advertised remote branches. This ledger records the evidence available
in this checkout; it does not reconstruct or supersede that unavailable audit.

## Known findings and regression controls

| Mechanism | Evidence | Disposition |
| --- | --- | --- |
| CRC counts a metadata-only re-add of an existing file as a new file | [Issue 3858](https://github.com/delta-io/delta-kernel-rs/issues/3858), [PR 4141](https://github.com/delta-io/delta-kernel-rs/pull/4141) | Known report. Do not count a re-add/count discrepancy as a new finding. The issue and PR discussion propose explicit `commitInfo.incremental` semantics; PR 4141 was closed in favor of that design discussion. |
| Publication retry reads a cleaned-up staged source before checking the published destination | Commit `1ea9f494`; `PublishRetry.tla` and its source-first negative control | Already fixed on this branch; retained as a historical regression control. |
| A publication batch starts after a missing published predecessor | Commit `b4e09a23`; `PublishRetry.tla` and its unchecked-prefix negative control | Already fixed on this branch; retained as a historical regression control. |
| Incremental snapshot reuse does not preserve newly observed publication evidence | `kernel/src/snapshot/incremental.rs`, existing TODO references to issue 3845 | Already tracked in source. Check the existing issue before claiming a new publication-refresh finding. |
| Same-version cached reuse does not promote freshness | `kernel/src/snapshot/incremental.rs`, existing TODO reference to issue 3833 | Already tracked in source. A freshness-only discrepancy is not a new finding here. |

The CRC re-add concern was raised again during continuation before completing the duplicate
check. It was matched to issue 3858 and dropped without writing a duplicate reproduction.

## Completed continuation checks

The publication continuation checks two concurrent publishers of identical or overlapping
batches, retries, and staged-file cleanup. The two current-code configurations completed with
25,558 and 18,854 distinct states respectively. The historical controls produced their expected
invariant violations. The expanded Rust publication filter passed eight tests. These checks
do not establish correctness of snapshot building generally.

The snapshot state-change matrix passed 36 parameterized cases. It combines ordinary commits,
stale and newer CRCs, checkpoint adoption, post-checkpoint cleanup, overlapping reconciled
compactions, and disabled or unlimited incremental CRC replay. It compares full builds,
incremental builds from several versions, and exported-hint round trips. Its assertions cover
schema and properties, active file paths, application transaction versions, deleted and live
domains, and available aggregate file statistics.

These results are from finite models and concrete tests. Implementation trace validation was
not performed. Stable formatting was available; nightly-only formatter settings were not.

## Candidate ledger

| Candidate | Source evidence | Current disposition and required next step |
| --- | --- | --- |
| An Add with missing required `size` is not recognized by CRC replay | `CrcReplayAccumulator::apply_shared_columns` detects an Add using `add.size` | Unconfirmed robustness question involving malformed input. Establish the accepted input/fault contract and caller-visible consequence before treating it as a bug. |
| A newest empty commit may leave CRC timestamp provenance attached to an older observed commit | `CommitCrcVisitor` discovers commit boundaries from nonempty engine batches | Unconfirmed. Check the in-commit timestamp feature's required commitInfo contract; a history that violates it is not evidence of a valid-history correctness defect. |

## Next investigation

Prioritize concrete behavior not already covered by the known findings above:

- Transaction retention and domain tombstones across checkpoints, stale CRC roots, and compactions.
- Exact replay boundaries when original commits coexist with overlapping compacted files.
- Checkpoint replacement and cleanup while an incremental base retains older paths.
- Full, incremental, and legitimate exported-hint reconstruction of the same target version.

Treat `OriginalCommitsUnavailable` and other documented unsupported operations as expected
outcomes when their preconditions apply. A model counterexample must preserve the implementation's
guards and be reproduced through real APIs before it becomes a confirmed bug.
