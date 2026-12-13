---- MODULE WorkoutLifecycle ----
EXTENDS Naturals

CONSTANTS FIX_START_GUARD, FIX_THROTTLE_GEN, FIX_TERMINATION_GUARD

VARIABLES
    cleanupDone,
    startWaiters,
    isStarting,
    phase,
    activeSessions,
    isTerminating,
    inFlightThrottleGen,
    throttleGen,
    throttleSet,
    settledCompleted,
    hkExports

vars == <<
    cleanupDone, startWaiters, isStarting, phase, activeSessions,
    isTerminating, inFlightThrottleGen, throttleGen, throttleSet,
    settledCompleted, hkExports
>>

Phases == {"idle", "preparing", "active", "paused", "completed", "failed"}

TypeOK ==
    /\ cleanupDone \in BOOLEAN
    /\ startWaiters \in 0..2
    /\ isStarting \in BOOLEAN
    /\ phase \in Phases
    /\ activeSessions \in 0..2
    /\ isTerminating \in BOOLEAN
    /\ inFlightThrottleGen \in 0..3
    /\ throttleGen \in 1..3
    /\ throttleSet \in BOOLEAN
    /\ settledCompleted \in BOOLEAN
    /\ hkExports \in 0..2

Init ==
    /\ cleanupDone = FALSE
    /\ startWaiters = 0
    /\ isStarting = FALSE
    /\ phase = "idle"
    /\ activeSessions = 0
    /\ isTerminating = FALSE
    /\ inFlightThrottleGen = 0
    /\ throttleGen = 1
    /\ throttleSet = FALSE
    /\ settledCompleted = FALSE
    /\ hkExports = 0

\* WorkoutSessionController.startWorkout entry before awaiting orphanedActivityCleanup
StartWorkoutEnter ==
    /\ ~isTerminating
    /\ activeSessions = 0
    /\ phase \in {"idle", "completed", "failed"}
    /\ startWaiters < 2
    /\ IF FIX_START_GUARD THEN ~isStarting ELSE TRUE
    /\ IF cleanupDone THEN
           /\ activeSessions' = activeSessions + 1
           /\ phase' = "preparing"
           /\ settledCompleted' = FALSE
           /\ hkExports' = 0
           /\ isStarting' = FALSE
           /\ UNCHANGED <<cleanupDone, startWaiters, isTerminating, inFlightThrottleGen, throttleGen, throttleSet>>
       ELSE
           /\ startWaiters' = startWaiters + 1
           /\ isStarting' = IF FIX_START_GUARD THEN TRUE ELSE isStarting
           /\ UNCHANGED <<cleanupDone, phase, activeSessions, isTerminating, inFlightThrottleGen, throttleGen, throttleSet, settledCompleted, hkExports>>

\* orphanedActivityCleanup finishes
FinishCleanup ==
    /\ ~cleanupDone
    /\ cleanupDone' = TRUE
    /\ UNCHANGED <<startWaiters, isStarting, phase, activeSessions, isTerminating, inFlightThrottleGen, throttleGen, throttleSet, settledCompleted, hkExports>>

\* startWorkout resumes after awaiting orphanedActivityCleanup
StartWorkoutResume ==
    /\ cleanupDone
    /\ startWaiters > 0
    /\ ~isTerminating
    /\ startWaiters' = startWaiters - 1
    /\ isStarting' = FALSE
    /\ IF FIX_START_GUARD /\ activeSessions > 0 THEN
           UNCHANGED <<cleanupDone, phase, activeSessions, isTerminating, inFlightThrottleGen, throttleGen, throttleSet, settledCompleted, hkExports>>
       ELSE
           /\ activeSessions' = activeSessions + 1
           /\ phase' = "preparing"
           /\ settledCompleted' = FALSE
           /\ hkExports' = 0
           /\ UNCHANGED <<cleanupDone, isTerminating, inFlightThrottleGen, throttleGen, throttleSet>>

\* startWorkout completes auth + metricsSource.start and transitions .preparing -> .active
PromotePreparingToActive ==
    /\ phase = "preparing"
    \* The session is still attached during finish, but the trace counts only live owners.
    /\ IF FIX_TERMINATION_GUARD THEN ~isTerminating /\ ~settledCompleted ELSE TRUE
    /\ phase' = "active"
    /\ activeSessions' = 1
    /\ UNCHANGED <<cleanupDone, startWaiters, isStarting, isTerminating, inFlightThrottleGen, throttleGen, throttleSet, settledCompleted, hkExports>>

