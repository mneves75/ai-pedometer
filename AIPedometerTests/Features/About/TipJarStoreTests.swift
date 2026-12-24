import Foundation
import Testing

@testable import AIPedometer

actor FakeTipJarDriver: TipJarDriver {
    nonisolated let canMakePayments: Bool

    private var loadResults: [TipJarStore.TipJarProduct?] = []
    private var purchaseResult: Result<TipJarPurchaseOutcome, any Error> = .success(.unknown)
    private var continuation: AsyncStream<TipJarTransactionEvent>.Continuation?
    private(set) var loadCallCount = 0
    private(set) var purchaseCallCount = 0
    private(set) var finishCallCount = 0
    private(set) var finishedTransactionIDs: [String] = []
    private var listenerGeneration = 0
    private var shouldSuspendFinish = false
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var shouldSuspendFirstPurchase = false
    private var purchaseContinuation: CheckedContinuation<Void, Never>?
    private var verifiedUnfinishedProductIDs: Set<String> = []

    init(canMakePayments: Bool) {
        self.canMakePayments = canMakePayments
    }

    func enqueueLoadResults(_ results: [TipJarStore.TipJarProduct?]) {
        loadResults.append(contentsOf: results)
    }

    func setPurchaseResult(_ result: Result<TipJarPurchaseOutcome, any Error>) {
        purchaseResult = result
    }

    func setShouldSuspendFinish(_ shouldSuspend: Bool) {
        shouldSuspendFinish = shouldSuspend
    }

    func setShouldSuspendFirstPurchase(_ shouldSuspend: Bool) {
        shouldSuspendFirstPurchase = shouldSuspend
    }

    func loadProduct() async throws -> TipJarStore.TipJarProduct? {
        loadCallCount += 1
        guard !loadResults.isEmpty else { return nil }
        return loadResults.removeFirst()
    }

    func purchase() async throws -> TipJarPurchaseOutcome {
        purchaseCallCount += 1
        if shouldSuspendFirstPurchase, purchaseCallCount == 1 {
            await withCheckedContinuation { continuation in
                purchaseContinuation = continuation
            }
        }
        return try purchaseResult.get()
    }

    func resumePurchase() {
        purchaseContinuation?.resume()
        purchaseContinuation = nil
        shouldSuspendFirstPurchase = false
    }

    func setVerifiedUnfinishedProductIDs(_ productIDs: Set<String>) {
        verifiedUnfinishedProductIDs = productIDs
    }

    func hasVerifiedUnfinishedTransaction(productID: String) async -> Bool {
        verifiedUnfinishedProductIDs.contains(productID)
    }

    func finish(transactionID: String) async {
        finishCallCount += 1
        finishedTransactionIDs.append(transactionID)
        if shouldSuspendFinish {
            await withCheckedContinuation { continuation in
                finishContinuation = continuation
            }
        }
    }

    func resumeFinish() {
        finishContinuation?.resume()
        finishContinuation = nil
        shouldSuspendFinish = false
    }

    func transactionEvents() -> AsyncStream<TipJarTransactionEvent> {
        listenerGeneration += 1
        return AsyncStream { continuation in
            self.continuation = continuation
        }
    }

    func yield(_ event: TipJarTransactionEvent) {
        continuation?.yield(event)
    }

    func isTransactionListenerReady() -> Bool {
        continuation != nil
    }

    func transactionListenerGeneration() -> Int {
        listenerGeneration
    }
}

@MainActor
struct TipJarStoreTests {
    private static let verificationFailed = L10n.localized(
        "Purchase verification failed. Please try again.",
        comment: "Error when StoreKit verification fails"
    )

    @Test("loadProduct loads product when available")
    func loadProductLoadsProduct() async {
        let tip = TipJarFixture()

        let store = await tip.makeStore()

        #expect(store.loadState == .loaded(.init(id: AppConstants.TipJar.productID, displayPrice: "R$ 4,99")))
        #expect(store.canPurchase)
        #expect(await tip.driver.loadCallCount == 1)
    }

