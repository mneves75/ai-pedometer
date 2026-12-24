---- MODULE TipJarPurchase ----
EXTENDS Naturals

CONSTANTS FIX_SETTLEMENT_GEN, FIX_INFLIGHT_UNVERIFIED, PENDING_EXPIRES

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

\* purchase() returns without a verified transaction: Ask to Buy stays blocked, failed verification
\* releases the button (the transaction stays unfinished in StoreKit and is not modelled further).
PurchaseReturnsPending ==
    /\ purchaseState = "purchasing"
    /\ activePurchases > 0
    /\ marker' = "pending"
    /\ purchaseState' = "pending"
    /\ activePurchases' = activePurchases - 1
    /\ UNCHANGED <<loadState, settlementGen, reconcileActive, reconcileCapturedGen, hasVerifiedUnfinished, everSettledSuccess, purchaseCount>>

PurchaseReturnsUnverified ==
    /\ purchaseState = "purchasing"
    /\ activePurchases > 0
    /\ marker' = "none"
    /\ purchaseState' = "idle"
    /\ hasVerifiedUnfinished' = FALSE
    /\ activePurchases' = activePurchases - 1
    /\ UNCHANGED <<loadState, settlementGen, reconcileActive, reconcileCapturedGen, everSettledSuccess, purchaseCount>>

\* The transaction listener reports an unverified transaction. It resolves a pending purchase only:
\* a purchase() call in flight reports its own outcome.
UnverifiedUpdate ==
    /\ \/ purchaseState = "pending"
       \/ ~FIX_INFLIGHT_UNVERIFIED /\ purchaseState = "purchasing"
    /\ marker' = "none"
    /\ purchaseState' = "idle"
    /\ UNCHANGED <<loadState, settlementGen, reconcileActive, reconcileCapturedGen, hasVerifiedUnfinished, everSettledSuccess, activePurchases, purchaseCount>>

\* A parent declines, or nobody approves within a day. StoreKit reports neither.
RequestLapses ==
    /\ purchaseState = "pending"
    /\ hasVerifiedUnfinished' = FALSE
    /\ UNCHANGED <<loadState, purchaseState, marker, settlementGen, reconcileActive, reconcileCapturedGen, everSettledSuccess, activePurchases, purchaseCount>>

\* The store gives up on a request after a day, when Apple has dropped it.
ExpirePending ==
    /\ PENDING_EXPIRES
    /\ purchaseState = "pending"
    /\ ~hasVerifiedUnfinished
    /\ marker' = "none"
    /\ purchaseState' = "idle"
    /\ UNCHANGED <<loadState, settlementGen, reconcileActive, reconcileCapturedGen, hasVerifiedUnfinished, everSettledSuccess, activePurchases, purchaseCount>>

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
    \/ PurchaseReturnsPending
    \/ PurchaseReturnsUnverified
    \/ UnverifiedUpdate
    \/ RequestLapses
    \/ ExpirePending
    \/ TerminalDone

Spec == Init /\ [][Next]_vars

\* A success settled during reconciliation survives it, until a new purchase starts
ReconcileNeverClobbersSuccess ==
    (everSettledSuccess /\ purchaseCount = 0) => (purchaseState = "success")

\* The persisted marker is derived from the purchase state, so button and storage cannot disagree
MarkerMatchesState ==
    /\ (marker = "attempting") <=> (purchaseState = "purchasing")
    /\ (marker = "pending") <=> (purchaseState = "pending")

NoConcurrentPurchases == activePurchases <= 1

PendingHasAWayOut ==
    (purchaseState = "pending" /\ ~hasVerifiedUnfinished) => ENABLED ExpirePending
====
