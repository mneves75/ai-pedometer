---- MODULE InsightGeneration ----
EXTENDS Naturals

CONSTANTS FIX_GEN_GUARD, FIX_CANCELLABLE_WAITERS, FIX_NO_TRANSIENT_FALLBACK_CACHE

VARIABLES
    cacheGen,
    cachePopulatedGen,
    cacheErrorPoisoned,
    flightActive,
    flightGen,
    waiterState,
    cancellationHandled

vars == <<
    cacheGen, cachePopulatedGen, cacheErrorPoisoned,
    flightActive, flightGen, waiterState, cancellationHandled
>>

TypeOK ==
    /\ cacheGen \in 1..3
    /\ cachePopulatedGen \in 0..3
    /\ cacheErrorPoisoned \in BOOLEAN
    /\ flightActive \in BOOLEAN
    /\ flightGen \in 1..3
    /\ cancellationHandled \in BOOLEAN
    /\ waiterState \in {"none", "waiting", "cancelled", "done"}

Init ==
    /\ cacheGen = 1
    /\ cachePopulatedGen = 0
    /\ cacheErrorPoisoned = FALSE
    /\ flightActive = FALSE
    /\ flightGen = 1
    /\ waiterState = "none"
    /\ cancellationHandled = FALSE

StartFlight ==
    /\ ~flightActive
    /\ flightActive' = TRUE
    /\ flightGen' = cacheGen
    /\ UNCHANGED <<cacheGen, cachePopulatedGen, cacheErrorPoisoned, waiterState, cancellationHandled>>

EnqueueWaiter ==
    /\ flightActive
    /\ waiterState = "none"
    /\ waiterState' = "waiting"
    /\ UNCHANGED <<cacheGen, cachePopulatedGen, cacheErrorPoisoned, flightActive, flightGen, cancellationHandled>>

CancelWaiter ==
    /\ waiterState = "waiting"
    /\ cancellationHandled' = TRUE
    /\ IF FIX_CANCELLABLE_WAITERS THEN
           waiterState' = "cancelled"
       ELSE
           waiterState' = "waiting"
    /\ UNCHANGED <<cacheGen, cachePopulatedGen, cacheErrorPoisoned, flightActive, flightGen>>

ClearCache ==
    /\ cacheGen < 3
    /\ cacheGen' = cacheGen + 1
    /\ cachePopulatedGen' = 0
    /\ cacheErrorPoisoned' = FALSE
    /\ UNCHANGED <<flightActive, flightGen, waiterState, cancellationHandled>>

CompleteSuccess ==
    /\ flightActive
    /\ flightActive' = FALSE
    /\ waiterState' = IF waiterState = "waiting" THEN "done" ELSE waiterState
    /\ IF ~FIX_GEN_GUARD \/ flightGen = cacheGen THEN
           cachePopulatedGen' = flightGen
       ELSE
           cachePopulatedGen' = cachePopulatedGen
    /\ UNCHANGED <<cacheGen, cacheErrorPoisoned, flightGen, cancellationHandled>>

CompleteTransientError ==
    /\ flightActive
    /\ flightActive' = FALSE
    /\ waiterState' = IF waiterState = "waiting" THEN "done" ELSE waiterState
    /\ IF FIX_NO_TRANSIENT_FALLBACK_CACHE THEN
           /\ cachePopulatedGen' = cachePopulatedGen
           /\ cacheErrorPoisoned' = FALSE
       ELSE
           /\ cachePopulatedGen' = IF ~FIX_GEN_GUARD \/ flightGen = cacheGen THEN flightGen ELSE cachePopulatedGen
           /\ cacheErrorPoisoned' = TRUE
    /\ UNCHANGED <<cacheGen, flightGen, cancellationHandled>>

Next ==
    \/ StartFlight
    \/ EnqueueWaiter
    \/ CancelWaiter
    \/ ClearCache
    \/ CompleteSuccess
    \/ CompleteTransientError

Spec == Init /\ [][Next]_vars

ObsoleteGenNeverCaches ==
    (cachePopulatedGen /= 0) => (cachePopulatedGen = cacheGen)

CancelledNeverBlocked ==
    waiterState = "waiting" => (flightActive /\ ~cancellationHandled)

TransientErrorNotCached == ~cacheErrorPoisoned
====
