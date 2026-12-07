---- MODULE TipJarPurchase ----
EXTENDS Naturals

CONSTANTS FIX_SETTLEMENT_GEN

VARIABLES
    loadState,
    purchaseState,
    marker,
    settlementGen,
    reconcileActive,
    reconcileCapturedGen,
    hasVerifiedUnfinished,
    everSettledSuccess,
    activePurchases,
    purchaseCount

vars == <<
    loadState, purchaseState, marker, settlementGen,
    reconcileActive, reconcileCapturedGen, hasVerifiedUnfinished,
    everSettledSuccess, activePurchases, purchaseCount
>>

TypeOK ==
    /\ loadState \in {"idle", "loading", "loaded"}
    /\ purchaseState \in {"idle", "purchasing", "pending", "success"}
    /\ marker \in {"none", "attempting", "pending"}
    /\ settlementGen \in 1..4
    /\ reconcileActive \in BOOLEAN
    /\ reconcileCapturedGen \in 1..4
    /\ hasVerifiedUnfinished \in BOOLEAN
    /\ everSettledSuccess \in BOOLEAN
    /\ activePurchases \in 0..2
    /\ purchaseCount \in 0..2

\* Start from persisted interrupted purchase attempt (.attempting) across relaunch
Init ==
    /\ loadState = "idle"
    /\ purchaseState = "purchasing"
    /\ marker = "attempting"
    /\ settlementGen = 1
    /\ reconcileActive = FALSE
    /\ reconcileCapturedGen = 1
    /\ hasVerifiedUnfinished \in BOOLEAN
    /\ everSettledSuccess = FALSE
    /\ activePurchases = 0
    /\ purchaseCount = 0

LoadProductComplete ==
    /\ loadState \in {"idle", "loading"}
    /\ loadState' = "loaded"
    /\ IF marker = "attempting" THEN
           /\ reconcileActive' = TRUE
           /\ reconcileCapturedGen' = settlementGen
       ELSE
           /\ reconcileActive' = reconcileActive
           /\ reconcileCapturedGen' = reconcileCapturedGen
    /\ UNCHANGED <<purchaseState, marker, settlementGen, hasVerifiedUnfinished, everSettledSuccess, activePurchases, purchaseCount>>

\* startTransactionListener receives .tipDelivered during load/reconciliation
SettleVerifiedTransaction ==
    /\ hasVerifiedUnfinished
    /\ marker' = "none"
    /\ purchaseState' = "success"
    /\ everSettledSuccess' = TRUE
    /\ hasVerifiedUnfinished' = FALSE
    /\ activePurchases' = 0
    /\ settlementGen' = IF settlementGen < 4 THEN settlementGen + 1 ELSE 1
    /\ UNCHANGED <<loadState, reconcileActive, reconcileCapturedGen, purchaseCount>>

\* reconcilePurchaseAttempt resumes after await driver.hasVerifiedUnfinishedTransaction
CommitReconcile ==
    /\ reconcileActive
    /\ reconcileActive' = FALSE
    /\ IF FIX_SETTLEMENT_GEN /\ (reconcileCapturedGen /= settlementGen \/ purchaseState = "success" \/ marker /= "attempting") THEN
           UNCHANGED <<loadState, purchaseState, marker, settlementGen, reconcileCapturedGen, hasVerifiedUnfinished, everSettledSuccess, activePurchases, purchaseCount>>
       ELSE
           IF hasVerifiedUnfinished THEN
               /\ marker' = "pending"
               /\ purchaseState' = "pending"
               /\ UNCHANGED <<loadState, settlementGen, reconcileCapturedGen, hasVerifiedUnfinished, everSettledSuccess, activePurchases, purchaseCount>>
           ELSE
               /\ marker' = "none"
               /\ purchaseState' = "idle"
               /\ UNCHANGED <<loadState, settlementGen, reconcileCapturedGen, hasVerifiedUnfinished, everSettledSuccess, activePurchases, purchaseCount>>

\* User taps purchase when loaded and no purchase is in flight
StartPurchase ==
    /\ loadState = "loaded"
    /\ marker = "none"
    /\ purchaseState \in {"idle", "success"}
    /\ purchaseCount < 2
    /\ marker' = "attempting"
    /\ purchaseState' = "purchasing"
    /\ hasVerifiedUnfinished' = TRUE
    /\ activePurchases' = activePurchases + 1
    /\ purchaseCount' = purchaseCount + 1
    /\ UNCHANGED <<loadState, settlementGen, reconcileActive, reconcileCapturedGen, everSettledSuccess>>

TerminalDone ==
    /\ purchaseCount = 2
    /\ ~reconcileActive
    /\ activePurchases = 0
    /\ UNCHANGED vars

Next ==
    \/ LoadProductComplete
    \/ SettleVerifiedTransaction
    \/ CommitReconcile
    \/ StartPurchase
    \/ TerminalDone

Spec == Init /\ [][Next]_vars

\* In-flight or settled state never loses success during reconciliation when not re-purchasing
ReconcileNeverClobbersSuccess ==
    (everSettledSuccess /\ activePurchases = 0) => (purchaseState = "success")

NoConcurrentPurchases == activePurchases <= 1
====
