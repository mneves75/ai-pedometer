---- MODULE SmartReminderRecovery ----
EXTENDS Naturals

CONSTANTS PERM_READ_PURE, RECHECK_AI

\* SmartNotificationService owns automatic resumption separately from the
\* three bounded SettingsView generations. It checks availability on return.
AutomaticResume == 4

VARIABLES
    enabled,
    suspended,
    userCleared,
    aiAvailable,
    notifAuth,
    scheduled,
    gen,
    inFlightGen

vars == <<
    enabled, suspended, userCleared,
    aiAvailable, notifAuth, scheduled, gen, inFlightGen
>>

TypeOK ==
    /\ enabled \in BOOLEAN
    /\ suspended \in BOOLEAN
    /\ userCleared \in BOOLEAN
    /\ aiAvailable \in BOOLEAN
    /\ notifAuth \in {"notDetermined", "denied", "authorized"}
    /\ scheduled \in BOOLEAN
    /\ gen \in 1..3
    /\ inFlightGen \in 0..AutomaticResume

Init ==
    /\ enabled = TRUE
    /\ suspended = FALSE
    /\ userCleared = FALSE
    /\ aiAvailable = TRUE
    /\ notifAuth = "authorized"
    /\ scheduled = TRUE
    /\ gen = 1
    /\ inFlightGen = 0

\* User explicitly toggles smart reminders off
UserDisable ==
    /\ enabled
    /\ enabled' = FALSE
    /\ suspended' = FALSE
    /\ userCleared' = TRUE
    /\ scheduled' = FALSE
    /\ gen' = IF gen < 3 THEN gen + 1 ELSE 1
    /\ UNCHANGED <<aiAvailable, notifAuth, inFlightGen>>

\* User explicitly toggles smart reminders on (only offered when AI is available)
UserEnable ==
    /\ ~enabled
    /\ aiAvailable
    /\ enabled' = TRUE
    /\ suspended' = FALSE
    /\ userCleared' = FALSE
    /\ gen' = IF gen < 3 THEN gen + 1 ELSE 1
    /\ inFlightGen' = gen'
    /\ UNCHANGED <<aiAvailable, notifAuth, scheduled>>

\* AI becomes unavailable while enabled: suspends reminder without erasing preference
AIBecomesUnavailable ==
    /\ aiAvailable
    /\ aiAvailable' = FALSE
    /\ suspended' = IF enabled THEN TRUE ELSE suspended
    /\ scheduled' = FALSE
    /\ gen' = IF gen < 3 THEN gen + 1 ELSE 1
    /\ UNCHANGED <<enabled, userCleared, notifAuth, inFlightGen>>

\* AI recovers: starts resume if suspended & enabled
AIBecomesAvailable ==
    /\ ~aiAvailable
    /\ aiAvailable' = TRUE
    /\ IF enabled /\ suspended THEN
           /\ gen' = IF gen < 3 THEN gen + 1 ELSE 1
           /\ inFlightGen' = AutomaticResume
       ELSE
           /\ gen' = gen
           /\ inFlightGen' = inFlightGen
    /\ UNCHANGED <<enabled, suspended, userCleared, notifAuth, scheduled>>

\* Notification permission status read/changes (must NOT erase saved preference!)
RefreshPermissionStatus ==
    /\ \E nextAuth \in {"notDetermined", "denied", "authorized"} :
         /\ notifAuth' = nextAuth
         /\ IF ~PERM_READ_PURE /\ nextAuth = "denied" THEN
                /\ enabled' = FALSE
                /\ suspended' = FALSE
                /\ scheduled' = FALSE
            ELSE
                /\ enabled' = enabled
                /\ suspended' = suspended
                /\ scheduled' = IF nextAuth /= "authorized" THEN FALSE ELSE scheduled
    /\ UNCHANGED <<userCleared, aiAvailable, gen, inFlightGen>>

\* Current owner finishes scheduling
FinishSchedule ==
    /\ inFlightGen > 0
    /\ inFlightGen' = 0
    /\ IF enabled /\ notifAuth = "authorized" /\
           (IF inFlightGen = AutomaticResume THEN (~RECHECK_AI \/ aiAvailable)
            ELSE inFlightGen = gen /\ aiAvailable) THEN
           /\ scheduled' = TRUE
           /\ suspended' = FALSE
       ELSE IF inFlightGen = gen THEN
           /\ scheduled' = FALSE
           /\ suspended' = suspended
       ELSE
           /\ scheduled' = scheduled
           /\ suspended' = suspended
    /\ UNCHANGED <<enabled, userCleared, aiAvailable, notifAuth, gen>>

Next ==
    \/ UserDisable
    \/ UserEnable
    \/ AIBecomesUnavailable
    \/ AIBecomesAvailable
    \/ RefreshPermissionStatus
    \/ FinishSchedule

Spec == Init /\ [][Next]_vars

SavedPreferenceNeverClearedWithoutUser ==
    (~userCleared) => enabled

SuspendedPreservedWhileAIUnavailable ==
    (~aiAvailable /\ enabled /\ ~userCleared) => suspended

ScheduledImpliesEligible ==
    (inFlightGen = 0 /\ scheduled) => (enabled /\ aiAvailable /\ notifAuth = "authorized")
====
