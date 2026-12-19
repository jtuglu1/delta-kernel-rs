------------------------- MODULE ConcurrentPublish -------------------------
EXTENDS Naturals

CONSTANTS Target, PublisherCount, SecondStart, CheckPredecessor, SourceFirst

ASSUME /\ Target >= 2
       /\ PublisherCount >= 1
       /\ SecondStart \in 1..Target
       /\ CheckPredecessor \in BOOLEAN
       /\ SourceFirst \in BOOLEAN

VARIABLES published, staged, publishedHistory, cutoff, cursor, pc

vars == <<published, staged, publishedHistory, cutoff, cursor, pc>>
Publishers == 1..PublisherCount
Versions == 0..Target
Start(p) == IF p = 1 THEN 1 ELSE SecondStart
Steps == {"predecessor", "first", "source", "destination", "put", "advance",
          "failed", "done"}

\* Every staged commit is ratified and immutable; only availability is modeled.
Init == /\ published = {0}
        /\ staged = 1..Target
        /\ publishedHistory = {0}
        /\ cutoff = 0
        /\ cursor = [p \in Publishers |-> Start(p)]
        /\ pc = [p \in Publishers |-> "predecessor"]

\* UCCommitter::publish checks the batch boundary before copying any commit.
\* The two HEAD calls are separate interleaving points.
HeadPredecessor(p) ==
    /\ pc[p] = "predecessor"
    /\ pc' = [pc EXCEPT ![p] =
           IF ~CheckPredecessor \/ Start(p) - 1 \in published
           THEN "source" ELSE "first"]
    /\ UNCHANGED <<published, staged, publishedHistory, cutoff, cursor>>

HeadFirst(p) ==
    /\ pc[p] = "first"
    /\ pc' = [pc EXCEPT ![p] =
           IF Start(p) \in published THEN "source" ELSE "failed"]
    /\ UNCHANGED <<published, staged, publishedHistory, cutoff, cursor>>

\* copy_atomic_impl buffers an immutable source before PutMode::Create.
\* A missing source triggers a destination HEAD in the current implementation.
ReadSource(p) ==
    /\ pc[p] = "source"
    /\ pc' = [pc EXCEPT ![p] =
           IF cursor[p] \in staged THEN "put"
           ELSE IF SourceFirst THEN "failed" ELSE "destination"]
    /\ UNCHANGED <<published, staged, publishedHistory, cutoff, cursor>>

HeadDestination(p) ==
    /\ pc[p] = "destination"
    /\ pc' = [pc EXCEPT ![p] =
           IF cursor[p] \in published THEN "advance" ELSE "failed"]
    /\ UNCHANGED <<published, staged, publishedHistory, cutoff, cursor>>

\* An existing destination is accepted without replacement. Once in this step,
\* the source bytes are buffered even if cleanup deletes the staged object.
PutIfAbsent(p) ==
    /\ pc[p] = "put"
    /\ published' = published \cup {cursor[p]}
    /\ publishedHistory' = publishedHistory \cup {cursor[p]}
    /\ pc' = [pc EXCEPT ![p] = "advance"]
    /\ UNCHANGED <<staged, cutoff, cursor>>

Advance(p) ==
    /\ pc[p] = "advance"
    /\ IF cursor[p] = Target
       THEN /\ pc' = [pc EXCEPT ![p] = "done"]
            /\ UNCHANGED cursor
       ELSE /\ cursor' = [cursor EXCEPT ![p] = @ + 1]
            /\ pc' = [pc EXCEPT ![p] = "source"]
    /\ UNCHANGED <<published, staged, publishedHistory, cutoff>>

\* An I/O failure can end a call after earlier copies became durable, including
\* after a write whose acknowledgement is lost. Retrying restarts the batch.
Fail(p) ==
    /\ pc[p] \notin {"failed", "done"}
    /\ pc' = [pc EXCEPT ![p] = "failed"]
    /\ UNCHANGED <<published, staged, publishedHistory, cutoff, cursor>>

Retry(p) ==
    /\ pc[p] = "failed"
    /\ cursor' = [cursor EXCEPT ![p] = Start(p)]
    /\ pc' = [pc EXCEPT ![p] = "predecessor"]
    /\ UNCHANGED <<published, staged, publishedHistory, cutoff>>

\* Protocol metadata cleanup first chooses an already-published checkpoint.
\* Its individual deletions can interleave with every publisher storage call.
ChooseCutoff(v) ==
    /\ v \in published
    /\ v > cutoff
    /\ cutoff' = v
    /\ UNCHANGED <<published, staged, publishedHistory, cursor, pc>>

DeleteStaged(v) ==
    /\ v <= cutoff
    /\ v \in staged
    /\ staged' = staged \ {v}
    /\ UNCHANGED <<published, publishedHistory, cutoff, cursor, pc>>

DeletePublished(v) ==
    /\ v < cutoff
    /\ v \in published
    /\ published' = published \ {v}
    /\ UNCHANGED <<staged, publishedHistory, cutoff, cursor, pc>>

PublisherStep(p) == HeadPredecessor(p) \/ HeadFirst(p) \/ ReadSource(p)
                    \/ HeadDestination(p) \/ PutIfAbsent(p) \/ Advance(p)
                    \/ Fail(p) \/ Retry(p)

Next == (\E p \in Publishers : PublisherStep(p))
        \/ (\E v \in Versions : ChooseCutoff(v) \/ DeleteStaged(v)
                                 \/ DeletePublished(v))

TypeOK == /\ published \subseteq Versions
          /\ staged \subseteq 1..Target
          /\ publishedHistory \subseteq Versions
          /\ cutoff \in Versions
          /\ cursor \in [Publishers -> 1..Target]
          /\ pc \in [Publishers -> Steps]

\* Publication order is historical: cleanup may legally remove older JSONs.
PublicationHasNoGaps == \A v \in publishedHistory :
                           v = 0 \/ v - 1 \in publishedHistory

SuccessCoversTarget == \A p \in Publishers :
                          pc[p] = "done" => 1..Target \subseteq publishedHistory

RetainedHistoryExists == \A v \in publishedHistory :
                            v >= cutoff => v \in published

\* A missing source is harmless only while its published copy is retained.
\* This does not promise progress for callers replaying an expired prefix.
RetainedCopyCanProceed == \A p \in Publishers :
    (pc[p] = "source" /\ cursor[p] >= cutoff) =>
        (cursor[p] \in staged \/ (~SourceFirst /\ cursor[p] \in published))
=============================================================================
