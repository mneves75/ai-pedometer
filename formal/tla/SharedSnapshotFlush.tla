---- MODULE SharedSnapshotFlush ----
EXTENDS Naturals

CONSTANTS CHECK_TIMER, REPLACE_PENDING
VARIABLES latest, persisted, pending, owner, timers, earlyWrite
vars == <<latest, persisted, pending, owner, timers, earlyWrite>>

\* Use update numbers for snapshot identity. A timer's token is the first
\* update in its burst, even when newer snapshots replace the pending value.
MaxUpdate == 4
TypeOK ==
    /\ latest \in 0..MaxUpdate
    /\ persisted \in 0..MaxUpdate
    /\ pending \in 0..MaxUpdate
    /\ owner \in 0..MaxUpdate
    /\ timers \subseteq 1..MaxUpdate
    /\ earlyWrite \in BOOLEAN

Init ==
    /\ latest = 0 /\ persisted = 0 /\ pending = 0
    /\ owner = 0 /\ timers = {} /\ earlyWrite = FALSE

Coalesce ==
    /\ latest < MaxUpdate
    /\ latest' = latest + 1
    /\ pending' = IF REPLACE_PENDING \/ pending = 0 THEN latest' ELSE pending
    /\ owner' = IF owner = 0 THEN latest' ELSE owner
    /\ timers' = timers \cup {owner'}
    /\ UNCHANGED <<persisted, earlyWrite>>

\* A milestone bypasses the timer. Its pre-existing closure can still run.
Immediate ==
    /\ latest < MaxUpdate
    /\ latest' = latest + 1
    /\ persisted' = latest'
    /\ pending' = 0 /\ owner' = 0
    /\ UNCHANGED <<timers, earlyWrite>>

Flush ==
    /\ pending /= 0
    /\ persisted' = pending
    /\ pending' = 0 /\ owner' = 0
    /\ UNCHANGED <<latest, timers, earlyWrite>>

Fire(t) ==
    /\ timers' = timers \ {t}
    /\ IF owner /= 0 /\ (~CHECK_TIMER \/ t = owner) THEN
           /\ persisted' = pending
           /\ earlyWrite' = (t /= owner)
           /\ pending' = 0 /\ owner' = 0
       ELSE UNCHANGED <<persisted, pending, owner, earlyWrite>>
    /\ UNCHANGED latest

Next == Coalesce \/ Immediate \/ Flush \/ (\E t \in timers : Fire(t))
        \/ (latest = MaxUpdate /\ timers = {} /\ UNCHANGED vars)
Spec == Init /\ [][Next]_vars

LatestRetained == IF pending = 0 THEN persisted = latest ELSE pending = latest
FlushScheduled == pending /= 0 => owner \in timers
OnlyCurrentTimerWrites == ~earlyWrite
====
