---- MODULE StepTrackingRefresh ----
EXTENDS Naturals

CONSTANTS FIX_DAY_GUARD, FIX_MODE_GUARD, FIX_WHEELCHAIR_RESET

\* hasLiveBaseline is LivePedometer.hasBaseline: .starting with a seed, or .running.
\* .starting without a seed and .stopped have no baseline.

VARIABLES
    day,
    displayedDay,
    displayedSteps,
    refreshInFlight,
    capturedDay,
    capturedMode,
    concurrentFetches,
    mode,
    hasLiveBaseline

vars == <<
    day, displayedDay, displayedSteps, refreshInFlight,
    capturedDay, capturedMode, concurrentFetches, mode, hasLiveBaseline
>>

TypeOK ==
    /\ day \in {1, 2}
    /\ displayedDay \in {1, 2}
    /\ displayedSteps \in {0, 100, 200}
    /\ refreshInFlight \in BOOLEAN
    /\ capturedDay \in {1, 2}
    /\ capturedMode \in {"steps", "wheelchair"}
    /\ concurrentFetches \in 0..2
    /\ mode \in {"steps", "wheelchair"}
    /\ hasLiveBaseline \in BOOLEAN

Init ==
    /\ day = 1
    /\ displayedDay = 1
    /\ displayedSteps = 100
    /\ refreshInFlight = FALSE
    /\ capturedDay = 1
    /\ capturedMode = "steps"
    /\ concurrentFetches = 0
    /\ mode = "steps"
    /\ hasLiveBaseline = TRUE

\* refreshChain serializes performRefreshTodayData entry
BeginRefresh ==
    /\ ~refreshInFlight
    /\ refreshInFlight' = TRUE
    /\ capturedDay' = day
    /\ capturedMode' = mode
    /\ concurrentFetches' = concurrentFetches + 1
    /\ UNCHANGED <<day, displayedDay, displayedSteps, mode, hasLiveBaseline>>

\* performRefreshTodayData resumes after await HealthKit fetch
CommitRefresh ==
    /\ refreshInFlight
    /\ refreshInFlight' = FALSE
    /\ concurrentFetches' = concurrentFetches - 1
    /\ IF (FIX_DAY_GUARD /\ capturedDay /= day) \/ (FIX_MODE_GUARD /\ capturedMode /= mode) THEN
           UNCHANGED <<day, displayedDay, displayedSteps, capturedDay, capturedMode, mode, hasLiveBaseline>>
       ELSE
           /\ displayedDay' = capturedDay
           /\ displayedSteps' = IF capturedDay = 1 THEN 100 ELSE 200
           /\ hasLiveBaseline' = (capturedMode = "steps")
           /\ UNCHANGED <<day, capturedDay, capturedMode, mode>>

\* updateLiveData observes midnight rollover outside refreshChain
MidnightRollover ==
    /\ day = 1
    /\ day' = 2
    /\ displayedDay' = 2
    /\ displayedSteps' = 0
    /\ hasLiveBaseline' = FALSE
    /\ UNCHANGED <<refreshInFlight, capturedDay, capturedMode, concurrentFetches, mode>>

\* Switch to wheelchair mode even while a steps refresh is in flight
SwitchToWheelchair ==
    /\ mode = "steps"
    /\ mode' = "wheelchair"
    /\ hasLiveBaseline' = IF FIX_WHEELCHAIR_RESET THEN FALSE ELSE hasLiveBaseline
    /\ UNCHANGED <<day, displayedDay, displayedSteps, refreshInFlight, capturedDay, capturedMode, concurrentFetches>>

Next ==
    \/ BeginRefresh
    \/ CommitRefresh
    \/ MidnightRollover
    \/ SwitchToWheelchair

Spec == Init /\ [][Next]_vars

SingleFlightFetch == concurrentFetches <= 1

NoStaleDayOverwrite == displayedDay = day /\ (day = 2 => displayedSteps /= 100)

WheelchairNoBaseline == (mode = "wheelchair") => ~hasLiveBaseline
====
