---- MODULE SingleFlight ----
\* SingleFlightCache keeps one answer to one question. The Dashboard and History cards ask it again on every visit.
EXTENDS Naturals, FiniteSets

CONSTANTS CHECK_OWNER, CANCEL_SUPERSEDED, DROP_FAILURES

Questions == {"morning", "evening"}
Flights == 1..3
NoFlight == 0

VARIABLES
    latest,        \* the question asked last
    kept,          \* what the cache holds: nothing, work under way, an answer or a failure
    keptQuestion,
    owner,         \* the flight the cache waits for
    flying,
    flightQuestion,
    cancelled

vars == <<latest, kept, keptQuestion, owner, flying, flightQuestion, cancelled>>

TypeOK ==
    /\ latest \in Questions
    /\ kept \in {"nothing", "work", "answer", "failure"}
    /\ keptQuestion \in Questions
    /\ owner \in Flights \union {NoFlight}
    /\ flying \subseteq Flights
    /\ flightQuestion \in [Flights -> Questions]
    /\ cancelled \subseteq Flights

Init ==
    /\ latest \in Questions
    /\ kept = "nothing"
    /\ keptQuestion = latest
    /\ owner = NoFlight
    /\ flying = {}
    /\ flightQuestion = [f \in Flights |-> latest]
    /\ cancelled = {}

\* Someone with the question already being worked on, or already answered, starts nothing.
AskAgain ==
    /\ kept \in {"work", "answer"}
    /\ UNCHANGED vars

\* A new question, or a request for another answer to the same one.
AskNew(q, f) ==
    /\ ~(kept = "work" /\ keptQuestion = q)
    /\ f \notin flying
    /\ latest' = q
    /\ kept' = "work"
    /\ keptQuestion' = q
    /\ owner' = f
    /\ flying' = flying \union {f}
    /\ flightQuestion' = [flightQuestion EXCEPT ![f] = q]
    /\ cancelled' = IF CANCEL_SUPERSEDED /\ kept = "work"
                    THEN (cancelled \union {owner}) \ {f}
                    ELSE cancelled \ {f}

\* A cancelled flight also ends here, usually without an answer.
Land(f, outcome) ==
    /\ f \in flying
    /\ flying' = flying \ {f}
    /\ IF CHECK_OWNER /\ (kept /= "work" \/ owner /= f) THEN
           UNCHANGED <<kept, keptQuestion, owner>>
       ELSE
           /\ kept' = IF outcome = "failure" /\ DROP_FAILURES THEN "nothing" ELSE outcome
           /\ keptQuestion' = flightQuestion[f]
           /\ owner' = NoFlight
    /\ UNCHANGED <<latest, flightQuestion, cancelled>>

Next ==
    \/ AskAgain
    \/ \E q \in Questions, f \in Flights : AskNew(q, f)
    \/ \E f \in Flights, outcome \in {"answer", "failure"} : Land(f, outcome)

Spec == Init /\ [][Next]_vars

\* A late answer to an old question never takes the place of the new one.
LatestQuestionWins == kept /= "nothing" => keptQuestion = latest

OneLiveFlight == Cardinality(flying \ cancelled) <= 1

FailuresAreNotKept == kept /= "failure"
====