\* updateMetrics begins async liveActivityManager.update
BeginLiveActivityUpdate ==
    /\ phase = "active"
    /\ ~isTerminating
    /\ inFlightThrottleGen = 0
    /\ inFlightThrottleGen' = throttleGen
    /\ UNCHANGED <<cleanupDone, startWaiters, isStarting, phase, activeSessions, isTerminating, throttleGen, throttleSet, settledCompleted, hkExports>>

\* updateMetrics resumes after await liveActivityManager.update
CommitLiveActivityUpdate ==
    /\ inFlightThrottleGen > 0
    /\ inFlightThrottleGen' = 0
    /\ IF FIX_THROTTLE_GEN THEN
           IF inFlightThrottleGen = throttleGen /\ phase = "active" /\ ~isTerminating THEN
               throttleSet' = TRUE
           ELSE
               throttleSet' = throttleSet
       ELSE
           throttleSet' = TRUE
    /\ UNCHANGED <<cleanupDone, startWaiters, isStarting, phase, activeSessions, isTerminating, throttleGen, settledCompleted, hkExports>>

\* pauseWorkout resets live activity throttle and enters paused
PauseWorkout ==
    /\ phase = "active"
    /\ ~isTerminating
    /\ phase' = "paused"
    /\ throttleSet' = FALSE
    /\ throttleGen' = IF throttleGen < 3 THEN throttleGen + 1 ELSE 1
    /\ UNCHANGED <<cleanupDone, startWaiters, isStarting, activeSessions, isTerminating, inFlightThrottleGen, settledCompleted, hkExports>>

\* resumeWorkout transitions paused -> active
ResumeWorkout ==
    /\ phase = "paused"
    /\ ~isTerminating
    /\ phase' = "active"
    /\ throttleSet' = FALSE
    /\ throttleGen' = IF throttleGen < 3 THEN throttleGen + 1 ELSE 1
    /\ UNCHANGED <<cleanupDone, startWaiters, isStarting, activeSessions, isTerminating, inFlightThrottleGen, settledCompleted, hkExports>>

\* finishWorkout saves session (.pending) and reconciles export once
FinishWorkoutBegin ==
    /\ ~isTerminating
    /\ activeSessions = 1
    /\ phase \in {"preparing", "active", "paused"}
    /\ isTerminating' = TRUE
    /\ activeSessions' = 0
    /\ settledCompleted' = TRUE
    /\ throttleSet' = FALSE
    /\ throttleGen' = IF throttleGen < 3 THEN throttleGen + 1 ELSE 1
    /\ UNCHANGED <<cleanupDone, startWaiters, isStarting, phase, inFlightThrottleGen, hkExports>>

FinishWorkoutCommit ==
    /\ isTerminating
    /\ isTerminating' = FALSE
    /\ phase' = "completed"
    /\ hkExports' = IF hkExports < 2 THEN hkExports + 1 ELSE hkExports
    /\ UNCHANGED <<cleanupDone, startWaiters, isStarting, activeSessions, inFlightThrottleGen, throttleGen, throttleSet, settledCompleted>>

\* explicit reset event before idle reuse
ResetCompleted ==
    /\ ~isTerminating
    /\ phase \in {"completed", "failed"}
    /\ phase' = "idle"
    /\ settledCompleted' = FALSE
    /\ hkExports' = 0
    /\ UNCHANGED <<cleanupDone, startWaiters, isStarting, activeSessions, isTerminating, inFlightThrottleGen, throttleGen, throttleSet>>

Next ==
    \/ StartWorkoutEnter
    \/ FinishCleanup
    \/ StartWorkoutResume
    \/ PromotePreparingToActive
    \/ BeginLiveActivityUpdate
    \/ CommitLiveActivityUpdate
    \/ PauseWorkout
    \/ ResumeWorkout
    \/ FinishWorkoutBegin
    \/ FinishWorkoutCommit
    \/ ResetCompleted

Spec == Init /\ [][Next]_vars

AtMostOneActiveSession == activeSessions <= 1

ThrottleResetNeverClobbered == (phase = "paused") => ~throttleSet

CompletedNeverRevertsToActive == settledCompleted => (activeSessions = 0 /\ (isTerminating \/ phase /= "active"))

NoDuplicateHealthKitExport == hkExports <= 1
====
