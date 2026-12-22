------------------------ MODULE AddColumnIdentityReuse ------------------------
EXTENDS Integers, FiniteSets

CONSTANT AddMode

KeepId == 1
DroppedId == 2
FreshId == 3
DroppedPhysical == "phys-old"
FreshPhysical == "phys-new"
OldValue == 7
NullValue == -1

VARIABLES phase, currentIds, currentPhysicalNames, droppedIds,
          droppedPhysicalNames, addedId, addedPhysicalName, oldFileValue
vars == <<phase, currentIds, currentPhysicalNames, droppedIds,
          droppedPhysicalNames, addedId, addedPhysicalName, oldFileValue>>

\* A name- or ID-mode table wrote a file before `old` was dropped. The
\* physical file remains addressed by the dropped field's complete identity.
Init ==
    /\ phase = "dropped"
    /\ currentIds = {KeepId}
    /\ currentPhysicalNames = {"phys-keep"}
    /\ droppedIds = {DroppedId}
    /\ droppedPhysicalNames = {DroppedPhysical}
    /\ addedId = 0
    /\ addedPhysicalName = ""
    /\ oldFileValue = NullValue

\* schema_evolution.rs:191-204 and column_mapping.rs:597-634: add_column
\* preserves complete caller-supplied identities. Current-schema duplicate
\* checks do not include the identities removed by an earlier commit.
AddColumn ==
    /\ phase = "dropped"
    /\ IF AddMode = "dropped"
       THEN /\ addedId' = DroppedId
            /\ addedPhysicalName' = DroppedPhysical
       ELSE /\ AddMode = "fresh"
            /\ addedId' = FreshId
            /\ addedPhysicalName' = FreshPhysical
    /\ currentIds' = currentIds \cup {addedId'}
    /\ currentPhysicalNames' = currentPhysicalNames \cup {addedPhysicalName'}
    /\ phase' = "read"
    /\ UNCHANGED <<droppedIds, droppedPhysicalNames, oldFileValue>>

\* A fresh snapshot resolves the pre-drop Parquet field through the current
\* schema identity. A logically new column must therefore be absent (null).
ReadOldFile ==
    /\ phase = "read"
    /\ oldFileValue' =
        IF addedId \in droppedIds /\ addedPhysicalName \in droppedPhysicalNames
        THEN OldValue ELSE NullValue
    /\ phase' = "done"
    /\ UNCHANGED <<currentIds, currentPhysicalNames, droppedIds,
                    droppedPhysicalNames, addedId, addedPhysicalName>>

Done == phase = "done" /\ UNCHANGED vars

Next == AddColumn \/ ReadOldFile \/ Done
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"dropped", "read", "done"}
    /\ currentIds \subseteq {KeepId, DroppedId, FreshId}
    /\ currentPhysicalNames \subseteq {"phys-keep", DroppedPhysical, FreshPhysical}
    /\ droppedIds = {DroppedId}
    /\ droppedPhysicalNames = {DroppedPhysical}
    /\ addedId \in {0, DroppedId, FreshId}
    /\ addedPhysicalName \in {"", DroppedPhysical, FreshPhysical}
    /\ oldFileValue \in {NullValue, OldValue}

NewColumnAbsentFromOldFiles == phase = "done" => oldFileValue = NullValue
================================================================================
