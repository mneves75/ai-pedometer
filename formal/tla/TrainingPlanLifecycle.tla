---- MODULE TrainingPlanLifecycle ----
\* Models TrainingPlanService transitions: active <-> paused -> completed/abandoned,
\* soft-delete, save failure rollback, and single-flight creation.
EXTENDS Naturals

CONSTANTS GUARD_TRANSITIONS, ROLLBACK_ON_SAVE_FAILURE, CHECK_SINGLE_CREATE

Statuses == {"active", "paused", "completed", "abandoned"}

VARIABLES
    status,          \* "active", "paused", "completed", "abandoned"
    deleted,         \* BOOLEAN (soft-deleted)
    storedStatus,    \* persisted status in SwiftData
    storedDeleted,   \* persisted deleted flag in SwiftData
    inFlightCreates, \* count of concurrent createPlan calls
    terminalReverted

vars == <<status, deleted, storedStatus, storedDeleted, inFlightCreates, terminalReverted>>

TypeOK ==
    /\ status \in Statuses
    /\ storedStatus \in Statuses
    /\ deleted \in BOOLEAN
    /\ storedDeleted \in BOOLEAN
    /\ inFlightCreates \in 0..2
    /\ terminalReverted \in BOOLEAN

Init ==
    /\ status = "active"
    /\ deleted = FALSE
    /\ storedStatus = "active"
    /\ storedDeleted = FALSE
    /\ inFlightCreates = 0
    /\ terminalReverted = FALSE

Transition(target, saveOk) ==
    /\ LET allowed ==
           CASE target = "paused"    -> (~deleted /\ status = "active")
             [] target = "active"    -> (~deleted /\ status = "paused")
             [] target = "completed" -> (~deleted /\ status \in {"active", "paused"})
             [] target = "abandoned" -> (~deleted /\ status \in {"active", "paused"})
       IN /\ (GUARD_TRANSITIONS => allowed)
          /\ terminalReverted' =
                 IF (storedStatus \in {"completed", "abandoned"} \/ storedDeleted) /\ target /= storedStatus
                 THEN TRUE
                 ELSE terminalReverted
          /\ IF saveOk THEN
                 /\ status' = target
                 /\ storedStatus' = target
             ELSE
                 /\ status' = IF ROLLBACK_ON_SAVE_FAILURE THEN storedStatus ELSE target
                 /\ storedStatus' = storedStatus
          /\ UNCHANGED <<deleted, storedDeleted, inFlightCreates>>

SoftDelete(saveOk) ==
    /\ (GUARD_TRANSITIONS => ~deleted)
    /\ IF saveOk THEN
           /\ deleted' = TRUE
           /\ storedDeleted' = TRUE
       ELSE
           /\ deleted' = IF ROLLBACK_ON_SAVE_FAILURE THEN storedDeleted ELSE TRUE
           /\ storedDeleted' = storedDeleted
    /\ UNCHANGED <<status, storedStatus, inFlightCreates, terminalReverted>>

BeginCreate ==
    /\ inFlightCreates < 2
    /\ (CHECK_SINGLE_CREATE => inFlightCreates = 0)
    /\ inFlightCreates' = inFlightCreates + 1
    /\ UNCHANGED <<status, deleted, storedStatus, storedDeleted, terminalReverted>>

EndCreate ==
    /\ inFlightCreates > 0
    /\ inFlightCreates' = inFlightCreates - 1
    /\ UNCHANGED <<status, deleted, storedStatus, storedDeleted, terminalReverted>>

Next ==
    \/ \E target \in Statuses, ok \in BOOLEAN : Transition(target, ok)
    \/ \E ok \in BOOLEAN : SoftDelete(ok)
    \/ BeginCreate
    \/ EndCreate

Spec == Init /\ [][Next]_vars

TerminalStatesStayTerminal == ~terminalReverted
MemoryMatchesStore == (status = storedStatus) /\ (deleted = storedDeleted)
AtMostOneCreate == inFlightCreates <= 1
====
