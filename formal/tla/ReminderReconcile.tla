---- MODULE ReminderReconcile ----
\* ReminderService.reconcile makes iOS match one saved preference. Every change starts a run, and a run replaces and
\* waits for the one before it. The daily and the smart reminder follow the same steps, so one stands for both.
EXTENDS Naturals

CONSTANTS SERIAL_RUNS, OWN_WORDS_FIRST, PERMISSION_KEEPS_PREFERENCE

Runs == 1..2

VARIABLES
    wanted,        \* the saved preference
    userChoice,    \* what the user last chose
    allowed,       \* notification permission in iOS
    modelReady,    \* Apple Intelligence can write
    pending,       \* the reminder waits in iOS
    requested,     \* something changed since the last run started
    step,          \* where each run is
    runWanted      \* the preference each run read when it started

vars == <<wanted, userChoice, allowed, modelReady, pending, requested, step, runWanted>>

TypeOK ==
    /\ {wanted, userChoice, allowed, modelReady, pending, requested} \subseteq BOOLEAN
    /\ step \in [Runs -> {"none", "matching", "asking"}]
    /\ runWanted \in [Runs -> BOOLEAN]

Init ==
    /\ wanted \in BOOLEAN
    /\ userChoice = wanted
    /\ allowed \in BOOLEAN
    /\ modelReady \in BOOLEAN
    /\ pending = FALSE
    /\ requested = TRUE
    /\ step = [r \in Runs |-> "none"]
    /\ runWanted = [r \in Runs |-> FALSE]

UserToggles ==
    /\ wanted' = ~wanted
    /\ userChoice' = ~wanted
    /\ requested' = TRUE
    /\ UNCHANGED <<allowed, modelReady, pending, step, runWanted>>

\* The app notices when it comes back to the front, which starts a run.
PermissionChanges ==
    /\ allowed' = ~allowed
    /\ wanted' = IF PERMISSION_KEEPS_PREFERENCE THEN wanted ELSE wanted /\ allowed'
    /\ requested' = TRUE
    /\ UNCHANGED <<userChoice, modelReady, pending, step, runWanted>>

ModelChanges ==
    /\ modelReady' = ~modelReady
    /\ requested' = TRUE
    /\ UNCHANGED <<wanted, userChoice, allowed, pending, step, runWanted>>

StartRun(r) ==
    /\ requested
    /\ step[r] = "none"
    /\ SERIAL_RUNS => \A other \in Runs : step[other] = "none"
    /\ step' = [step EXCEPT ![r] = "matching"]
    /\ runWanted' = [runWanted EXCEPT ![r] = wanted]
    /\ requested' = FALSE
    /\ UNCHANGED <<wanted, userChoice, allowed, modelReady, pending>>

Match(r) ==
    /\ step[r] = "matching"
    /\ IF ~runWanted[r] THEN
           /\ pending' = FALSE
           /\ step' = [step EXCEPT ![r] = "none"]
       ELSE IF ~allowed THEN
           /\ pending' = pending
           /\ step' = [step EXCEPT ![r] = "none"]
       ELSE
           /\ pending' = (pending \/ OWN_WORDS_FIRST)
           /\ step' = [step EXCEPT ![r] = IF modelReady THEN "asking" ELSE "none"]
    /\ UNCHANGED <<wanted, userChoice, allowed, modelReady, requested, runWanted>>

\* The model's words replace the app's own. It may also fail, or write something unusable.
ModelAnswers(r) ==
    /\ step[r] = "asking"
    /\ step' = [step EXCEPT ![r] = "none"]
    /\ pending' \in {pending, TRUE}
    /\ UNCHANGED <<wanted, userChoice, allowed, modelReady, requested, runWanted>>

Next ==
    \/ UserToggles
    \/ PermissionChanges
    \/ ModelChanges
    \/ \E r \in Runs : StartRun(r) \/ Match(r) \/ ModelAnswers(r)

Spec == Init /\ [][Next]_vars

Settled == ~requested /\ \A r \in Runs : step[r] = "none"

\* Turned off means gone, whatever permission says. Turned on means pending as soon as permission allows it.
IOSMatchesThePreference ==
    Settled => /\ ~wanted => ~pending
               /\ (wanted /\ allowed) => pending

OnlyTheUserChangesThePreference == wanted = userChoice
====
