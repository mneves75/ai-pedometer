---- MODULE ForegroundRefresh ----
EXTENDS Naturals

CONSTANTS REMEMBER_BACKGROUND, CHECK_SCENE
VARIABLES phase, scene, ready, handled, needsFull, owner, committed

vars == <<phase, scene, ready, handled, needsFull, owner, committed>>
MaxScene == 5
None == 0
Shortcut == MaxScene + 1
Phases == {"active", "inactive", "background"}
TypeOK ==
    /\ phase \in Phases
    /\ scene \in 1..MaxScene
    /\ ready \in BOOLEAN
    /\ handled \in BOOLEAN
    /\ needsFull \in BOOLEAN
    /\ owner \in 0..MaxScene
    /\ committed \in 0..Shortcut

\* AppLaunchWiring sets skipDataRefreshOnInitialActive. Startup may already
\* have done the work for the first active scene, but never for a return.
\* In AppLifecycleCoordinator, handled = FALSE is nextActiveWork = .coveredByStartup
\* and handled = TRUE is .fullRefresh.
Init ==
    /\ phase = "active" /\ scene = 1
    /\ ready = FALSE /\ handled = FALSE /\ needsFull = FALSE
    /\ owner = 0 /\ committed = None

ChangePhase ==
    /\ scene < MaxScene
    /\ phase' \in Phases \ {phase}
    /\ scene' = scene + 1
    /\ handled' = (handled \/ (REMEMBER_BACKGROUND /\ phase' = "background"))
    /\ needsFull' = (needsFull \/ phase' = "background")
    /\ committed' = None
    /\ UNCHANGED <<ready, owner>>

CompleteStartup ==
    /\ ~ready
    /\ ready' = TRUE
    /\ handled' = (handled \/ phase /= "active")
    /\ needsFull' = (needsFull \/ phase /= "active")
    /\ UNCHANGED <<phase, scene, owner, committed>>

\* Duplicate calls join an owner. Only the full path has suspension points.
BeginActive ==
    /\ ready /\ phase = "active" /\ owner = 0 /\ committed = None
    /\ handled' = TRUE
    /\ owner' = IF handled THEN scene ELSE 0
    /\ committed' = IF handled THEN None ELSE Shortcut
    /\ UNCHANGED <<phase, scene, ready, needsFull>>

ResumeActive ==
    /\ owner /= 0
    /\ owner' = 0
    /\ committed' = IF CHECK_SCENE /\ owner /= scene THEN None ELSE owner
    /\ UNCHANGED <<phase, scene, ready, handled, needsFull>>

Next == ChangePhase \/ CompleteStartup \/ BeginActive \/ ResumeActive
        \/ (scene = MaxScene /\ ready /\ owner = 0 /\ (phase /= "active" \/ committed /= None) /\ UNCHANGED vars)
Spec == Init /\ [][Next]_vars

NoStaleCommit == committed \in {None, Shortcut, scene}
NoShortcutOnReturn == needsFull => committed /= Shortcut
====
