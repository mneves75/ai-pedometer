---- MODULE SyncReadOwnership ----
EXTENDS Naturals

CONSTANTS CHECK_SETTING, CHECK_GENERATION
VARIABLES enabled, generation, externalChange, source, captured, outcome
vars == <<enabled, generation, externalChange, source, captured, outcome>>

\* Observe one suspended read. A Motion fallback may start under either setting.
Sources == {"today", "weekly", "streak", "motion"}
TypeOK ==
    /\ enabled \in BOOLEAN
    /\ generation \in 0..2
    /\ externalChange \in BOOLEAN
    /\ source \in Sources
    /\ captured \in BOOLEAN
    /\ outcome \in {"reading", "published", "discarded"}

Init ==
    /\ enabled \in BOOLEAN
    /\ source \in Sources
    /\ (enabled \/ source = "motion")
    /\ captured = enabled
    /\ generation = 0
    /\ externalChange = FALSE
    /\ outcome = "reading"

\* SettingsView changes the preference and advances all generations in one actor turn.
Toggle ==
    /\ outcome = "reading" /\ ~externalChange /\ generation < 2
    /\ enabled' = ~enabled
    /\ generation' = generation + 1
    /\ UNCHANGED <<externalChange, source, captured, outcome>>

\* A direct UserDefaults change can bypass the binding. Model one such write.
DirectWrite ==
    /\ outcome = "reading" /\ ~externalChange
    /\ enabled' = ~enabled
    /\ externalChange' = TRUE
    /\ UNCHANGED <<generation, source, captured, outcome>>

Resume ==
    /\ outcome = "reading"
    /\ outcome' = IF (CHECK_SETTING /\ enabled /= captured)
                      \/ (CHECK_GENERATION /\ generation /= 0)
                  THEN "discarded" ELSE "published"
    /\ UNCHANGED <<enabled, generation, externalChange, source, captured>>

Next == Toggle \/ DirectWrite \/ Resume \/ (outcome /= "reading" /\ UNCHANGED vars)
Spec == Init /\ [][Next]_vars

NoPublicationAfterToggle == outcome = "published" => (~externalChange /\ generation = 0)
ValidReadSurvives == outcome = "discarded" => (externalChange \/ generation > 0)
====
