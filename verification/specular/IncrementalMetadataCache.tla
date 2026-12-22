------------------------ MODULE IncrementalMetadataCache ------------------------
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS Keys, MaxCommits, FilterAdds
Partitions == {1, 2}
Absent == 0
QueryPartition == 1
Rows(mapping) == {[key |-> k, partition |-> mapping[k]] :
    k \in {key \in Keys : mapping[key] # Absent}}
Matching(rows) == {row \in rows : row.partition = QueryPartition}
RowKeys(rows) == {row.key : row \in rows}

VARIABLES phase, base, current, history, cursor, seen, adds, removes, cache
vars == <<phase, base, current, history, cursor, seen, adds, removes, cache>>

Init ==
    /\ phase = "write"
    /\ base \in [Keys -> Partitions \cup {Absent}]
    /\ current = base
    /\ history = <<>>
    /\ cursor = 0
    /\ seen = {}
    /\ adds = {}
    /\ removes = {}
    /\ cache = Matching(Rows(base))

\* Delta protocol Add File and Remove File: a recommitted key replaces
\* all prior Add metadata. Partition values are authoritative even when
\* the immutable physical file does not materialize partition columns.
WriteAdd(key, partition) ==
    /\ phase = "write" /\ Len(history) < MaxCommits
    /\ current' = [current EXCEPT ![key] = partition]
    /\ history' = Append(history, [key |-> key, kind |-> "add", partition |-> partition])
    /\ UNCHANGED <<phase, base, cursor, seen, adds, removes, cache>>

WriteRemove(key) ==
    /\ phase = "write" /\ Len(history) < MaxCommits
    /\ current[key] # Absent
    /\ current' = [current EXCEPT ![key] = Absent]
    /\ history' = Append(history, [key |-> key, kind |-> "remove", partition |-> Absent])
    /\ UNCHANGED <<phase, base, cursor, seen, adds, removes, cache>>

\* incremental_scan/mod.rs:193-215: consume the immutable commit range
\* newest first. Arbitrary batch cuts do not reset these stream fields.
BuildIncrementalScan ==
    /\ phase = "write" /\ Len(history) > 0
    /\ cursor' = Len(history)
    /\ phase' = "replay"
    /\ UNCHANGED <<base, current, history, seen, adds, removes, cache>>

\* incremental_scan/mod.rs:738-761: record every key before checking
\* keep_add. Removes always survive; only emitted live Adds enter adds.
VisitAction ==
    /\ phase = "replay" /\ cursor > 0
    /\ LET action == history[cursor]
           first == action.key \notin seen
           keep == ~FilterAdds \/ action.partition = QueryPartition
       IN
       /\ seen' = seen \cup {action.key}
       /\ adds' = IF first /\ action.kind = "add" /\ keep
                  THEN adds \cup {[key |-> action.key, partition |-> action.partition]}
                  ELSE adds
       /\ removes' = IF first /\ action.kind = "remove"
                     THEN removes \cup {action.key} ELSE removes
    /\ cursor' = cursor - 1
    /\ UNCHANGED <<phase, base, current, history, cache>>

\* incremental_scan/mod.rs:411-425,444-459,573-580: duplicate_adds is
\* base keys intersect emitted live Adds. The documented cache masks its
\* base with removes U duplicate_adds, then appends streamed Adds.
ApplyAgainstBaseSummary ==
    /\ phase = "replay" /\ cursor = 0
    /\ LET duplicates == RowKeys(cache) \cap RowKeys(adds)
           mask == removes \cup duplicates
       IN cache' = {row \in cache : row.key \notin mask} \cup adds
    /\ phase' = "done"
    /\ UNCHANGED <<base, current, history, cursor, seen, adds, removes>>

Next == (\E key \in Keys, partition \in Partitions : WriteAdd(key, partition))
        \/ (\E key \in Keys : WriteRemove(key))
        \/ BuildIncrementalScan \/ VisitAction \/ ApplyAgainstBaseSummary
Spec == Init /\ [][Next]_vars

LastIndex(key) == CHOOSE i \in 1..Len(history) :
    history[i].key = key /\ \A j \in (i + 1)..Len(history) : history[j].key # key
ChangedKeys == {history[i].key : i \in 1..Len(history)}
LatestAddKeys == {key \in ChangedKeys : history[LastIndex(key)].kind = "add"
    /\ (~FilterAdds \/ history[LastIndex(key)].partition = QueryPartition)}
LatestAdds == {[key |-> key, partition |-> history[LastIndex(key)].partition] :
    key \in LatestAddKeys}
LatestRemoves == {key \in ChangedKeys : history[LastIndex(key)].kind = "remove"}

TypeOK ==
    /\ phase \in {"write", "replay", "done"}
    /\ base \in [Keys -> Partitions \cup {Absent}]
    /\ current \in [Keys -> Partitions \cup {Absent}]
    /\ Len(history) <= MaxCommits
    /\ cursor \in 0..Len(history)
    /\ seen \subseteq Keys /\ removes \subseteq Keys
    /\ adds \subseteq [key : Keys, partition : Partitions]
    /\ cache \subseteq [key : Keys, partition : Partitions]

\* Pin the implementation's within-range guard separately: a stale base
\* read must not be mistaken for full-scan issue 2945 or reversed replay.
StreamKeepsNewestKeys ==
    (phase = "done" \/ (phase = "replay" /\ cursor = 0))
    => adds = LatestAdds /\ removes = LatestRemoves

\* scan/state.rs:104-124: cached file transforms materialize their cached
\* partition values. Reapplying the same row predicate must agree with a
\* fresh snapshot's logical rows, not merely its physical file paths.
CachedReadMatchesSnapshot == phase = "done" => Matching(cache) = Matching(Rows(current))
================================================================================
