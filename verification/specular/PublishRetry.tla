---------------------------- MODULE PublishRetry ---------------------------
EXTENDS Naturals

VARIABLES published, readable, cursor, phase

Target == 3
Ratified == 1..Target

\* Version zero is published. Each ratified staged source may be temporarily unreadable.
Init == /\ published = 0
        /\ readable \in SUBSET Ratified
        /\ cursor = 1
        /\ phase = "running"

CopyCanProceed(v) == v <= published \/ v \in readable

Copy ==
    /\ phase = "running"
    /\ UNCHANGED readable
    /\ IF CopyCanProceed(cursor) THEN
           /\ published' = IF cursor > published THEN cursor ELSE published
           /\ cursor' = cursor + 1
           /\ phase' = IF cursor = Target THEN "complete" ELSE "running"
       ELSE
           /\ phase' = "failed"
           /\ UNCHANGED <<published, cursor>>

Retry == /\ phase = "failed"
         /\ phase' = "running"
         /\ cursor' = 1
         /\ UNCHANGED <<published, readable>>

Cleanup(v) == /\ v <= published
              /\ readable' = readable \ {v}
              /\ UNCHANGED <<published, cursor, phase>>

Restore(v) == /\ v > published
              /\ readable' = readable \cup {v}
              /\ UNCHANGED <<published, cursor, phase>>

Next == Copy \/ Retry \/ \E v \in Ratified : Cleanup(v) \/ Restore(v)

CursorNeverSkipsUnpublished == cursor <= published + 1
SuccessCoversTarget == phase = "complete" => published = Target

UnpublishedSourcesReady == (published + 1)..Target \subseteq readable
RetryCanFinish == UnpublishedSourcesReady => \A v \in Ratified : CopyCanProceed(v)

\* Negative control: the old copy read the staged source before checking for an existing target.
OldRetryCanFinish == UnpublishedSourcesReady => Ratified \subseteq readable

\* The first version in this request is 2. Version 1 may be absent because the
\* publication prefix has a gap, or because 2 is published and cleanup removed 1.
PrefixInit == /\ published \in 0..2
              /\ readable \in SUBSET {1}
              /\ 1 \in readable => published >= 1
              /\ published = 1 => 1 \in readable
              /\ cursor = 2
              /\ phase = "running"

PredecessorPresent == 1 \in readable
FirstAlreadyPublished == published = 2

TryPrefix(allowed) ==
    /\ phase = "running"
    /\ phase' = IF allowed THEN "complete" ELSE "failed"
    /\ UNCHANGED <<published, readable, cursor>>

PrefixDone == phase # "running" /\ UNCHANGED <<published, readable, cursor, phase>>
PrefixNext == TryPrefix(PredecessorPresent \/ FirstAlreadyPublished) \/ PrefixDone
OldPrefixNext == TryPrefix(TRUE) \/ PrefixDone

NoNewPublishAcrossGap == (phase = "complete" /\ ~FirstAlreadyPublished) => PredecessorPresent
CleanupDoesNotBlock == FirstAlreadyPublished => phase # "failed"
=============================================================================
