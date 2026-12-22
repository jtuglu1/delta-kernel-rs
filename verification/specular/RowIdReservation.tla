-------------------------- MODULE RowIdReservation --------------------------
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS MaxRowId, MaxFiles, MaxRowsPerFile, AllocationMode

MinRowId == -MaxRowId - 1
FitsLong(value) == MinRowId <= value /\ value <= MaxRowId
WrapLong(value) == ((value - MinRowId) % (2 * (MaxRowId + 1))) + MinRowId
Requests == UNION {[1..n -> 1..MaxRowsPerFile] : n \in 1..MaxFiles}

VARIABLES phase, reserved, watermark, request, dryIndex, dryMark,
          encodeIndex, encodeMark, bases, pendingMark, published, result
vars == <<phase, reserved, watermark, request, dryIndex, dryMark,
          encodeIndex, encodeMark, bases, pendingMark, published, result>>

RECURSIVE SumPrefix(_, _)
SumPrefix(s, n) == IF n = 0 THEN 0 ELSE SumPrefix(s, n - 1) + s[n]
Total == SumPrefix(request, Len(request))

\* Independent unbounded-integer allocation oracle: a reservation excludes
\* all earlier IDs, and each file consumes its physical row count.
ExpectedBases == [i \in 1..Len(request) |-> reserved + 1 + SumPrefix(request, i - 1)]
ExpectedMark == reserved + Total

Init ==
    /\ phase = "reserve"
    /\ reserved = -1
    /\ watermark = -1
    /\ request = <<>>
    /\ dryIndex = 1
    /\ dryMark = -1
    /\ encodeIndex = 1
    /\ encodeMark = -1
    /\ bases = <<>>
    /\ pendingMark = -1
    /\ published = FALSE
    /\ result = "pending"

\* transaction/update_table.rs:65-84 and domain_metadata.rs:293-317:
\* a metadata-only transaction can reserve a higher watermark. This is
\* a real API precondition, not a fabricated snapshot or row count.
ReserveIds(mark) ==
    /\ phase = "reserve"
    /\ mark \in -1..MaxRowId
    /\ reserved' = mark
    /\ watermark' = mark
    /\ phase' = "stage"
    /\ UNCHANGED <<request, dryIndex, dryMark, encodeIndex, encodeMark,
                    bases, pendingMark, published, result>>

\* transaction/imperative/mod.rs:195-199: immutable staged file metadata
\* supplies actual, positive physical row counts.
StageFiles(files) ==
    /\ phase = "stage"
    /\ files \in Requests
    /\ request' = files
    /\ dryMark' = watermark
    /\ encodeMark' = watermark
    /\ phase' = IF AllocationMode = "declarative" THEN "checked" ELSE "dry"
    /\ UNCHANGED <<reserved, watermark, dryIndex, encodeIndex, bases,
                    pendingMark, published, result>>

\* row_tracking.rs:125-141 with collect_base_row_ids=false, called by
\* transaction/imperative/mod.rs:531-536. Debug arithmetic panics;
\* normal release arithmetic wraps. Neither path returns a checked error.
DryRunFile ==
    /\ phase = "dry"
    /\ dryIndex <= Len(request)
    /\ LET nextMark == dryMark + request[dryIndex]
           panics == AllocationMode = "debug" /\ ~FitsLong(nextMark)
       IN
       /\ dryMark' = IF panics THEN dryMark ELSE WrapLong(nextMark)
       /\ dryIndex' = IF panics THEN dryIndex ELSE dryIndex + 1
       /\ phase' = IF panics THEN "done" ELSE phase
       /\ result' = IF panics THEN "panic" ELSE result
    /\ UNCHANGED <<reserved, watermark, request, encodeIndex, encodeMark,
                    bases, pendingMark, published>>

