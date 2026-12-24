---- MODULE CoachTurn ----
\* CoachService runs one turn at a time. Clearing the conversation, or a new model session, retires the turn in flight
\* by cancelling its task. The task may still be suspended, and finishes some time later.
EXTENDS Naturals

CONSTANTS CHECK_CANCELLED_REPLY, CHECK_CANCELLED_END

Turns == 1..3
NoTurn == 0

VARIABLES
    conversation,  \* counts how often the conversation started over
    current,       \* the turn the screen shows as being written
    started,       \* how many turns the user has sent
    running,       \* turns whose task has not finished
    cancelled,
    askedIn,       \* the conversation each turn belongs to
    misplaced      \* a reply landed in a conversation that never asked for it

vars == <<conversation, current, started, running, cancelled, askedIn, misplaced>>

TypeOK ==
    /\ conversation \in 1..3
    /\ current \in Turns \union {NoTurn}
    /\ started \in 0..3
    /\ running \subseteq Turns
    /\ cancelled \subseteq Turns
    /\ askedIn \in [Turns -> 1..3]
    /\ misplaced \in BOOLEAN

Init ==
    /\ conversation = 1
    /\ current = NoTurn
    /\ started = 0
    /\ running = {}
    /\ cancelled = {}
    /\ askedIn = [t \in Turns |-> 1]
    /\ misplaced = FALSE

Send ==
    /\ current = NoTurn
    /\ started < 3
    /\ started' = started + 1
    /\ current' = started + 1
    /\ running' = running \union {started + 1}
    /\ askedIn' = [askedIn EXCEPT ![started + 1] = conversation]
    /\ UNCHANGED <<conversation, cancelled, misplaced>>

StartOver ==
    /\ conversation < 3
    /\ conversation' = conversation + 1
    /\ cancelled' = IF current = NoTurn THEN cancelled ELSE cancelled \union {current}
    /\ current' = NoTurn
    /\ UNCHANGED <<started, running, askedIn, misplaced>>

\* The stream ended, or failed. Then the turn clears what the screen shows as being written.
Finish(t) ==
    /\ t \in running
    /\ running' = running \ {t}
    /\ misplaced' = (misplaced \/ (askedIn[t] /= conversation /\ ~(CHECK_CANCELLED_REPLY /\ t \in cancelled)))
    /\ current' = IF CHECK_CANCELLED_END /\ t \in cancelled THEN current ELSE NoTurn
    /\ UNCHANGED <<conversation, started, cancelled, askedIn>>

AllDone ==
    /\ running = {}
    /\ UNCHANGED vars

Next ==
    \/ AllDone
    \/ Send
    \/ StartOver
    \/ \E t \in Turns : Finish(t)

Spec == Init /\ [][Next]_vars

RepliesStayInTheirConversation == ~misplaced

\* A retired turn that finishes late must not end the one the user sent since.
TheLiveTurnStaysOnScreen == \A t \in running : (t \notin cancelled) => (current = t)
====
