---- MODULE HealthKitSyncSerialization ----
\* Models concurrent callers of HealthKitSyncService matching production ordering:
\*   StartSync -> async HealthKit read -> synchronous MainActor guard + fetch/upsert/save (no await between them).
\* `syncEnabled` may flip directly (UserDefaults change without generation bump) OR via SettingsView
\* `off -> on` toggling, which calls `invalidatePendingSyncs()` and bumps `syncGeneration`.
EXTENDS Naturals, FiniteSets

CONSTANTS SERIALIZE_RUNS, CHECK_ENABLED_BEFORE_WRITE, CHECK_GENERATION

Callers == 1..2

VARIABLES
    syncEnabled,
    syncGeneration,
    toggleCount,
    phase,         \* per caller: "idle", "reading"
    callerGen,     \* captured syncGeneration when the caller entered
    dailyRows,     \* DailyStepRecord rows created on MainActor during FinishReadAndCommit
    overlapSeen,   \* TRUE if two callers were simultaneously active
    wroteDisabled, \* TRUE if a commit happened while syncEnabled = FALSE
    wroteRetired   \* TRUE if a commit happened from a retired syncGeneration

vars == <<syncEnabled, syncGeneration, toggleCount, phase, callerGen, dailyRows, overlapSeen, wroteDisabled, wroteRetired>>

TypeOK ==
    /\ syncEnabled \in BOOLEAN
    /\ syncGeneration \in 0..2
    /\ toggleCount \in 0..2
    /\ phase \in [Callers -> {"idle", "reading"}]
    /\ callerGen \in [Callers -> 0..2]
    /\ dailyRows \in 0..2
    /\ overlapSeen \in BOOLEAN
    /\ wroteDisabled \in BOOLEAN
    /\ wroteRetired \in BOOLEAN

ActiveCount == Cardinality({c \in Callers : phase[c] /= "idle"})

Init ==
    /\ syncEnabled = TRUE
    /\ syncGeneration = 0
    /\ toggleCount = 0
    /\ phase = [c \in Callers |-> "idle"]
    /\ callerGen = [c \in Callers |-> 0]
    /\ dailyRows = 0
    /\ overlapSeen = FALSE
    /\ wroteDisabled = FALSE
    /\ wroteRetired = FALSE

StartSync(c) ==
    /\ syncEnabled
    /\ phase[c] = "idle"
    /\ SERIALIZE_RUNS => ActiveCount = 0
    /\ phase' = [phase EXCEPT ![c] = "reading"]
    /\ callerGen' = [callerGen EXCEPT ![c] = syncGeneration]
    /\ overlapSeen' = IF ActiveCount >= 1 THEN TRUE ELSE overlapSeen
    /\ UNCHANGED <<syncEnabled, syncGeneration, toggleCount, dailyRows, wroteDisabled, wroteRetired>>

\* Production checks isSyncEnabled + syncGeneration, fetches existing DailyStepRecord rows,
\* upserts, and saves synchronously on MainActor with no suspension point between guard and save.
FinishReadAndCommit(c) ==
    /\ phase[c] = "reading"
    /\ phase' = [phase EXCEPT ![c] = "idle"]
    /\ IF (CHECK_ENABLED_BEFORE_WRITE /\ ~syncEnabled) \/ (CHECK_GENERATION /\ callerGen[c] /= syncGeneration) THEN
           UNCHANGED <<syncEnabled, syncGeneration, toggleCount, callerGen, dailyRows, overlapSeen, wroteDisabled, wroteRetired>>
       ELSE
           /\ dailyRows' = IF dailyRows = 0 THEN 1 ELSE dailyRows
           /\ wroteDisabled' = IF ~syncEnabled THEN TRUE ELSE wroteDisabled
           /\ wroteRetired' = IF callerGen[c] /= syncGeneration THEN TRUE ELSE wroteRetired
           /\ UNCHANGED <<syncEnabled, syncGeneration, toggleCount, callerGen, overlapSeen>>

\* Direct UserDefaults mutation (no SettingsView invalidation call).
ToggleSyncDirect ==
    /\ toggleCount < 2
    /\ syncEnabled' = ~syncEnabled
    /\ toggleCount' = toggleCount + 1
    /\ UNCHANGED <<syncGeneration, phase, callerGen, dailyRows, overlapSeen, wroteDisabled, wroteRetired>>

\* SettingsView toggle calling healthKitSyncService.invalidatePendingSyncs().
ToggleSyncInvalidating ==
    /\ toggleCount < 2
    /\ syncGeneration < 2
    /\ syncEnabled' = ~syncEnabled
    /\ syncGeneration' = syncGeneration + 1
    /\ toggleCount' = toggleCount + 1
    /\ UNCHANGED <<phase, callerGen, dailyRows, overlapSeen, wroteDisabled, wroteRetired>>

Next ==
    \/ ToggleSyncDirect
    \/ ToggleSyncInvalidating
    \/ \E c \in Callers : StartSync(c) \/ FinishReadAndCommit(c)

Spec == Init /\ [][Next]_vars

AtMostOneInFlight == ~overlapSeen
NoWriteWhenSyncDisabled == ~wroteDisabled
NoWriteFromRetiredGeneration == ~wroteRetired
====