    @Test("loadProduct fails when payments are restricted")
    func loadProductFailsWhenPaymentsRestricted() async {
        let tip = TipJarFixture(canMakePayments: false)

        let store = await tip.makeStore()

        guard case .failed(let message) = store.loadState else {
            Issue.record("Expected loadState to be .failed")
            return
        }
        #expect(!message.isEmpty)
        #expect(!store.canPurchase)
        #expect(await tip.driver.loadCallCount == 0)
    }

    @Test("purchase is a no-op until the product is loaded")
    func purchaseSkipsDriverWithoutLoadedProduct() async {
        let tip = TipJarFixture()
        let store = tip.makeUnloadedStore()

        await store.purchase()

        #expect(store.purchaseState == .idle)
        #expect(!store.canPurchase)
        #expect(await tip.driver.purchaseCallCount == 0)
    }

    @Test("purchase succeeds after a verified transaction")
    func purchaseSucceeds() async {
        let tip = TipJarFixture()
        await tip.driver.setPurchaseResult(.success(.success(transactionID: "transaction-1")))
        let store = await tip.makeStore()

        await store.purchase()

        #expect(store.purchaseState == .success)
        #expect(store.canPurchase)
        #expect(await tip.driver.finishedTransactionIDs == ["transaction-1"])
    }

    @Test("pending purchase blocks duplicate purchase calls")
    func pendingPurchaseBlocksDuplicatePurchase() async {
        let tip = TipJarFixture()
        await tip.driver.setPurchaseResult(.success(.pending))
        let store = await tip.makeStore()

        await store.purchase()
        await store.purchase()

        #expect(store.purchaseState == .pending)
        #expect(!store.canPurchase)
        #expect(await tip.driver.purchaseCallCount == 1)
    }

    @Test("A purchase that ends without a charge leaves the button enabled", arguments: PurchaseWithoutCharge.allCases)
    fileprivate func purchaseWithoutChargeReleasesTheButton(outcome: PurchaseWithoutCharge) async {
        let tip = TipJarFixture()
        await tip.driver.setPurchaseResult(outcome.result)
        let store = await tip.makeStore()

        await store.purchase()

        #expect(store.purchaseState == outcome.expectedState)
        #expect(store.canPurchase)
        #expect(await tip.driver.finishCallCount == 0)
    }

    @Test("Failed verification says try again, allows it, and stays released after relaunch")
    func failedVerificationReleasesTheButton() async {
        let tip = TipJarFixture()
        await tip.driver.setPurchaseResult(.success(.failedVerification))
        let store = await tip.makeStore()

        await store.purchase()

        #expect(store.purchaseState == .failed(Self.verificationFailed))
        #expect(store.canPurchase)
        let relaunched = await tip.makeStore()
        #expect(relaunched.purchaseState == .idle)
        await relaunched.purchase()
        #expect(await tip.driver.purchaseCallCount == 2)
        // Never finished: StoreKit keeps the transaction, so trying again cannot lose it.
        #expect(await tip.driver.finishCallCount == 0)
    }

    @Test("Pending purchase stays blocked after relaunch until StoreKit delivers it")
    func pendingPurchasePersistsAcrossStoreRecreation() async throws {
        let tip = TipJarFixture()
        await tip.driver.setPurchaseResult(.success(.pending))
        await (await tip.makeStore()).purchase()
        // The keys installed apps read.
        #expect(tip.defaults.defaults.bool(forKey: "TipJarStore.pendingPurchase"))
        #expect(tip.defaults.defaults.string(forKey: "TipJarStore.pendingPurchasePhase") == "pending")

        let relaunched = await tip.makeStore()
        #expect(relaunched.purchaseState == .pending)
        #expect(!relaunched.canPurchase)
        await relaunched.purchase()
        #expect(await tip.driver.purchaseCallCount == 1)

        try await tip.deliver(.tipDelivered(transactionID: "approved-tip"))

        #expect(relaunched.purchaseState == .success)
        #expect(relaunched.canPurchase)
        #expect(await tip.driver.finishCallCount == 1)
        let resolved = await tip.makeStore()
        #expect(resolved.purchaseState == .idle)
    }