\* transaction/imperative/mod.rs:531-538 and domain_metadata.rs:293-317:
\* absent a supplied append watermark, the calculated value is retained
\* without comparing it with the previous reserved watermark.
FinishDryRun ==
    /\ phase = "dry"
    /\ dryIndex > Len(request)
    /\ pendingMark' = dryMark
    /\ phase' = "encode"
    /\ UNCHANGED <<reserved, watermark, request, dryIndex, dryMark,
                    encodeIndex, encodeMark, bases, published, result>>

\* row_tracking.rs:138-141 with collect_base_row_ids=true; the lazy
\* iterator in transaction/imperative/mod.rs:499-516 emits these bases.
EncodeFile ==
    /\ phase = "encode"
    /\ encodeIndex <= Len(request)
    /\ LET base == encodeMark + 1
           nextMark == encodeMark + request[encodeIndex]
           panics == AllocationMode = "debug"
                     /\ (~FitsLong(base) \/ ~FitsLong(nextMark))
       IN
       /\ bases' = IF panics THEN bases ELSE Append(bases, WrapLong(base))
       /\ encodeMark' = IF panics THEN encodeMark ELSE WrapLong(nextMark)
       /\ encodeIndex' = IF panics THEN encodeIndex ELSE encodeIndex + 1
       /\ phase' = IF panics THEN "done" ELSE phase
       /\ result' = IF panics THEN "panic" ELSE result
    /\ UNCHANGED <<reserved, watermark, request, dryIndex, dryMark,
                    pendingMark, published>>

\* transaction/declarative/prepare/mod.rs:137-147,213-223: both
\* first-row and final-watermark arithmetic are checked before encoding.
PrepareDeclarative ==
    /\ phase = "checked"
    /\ LET valid == FitsLong(reserved + 1) /\ FitsLong(ExpectedMark)
       IN
       /\ phase' = IF valid THEN "encode" ELSE "done"
       /\ result' = IF valid THEN result ELSE "error"
       /\ pendingMark' = IF valid THEN ExpectedMark ELSE pendingMark
       /\ bases' = IF valid THEN ExpectedBases ELSE bases
       /\ encodeIndex' = IF valid THEN Len(request) + 1 ELSE encodeIndex
    /\ UNCHANGED <<reserved, watermark, request, dryIndex, dryMark,
                    encodeMark, published>>

\* transaction/imperative/mod.rs:217-222: the committer publishes the
\* generated actions. No further row-ID-range check follows generation.
PublishCommit ==
    /\ phase = "encode"
    /\ encodeIndex > Len(request)
    /\ watermark' = pendingMark
    /\ published' = TRUE
    /\ result' = "success"
    /\ phase' = "done"
    /\ UNCHANGED <<reserved, request, dryIndex, dryMark, encodeIndex,
                    encodeMark, bases, pendingMark>>

Next == (\E mark \in -1..MaxRowId : ReserveIds(mark))
        \/ (\E files \in Requests : StageFiles(files))
        \/ DryRunFile \/ FinishDryRun \/ EncodeFile \/ PrepareDeclarative \/ PublishCommit
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"reserve", "stage", "dry", "encode", "checked", "done"}
    /\ reserved \in -1..MaxRowId
    /\ FitsLong(watermark) /\ FitsLong(dryMark) /\ FitsLong(encodeMark)
    /\ request = <<>> \/ request \in Requests
    /\ dryIndex \in 1..(MaxFiles + 1)
    /\ encodeIndex \in 1..(MaxFiles + 1)
    /\ bases \in Seq(MinRowId..MaxRowId)
    /\ Len(bases) <= MaxFiles
    /\ FitsLong(pendingMark)
    /\ published \in BOOLEAN
    /\ result \in {"pending", "success", "error", "panic"}

PublishedAllocationMatchesOracle ==
    published => /\ FitsLong(ExpectedMark)
                 /\ watermark = ExpectedMark
                 /\ bases = ExpectedBases
                 /\ \A base \in {bases[i] : i \in 1..Len(bases)} : base > reserved

CompletionReturnsResult == phase = "done" => result \in {"success", "error"}
=============================================================================
