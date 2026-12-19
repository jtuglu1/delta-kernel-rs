--------------------------- MODULE ReplayCover ---------------------------
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS LastVersion, UseFallback

Versions == 0..LastVersion
Paths == {p \in [lo : Versions, hi : Versions] : p.lo <= p.hi}
NoPath == [lo |-> -1, hi |-> -1]

VARIABLES files, start, required, phase, remaining, selected, hasGap,
          choices, walk, building

vars == <<files, start, required, phase, remaining, selected, hasGap,
          choices, walk, building>>
inputs == <<files, start, required>>

\* log_segment/mod.rs:1393-1422: commits and whole compactions in the query
\* range; a required original cannot be read through a compaction.
Eligible == {p \in files :
    /\ p.lo >= start
    /\ p.hi <= LastVersion
    /\ (p.lo = p.hi \/ required \cap (p.lo..p.hi) = {})}

Before(p, q) == p.lo < q.lo \/ (p.lo = q.lo /\ p.hi < q.hi)
First(s) == CHOOSE p \in s : \A q \in s : p = q \/ Before(p, q)
Last(s) == CHOOSE p \in s : \A q \in s : p = q \/ Before(q, p)
AsSet(s) == {s[i] : i \in 1..Len(s)}

\* Independent interval-graph oracle: an edge is one entire replay file.
\* Every recursive call advances, so the finite input bounds terminate it.
RECURSIVE CanCover(_)
CanCover(v) ==
    IF v = LastVersion + 1 THEN TRUE
    ELSE \E p \in Eligible : p.lo = v /\ CanCover(p.hi + 1)

Complete(s) ==
    /\ Len(s) > 0
    /\ s[1].lo = start
    /\ s[Len(s)].hi = LastVersion
    /\ \A i \in 1..(Len(s) - 1) : s[i].hi + 1 = s[i + 1].lo

\* The supplied inventory is finite. Missing originals are admissible for
\* conventional compaction-backed hints (snapshot/hint.rs:395-436).
Init ==
    /\ files \in SUBSET Paths
    /\ start \in Versions
    /\ required \in {{}, {start}, {LastVersion}}
    /\ \A v \in required : [lo |-> v, hi |-> v] \in files
    /\ phase = "greedy"
    /\ remaining = Eligible
    /\ selected = <<>>
    /\ hasGap = FALSE
    /\ choices = [v \in Versions |-> NoPath]
    /\ walk = 0
    /\ building = <<>>

\* log_segment/mod.rs:1428-1454: iterate ascending (start, end); replace
\* equal-start choices, skip covered starts, and remember any resulting gap.
GreedyStep ==
    /\ phase = "greedy"
    /\ remaining # {}
    /\ LET p == First(remaining)
           empty == Len(selected) = 0
           prev == IF empty THEN NoPath ELSE selected[Len(selected)]
           sameStart == ~empty /\ prev.lo = p.lo
           covered == ~empty /\ prev.lo < prev.hi /\ p.lo <= prev.hi
       IN
       /\ remaining' = remaining \ {p}
       /\ selected' =
            IF sameStart
            THEN Append(SubSeq(selected, 1, Len(selected) - 1), p)
            ELSE IF covered THEN selected ELSE Append(selected, p)
       /\ hasGap' =
            IF sameStart \/ covered THEN hasGap
            ELSE IF empty THEN p.lo # start
            ELSE hasGap \/ prev.hi + 1 # p.lo
    /\ UNCHANGED <<inputs, phase, choices, walk, building>>

\* log_segment/mod.rs:1455-1464: try the suffix-based fallback only if
\* greedy selection is incomplete. UseFallback=FALSE is a mutation control.
FinishGreedy ==
    /\ phase = "greedy"
    /\ remaining = {}
    /\ LET complete == ~hasGap /\ Len(selected) > 0
                       /\ selected[Len(selected)].hi = LastVersion
           fallback == ~complete /\ UseFallback /\ Eligible # {}
       IN
       /\ phase' = IF fallback THEN "suffix" ELSE "done"
       /\ remaining' = IF fallback THEN Eligible ELSE {}
    /\ UNCHANGED <<inputs, selected, hasGap, choices, walk, building>>

\* log_segment/mod.rs:2244-2254: descending candidates populate a choice
\* only when its end is final or its successor already has a viable suffix.
SuffixStep ==
    /\ phase = "suffix"
    /\ remaining # {}
    /\ LET p == Last(remaining)
           viable == IF p.hi = LastVersion THEN TRUE
                     ELSE choices[p.hi + 1] # NoPath
       IN
       /\ choices' = IF viable /\ choices[p.lo] = NoPath
                      THEN [choices EXCEPT ![p.lo] = p] ELSE choices
       /\ remaining' = remaining \ {p}
    /\ UNCHANGED <<inputs, phase, selected, hasGap, walk, building>>

\* log_segment/mod.rs:2243,2256-2257: reconstruction starts at the first
\* eligible candidate. Caller validation still checks the requested start.
StartWalk ==
    /\ phase = "suffix"
    /\ remaining = {}
    /\ phase' = "walk"
    /\ walk' = First(Eligible).lo
    /\ UNCHANGED <<inputs, remaining, selected, hasGap, choices, building>>

\* log_segment/mod.rs:2258-2263: follow viable choices. A failed fallback
\* leaves the provisional greedy result for the caller's gap validation.
WalkStep ==
    /\ phase = "walk"
    /\ LET p == choices[walk]
           finished == p = NoPath \/ p.hi = LastVersion
       IN
       /\ phase' = IF finished THEN "done" ELSE "walk"
       /\ building' = IF p = NoPath THEN building ELSE Append(building, p)
       /\ selected' = IF p # NoPath /\ p.hi = LastVersion
                      THEN Append(building, p) ELSE selected
       /\ walk' = IF finished THEN walk ELSE p.hi + 1
    /\ UNCHANGED <<inputs, remaining, hasGap, choices>>

Next == GreedyStep \/ FinishGreedy \/ SuffixStep \/ StartWalk \/ WalkStep
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ files \subseteq Paths
    /\ start \in Versions
    /\ required \subseteq Versions
    /\ phase \in {"greedy", "suffix", "walk", "done"}
    /\ remaining \subseteq Eligible
    /\ selected \in Seq(Paths)
    /\ hasGap \in BOOLEAN
    /\ choices \in [Versions -> Paths \cup {NoPath}]
    /\ walk \in Versions
    /\ building \in Seq(Paths)

\* validate_replay_cover (mod.rs:2214-2232) is the success boundary.
CoversReachableRange == phase = "done" => (CanCover(start) => Complete(selected))
NoSlicedCompaction == AsSet(selected) \subseteq Eligible
NoDoubleReplay ==
    \A i \in 1..(Len(selected) - 1) : selected[i].hi < selected[i + 1].lo
RequiredCommitsStayOriginal ==
    phase = "done" /\ Complete(selected) =>
        \A v \in required : [lo |-> v, hi |-> v] \in AsSet(selected)

=============================================================================
