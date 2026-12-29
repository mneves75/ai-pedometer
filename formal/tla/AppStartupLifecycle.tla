---- MODULE AppStartupLifecycle ----
\* Models AppStartupCoordinator: waiting -> starting -> complete.
\* Cancellation before final sync resets to waiting so a retry runs.
\* Cancellation after final sync returns keeps complete so side effects run at most once.
EXTENDS Naturals

CONSTANTS RESET_ON_EARLY_CANCEL, PRESERVE_COMPLETE_ON_LATE_CANCEL

VARIABLES
    phase,          \* "waiting", "starting", "complete"
    effectRuns,     \* count of completed full startup executions
    canRetryAfterEarlyCancel

vars == <<phase, effectRuns, canRetryAfterEarlyCancel>>

TypeOK ==
    /\ phase \in {"waiting", "starting", "complete"}
    /\ effectRuns \in 0..2
    /\ canRetryAfterEarlyCancel \in BOOLEAN

Init ==
    /\ phase = "waiting"
    /\ effectRuns = 0
    /\ canRetryAfterEarlyCancel = TRUE

BeginStartup ==
    /\ phase = "waiting"
    /\ phase' = "starting"
    /\ UNCHANGED <<effectRuns, canRetryAfterEarlyCancel>>

EarlyCancel ==
    /\ phase = "starting"
    /\ phase' = IF RESET_ON_EARLY_CANCEL THEN "waiting" ELSE "starting"
    /\ canRetryAfterEarlyCancel' = (phase' = "waiting")
    /\ UNCHANGED effectRuns

FinishStartup(lateCancel) ==
    /\ phase = "starting"
    /\ effectRuns' = effectRuns + 1
    /\ phase' = IF ~lateCancel \/ PRESERVE_COMPLETE_ON_LATE_CANCEL THEN "complete" ELSE "waiting"
    /\ UNCHANGED canRetryAfterEarlyCancel

Next ==
    \/ BeginStartup
    \/ EarlyCancel
    \/ \E late \in BOOLEAN : FinishStartup(late)
    \/ (phase = "complete" /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

RetryAfterEarlyCancelSucceeds == canRetryAfterEarlyCancel
SideEffectsAtMostOnce == effectRuns <= 1
====
