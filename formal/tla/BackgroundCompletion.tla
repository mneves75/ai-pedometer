---- MODULE BackgroundCompletion ----
EXTENDS Naturals

CONSTANT SINGLE_COMPLETION
VARIABLES worker, expired, completions
vars == <<worker, expired, completions>>

TypeOK ==
    /\ worker \in {"refreshing", "ready", "stopped"}
    /\ expired \in BOOLEAN
    /\ completions \in 0..2

Init ==
    /\ worker = "refreshing"
    /\ expired = FALSE
    /\ completions = 0

\* Expiration can race between the final cancellation check and the lock.
CheckCancellation ==
    /\ worker = "refreshing"
    /\ worker' = IF expired THEN "stopped" ELSE "ready"
    /\ UNCHANGED <<expired, completions>>

Complete == IF SINGLE_COMPLETION /\ completions > 0 THEN completions ELSE completions + 1

Expire ==
    /\ ~expired
    /\ expired' = TRUE
    /\ completions' = Complete
    /\ UNCHANGED worker

Finish ==
    /\ worker = "ready"
    /\ worker' = "stopped"
    /\ completions' = Complete
    /\ UNCHANGED expired

Next == CheckCancellation \/ Expire \/ Finish \/ (worker = "stopped" /\ UNCHANGED vars)
Spec == Init /\ [][Next]_vars

SingleCompletion == completions <= 1
StoppedImpliesCompletion == (expired \/ worker = "stopped") => completions > 0
====