    @Test("A request nobody approves blocks the button for a day, not for good", arguments: [false, true])
    func unapprovedRequestExpires(storedByAnOlderVersion: Bool) async {
        let tip = TipJarFixture()
        await tip.driver.setPurchaseResult(.success(.pending))
        await (await tip.makeStore()).purchase()
        if storedByAnOlderVersion {
            tip.defaults.defaults.removeObject(forKey: "TipJarStore.pendingSince")
        }

        // A request stored without a date starts its day at the first launch of this version.
        #expect(await tip.makeStore().purchaseState == .pending)
        tip.now += 24 * 60 * 60
        #expect(await tip.makeStore().purchaseState == .pending)

        tip.now += 1
        #expect(await tip.makeStore().canPurchase)
        #expect(await tip.makeStore().purchaseState == .idle)
    }

    @Test("Markers written by installed apps are read", arguments: [
        (["TipJarStore.pendingPurchase": "bool"], TipJarStore.PurchaseState.pending),
        (["TipJarStore.pendingPurchase": "bool", "TipJarStore.verifiedSettlement": "tx"], .idle)
    ])
    func storedMarkers(keys: [String: String], expected: TipJarStore.PurchaseState) async {
        let tip = TipJarFixture()
        for (key, value) in keys {
            if value == "bool" {
                tip.defaults.defaults.set(true, forKey: key)
            } else {
                tip.defaults.defaults.set(value, forKey: key)
            }
        }

        let store = tip.makeUnloadedStore()

        #expect(store.purchaseState == expected)
    }

    @Test("Interrupted attempt is cleared after relaunch, or promoted when StoreKit holds the transaction", arguments: [false, true])
    func interruptedPurchaseAttempt(storeKitHoldsTransaction: Bool) async throws {
        let tip = TipJarFixture()
        await tip.driver.setShouldSuspendFirstPurchase(true)
        await tip.driver.setPurchaseResult(.success(.cancelled))
        let interrupted = await tip.makeStore()
        let purchase = Task { await interrupted.purchase() }
        try await waitUntil("Interrupted Tip Jar purchase did not start") {
            await tip.driver.purchaseCallCount == 1
        }
        if storeKitHoldsTransaction {
            await tip.driver.setVerifiedUnfinishedProductIDs([AppConstants.TipJar.productID])
        }

        let relaunched = await tip.makeStore()

        #expect(relaunched.purchaseState == (storeKitHoldsTransaction ? .pending : .idle))
        #expect(relaunched.canPurchase == !storeKitHoldsTransaction)
        await tip.driver.resumePurchase()
        await purchase.value
    }

    @Test("Delivery with no purchase waiting is finished without surfacing success")
    func transactionDeliveryDoesNotSurfaceSuccessWhenIdle() async throws {
        let tip = TipJarFixture()
        let store = await tip.makeStore()

        try await tip.deliver(.tipDelivered(transactionID: "999"))

        #expect(store.purchaseState == .idle)
        #expect(store.canPurchase)
        #expect(await tip.driver.finishCallCount == 1)
    }

    @Test("verified handoff clears a persisted pending marker before StoreKit finish")
    func verifiedHandoffCannotStrandPendingPurchase() async throws {
        let tip = TipJarFixture()
        await tip.driver.setPurchaseResult(.success(.success(transactionID: "verified-tip")))
        await tip.driver.setShouldSuspendFinish(true)
        let store = await tip.makeStore()

        let purchase = Task { await store.purchase() }
        try await waitUntil("Tip Jar finish did not start") {
            await tip.driver.finishCallCount == 1
        }
        let relaunched = await tip.makeStore()
        #expect(relaunched.purchaseState == .idle)
        #expect(relaunched.canPurchase)

        await tip.driver.resumeFinish()
        await purchase.value
        #expect(store.purchaseState == .success)
    }

    @Test("A pending purchase that resolves unverified releases the button; another product's does not")
    func unverifiedResolutionOfPendingPurchase() async throws {
        let tip = TipJarFixture()
        await tip.driver.setPurchaseResult(.success(.pending))
        let store = await tip.makeStore()
        await store.purchase()

        try await tip.deliver(.verificationFailed(productID: "com.example.unrelated"))
        #expect(store.purchaseState == .pending)
        #expect(!store.canPurchase)

        try await tip.deliver(.verificationFailed(productID: AppConstants.TipJar.productID))
        #expect(store.purchaseState == .failed(Self.verificationFailed))
        #expect(store.canPurchase)
        let relaunched = await tip.makeStore()
        #expect(relaunched.purchaseState == .idle)
    }

