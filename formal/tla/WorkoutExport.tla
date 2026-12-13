---- MODULE WorkoutExport ----
EXTENDS Naturals

CONSTANTS LOOKUP_FIRST, KEEP_PENDING
VARIABLES durable, flight, copies
vars == <<durable, flight, copies>>

\* One finished workout has a stable external identifier persisted before export.
\* Callers share the same flight. Lookup is assumed to see a prior acknowledged write.
Init == durable = "pending" /\ flight = "idle" /\ copies = 0
TypeOK ==
    /\ durable \in {"pending", "exported"}
    /\ flight \in {"idle", "creating", "acknowledged"}
    /\ copies \in 0..2

Lookup ==
    /\ durable = "pending" /\ flight = "idle"
    /\ flight' = IF LOOKUP_FIRST /\ copies > 0 THEN "acknowledged" ELSE "creating"
    /\ UNCHANGED <<durable, copies>>

Create ==
    /\ flight = "creating"
    /\ copies' = copies + 1
    /\ flight' = "acknowledged"
    /\ UNCHANGED durable

\* A deferred or failed export must remain eligible for reconciliation.
RetryLater ==
    /\ flight = "creating"
    /\ flight' = "idle"
    /\ durable' = IF KEEP_PENDING THEN "pending" ELSE "exported"
    /\ UNCHANGED copies

\* Process loss before local save also covers a failed save followed by relaunch.
Relaunch ==
    /\ flight /= "idle"
    /\ flight' = "idle"
    /\ UNCHANGED <<durable, copies>>

SaveResult ==
    /\ flight = "acknowledged"
    /\ flight' = "idle"
    /\ durable' = "exported"
    /\ UNCHANGED copies

Next == Lookup \/ Create \/ RetryLater \/ Relaunch \/ SaveResult
        \/ (durable = "exported" /\ UNCHANGED vars)
Spec == Init /\ [][Next]_vars

NoDuplicate == copies <= 1
PendingUntilWritten == copies = 0 => durable = "pending"
====
