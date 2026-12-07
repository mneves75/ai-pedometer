---- MODULE StepTrackingRefresh ----
EXTENDS Naturals

CONSTANTS FIX_DAY_GUARD, FIX_WHEELCHAIR_RESET

VARIABLES
    day,
    displayedDay,
    displayedSteps,
    refreshInFlight,
    capturedDay,
    concurrentFetches,
    mode,
    hasLiveBaseline

vars == <<
    day, displayedDay, displayedSteps, refreshInFlight,
    capturedDay, concurrentFetches, mode, hasLiveBaseline
>>

TypeOK ==
    /\ day \in {1, 2}
    /\ displayedDay \in {1, 2}
    /\ displayedSteps \in {0, 100, 200}
    /\ refreshInFlight \in BOOLEAN
    /\ capturedDay \in {1, 2}
    /\ concurrentFetches \in 0..2
    /\ mode \in {"steps", "wheelchair"}
    /\ hasLiveBaseline \in BOOLEAN

Init ==
    /\ day = 1
    /\ displayedDay = 1
    /\ displayedSteps = 100
    /\ refreshInFlight = FALSE
    /\ capturedDay = 1
    /\ concurrentFetches = 0
    /\ mode = "steps"
    /\ hasLiveBaseline = TRUE

\* refreshChain serializes performRefreshTodayData entry
BeginRefresh ==
    /\ ~refreshInFlight
    /\ refreshInFlight' = TRUE
    /\ capturedDay' = day
    /\ concurrentFetches' = concurrentFetches + 1
    /\ UNCHANGED <<day, displayedDay, displayedSteps, mode, hasLiveBaseline>>

\* performRefreshTodayData resumes after await HealthKit fetch
CommitRefresh ==
    /\ refreshInFlight
    /\ refreshInFlight' = FALSE
    /\ concurrentFetches' = concurrentFetches - 1
    /\ IF FIX_DAY_GUARD /\ capturedDay /= day THEN
           UNCHANGED <<day, displayedDay, displayedSteps, capturedDay, mode, hasLiveBaseline>>
       ELSE
           /\ displayedDay' = capturedDay
           /\ displayedSteps' = IF capturedDay = 1 THEN 100 ELSE 200
           /\ hasLiveBaseline' = (mode = "steps")
           /\ UNCHANGED <<day, capturedDay, mode>>

\* updateLiveData observes midnight rollover outside refreshChain
MidnightRollover ==
    /\ day = 1
    /\ day' = 2
    /\ displayedDay' = 2
    /\ displayedSteps' = 0
    /\ hasLiveBaseline' = FALSE
    /\ UNCHANGED <<refreshInFlight, capturedDay, concurrentFetches, mode>>

\* Switch to wheelchair mode (clears liveBaseline when fixed)
SwitchToWheelchair ==
    /\ mode = "steps"
    /\ ~refreshInFlight
    /\ mode' = "wheelchair"
    /\ hasLiveBaseline' = IF FIX_WHEELCHAIR_RESET THEN FALSE ELSE hasLiveBaseline
    /\ UNCHANGED <<day, displayedDay, displayedSteps, refreshInFlight, capturedDay, concurrentFetches>>

Next ==
    \/ BeginRefresh
    \/ CommitRefresh
    \/ MidnightRollover
    \/ SwitchToWheelchair

Spec == Init /\ [][Next]_vars

SingleFlightFetch == concurrentFetches <= 1

NoStaleDayOverwrite == (day = 2 /\ displayedDay = 2) => (displayedSteps /= 100)

WheelchairNoBaseline == (mode = "wheelchair") => ~hasLiveBaseline
====