    @Test("An unverified update during a purchase call does not unblock a second one")
    func unverifiedUpdateDuringPurchaseKeepsTheButtonBlocked() async throws {
        let tip = TipJarFixture()
        await tip.driver.setShouldSuspendFirstPurchase(true)
        await tip.driver.setPurchaseResult(.success(.cancelled))
        let store = await tip.makeStore()
        let purchase = Task { await store.purchase() }
        try await waitUntil("Tip Jar purchase did not start") {
            await tip.driver.purchaseCallCount == 1
        }

        try await tip.deliver(.verificationFailed(productID: AppConstants.TipJar.productID))

        #expect(store.purchaseState == .purchasing)
        #expect(!store.canPurchase)
        await tip.driver.resumePurchase()
        await purchase.value
        #expect(store.purchaseState == .cancelled)
    }
}

private enum PurchaseWithoutCharge: CaseIterable {
    case cancelled, unknown, productUnavailable, clientError

    var result: Result<TipJarPurchaseOutcome, any Error> {
        switch self {
        case .cancelled: .success(.cancelled)
        case .unknown: .success(.unknown)
        case .productUnavailable: .failure(TipJarDriverError.productUnavailable)
        case .clientError: .failure(CocoaError(.fileReadUnknown))
        }
    }

    var expectedState: TipJarStore.PurchaseState {
        switch self {
        case .cancelled:
            .cancelled
        case .unknown:
            .failed(L10n.localized("Please try again later.", comment: "Generic retry message"))
        case .productUnavailable:
            .failed(L10n.localized("Product not available. Please try again later.", comment: "Error when product is not found"))
        case .clientError:
            // An arbitrary client error is hidden behind a generic message.
            .failed(L10n.localized("Unable to complete purchase. Please try again.", comment: "Tip jar purchase failed message"))
        }
    }
}

/// One driver and one defaults suite, shared by every store a test builds.
@MainActor
private final class TipJarFixture {
    let driver: FakeTipJarDriver
    let defaults = TestUserDefaults()
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var storeCount = 0
    private var handled: [TipJarTransactionEvent] = []

    init(canMakePayments: Bool = true) {
        driver = FakeTipJarDriver(canMakePayments: canMakePayments)
    }

    isolated deinit {
        defaults.reset()
    }

    func makeUnloadedStore() -> TipJarStore {
        storeCount += 1
        return TipJarStore(
            driver: driver,
            maxRetryAttempts: 1,
            initialRetryDelay: .nanoseconds(1),
            pendingPurchaseDefaults: defaults.defaults,
            now: { [unowned self] in now },
            onTransactionEventHandled: { [weak self] in self?.handled.append($0) }
        )
    }

    func makeStore() async -> TipJarStore {
        await driver.enqueueLoadResults([
            TipJarStore.TipJarProduct(id: AppConstants.TipJar.productID, displayPrice: "R$ 4,99")
        ])
        let store = makeUnloadedStore()
        await store.loadProduct()
        return store
    }

    /// Delivers to the newest store's listener and waits until it has handled the event.
    func deliver(_ event: TipJarTransactionEvent) async throws {
        try await waitUntil("Tip Jar transaction listener did not start") {
            await driver.transactionListenerGeneration() == storeCount
        }
        let before = handled.count
        await driver.yield(event)
        try await waitUntil("Tip Jar event was not handled") {
            handled.count > before
        }
    }
}

private struct TipJarStoreTestTimeout: Error {
    let message: String
}

@MainActor
private func waitUntil(
    _ timeoutMessage: String,
    timeout: Duration = .seconds(5),
    condition: @MainActor () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)

    while !(await condition()) {
        guard clock.now < deadline else {
            throw TipJarStoreTestTimeout(message: timeoutMessage)
        }
        await Task.yield()
    }
}
