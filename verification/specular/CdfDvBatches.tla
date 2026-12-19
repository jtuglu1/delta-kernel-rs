--------------------------- MODULE CdfDvBatches ---------------------------
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS MaxRows, ExtendPairsWithTrue, GuardExhaustedPairs

Directions == {"insert", "delete"}
NoMask == [present |-> FALSE, bits |-> <<>>]

VARIABLES rowCount, before, after, mode, position, masks, emitted
vars == <<rowCount, before, after, mode, position, masks, emitted>>
inputs == <<rowCount, before, after, mode>>

Rows == 0..(rowCount - 1)
Maximum(s) == CHOOSE x \in s : \A y \in s : y <= x

\* table_changes/resolve_dvs.rs:117-128: paired DVs become selection
\* sets; unpaired Adds/Removes retain an ordinary deletion set.
Marked(d) ==
    IF mode = "pair"
    THEN IF d = "insert" THEN before \ after ELSE after \ before
    ELSE IF d = "insert" THEN after ELSE before

HasFile(d) ==
    IF mode = "pair" THEN Marked(d) # {}
    ELSE (mode = "add" /\ d = "insert")
         \/ (mode = "remove" /\ d = "delete")

\* actions/deletion_vector.rs:775-800: vectors end at the largest bit.
\* table_changes/resolve_dvs.rs:131-139: empty vectors become None.
InitialMask(d) ==
    LET marked == Marked(d)
    IN IF ~HasFile(d) \/ marked = {} THEN NoMask
       ELSE [present |-> TRUE,
             bits |-> [i \in 1..(Maximum(marked) + 1) |->
                 IF mode = "pair" THEN i - 1 \in marked
                 ELSE i - 1 \notin marked]]

\* Independent row-membership oracle: compare visible pre/post rows,
\* rather than deriving the answer from boolean-vector operations.
Expected(d) ==
    LET preVisible == Rows \ before
        postVisible == Rows \ after
    IN IF mode = "pair"
       THEN IF d = "insert" THEN postVisible \ preVisible
            ELSE preVisible \ postVisible
       ELSE IF ~HasFile(d) THEN {}
            ELSE IF d = "insert" THEN postVisible ELSE preVisible

Init ==
    /\ rowCount \in 1..MaxRows
    /\ before \in SUBSET Rows
    /\ after \in SUBSET Rows
    /\ mode \in {"pair", "add", "remove"}
    /\ position = [d \in Directions |-> IF HasFile(d) THEN 0 ELSE rowCount]
    /\ masks = [d \in Directions |-> InitialMask(d)]
    /\ emitted = [d \in Directions |-> {}]

\* table_changes/scan.rs:304-308: one physical file is read without
\* row-group predicate pruning, preserving physical row positions.
ReadBatch(d, count) ==
    /\ position[d] < rowCount
    /\ count \in 1..(rowCount - position[d])
    /\ LET mask == masks[d]
           short == count >= Len(mask.bits)
           extension == mode # "pair" \/ ExtendPairsWithTrue
           \* actions/deletion_vector.rs:819-827: split or extend Some,
           \* and return None once the stored vector has been consumed.
           batchBits == IF ~mask.present THEN <<>>
                        ELSE [i \in 1..count |->
                            IF i <= Len(mask.bits) THEN mask.bits[i]
                            ELSE extension]
           rest == IF ~mask.present \/ short THEN NoMask
                   ELSE [present |-> TRUE,
                         bits |-> SubSeq(mask.bits, count + 1, Len(mask.bits))]
           \* table_changes/scan.rs:348-360: None on a paired file
           \* means an exhausted change mask; its tail is all false.
           batchPresent == mask.present
                           \/ (mode = "pair" /\ GuardExhaustedPairs)
           selected == {i \in 1..count :
                IF mask.present THEN batchBits[i]
                ELSE ~batchPresent}
       IN
       /\ emitted' = [emitted EXCEPT ![d] =
              @ \cup {position[d] + i - 1 : i \in selected}]
       /\ masks' = [masks EXCEPT ![d] = rest]
       /\ position' = [position EXCEPT ![d] = @ + count]
    /\ UNCHANGED inputs

Next == \E d \in Directions, count \in 1..rowCount : ReadBatch(d, count)
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ rowCount \in 1..MaxRows
    /\ before \subseteq Rows
    /\ after \subseteq Rows
    /\ mode \in {"pair", "add", "remove"}
    /\ position \in [Directions -> 0..rowCount]
    /\ emitted \in [Directions -> SUBSET Rows]
    /\ \A d \in Directions :
        /\ masks[d].present \in BOOLEAN
        /\ masks[d].bits \in Seq(BOOLEAN)
        /\ Len(masks[d].bits) <= rowCount
        /\ ~masks[d].present => masks[d].bits = <<>>

\* Check every emitted prefix, including batches after mask exhaustion.
EmitsExactlyVisibleChanges ==
    \A d \in Directions : emitted[d] = Expected(d) \cap (0..(position[d] - 1))

PairedChangesDisjoint == mode = "pair" => emitted["insert"] \cap emitted["delete"] = {}
=============================================================================
