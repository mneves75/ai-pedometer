import Foundation
import Observation
import StoreKit

@MainActor
@Observable
final class TipJarStore {
    /// A purchase StoreKit may still charge or deliver. Persisted, so it also blocks after a relaunch.
    private enum PurchasePhase: String {
        case attempting
        case pending
    }

    struct TipJarProduct: Equatable, Sendable {
        let id: String
        let displayPrice: String
    }

    enum LoadState: Equatable {
        case idle
        case loading
        case loaded(TipJarProduct)
        case failed(String)
    }

    enum PurchaseState: Equatable {
        case idle
        case purchasing
        case success
        case pending
        case cancelled
        case failed(String)
    }

    private(set) var loadState: LoadState = .idle
    private(set) var purchaseState: PurchaseState = .idle {
        didSet { persistPhase() }
    }

    /// `nil` means a new purchase is safe. Derived, so the button and the stored keys cannot disagree.
    private var phase: PurchasePhase? {
        switch purchaseState {
        case .purchasing: .attempting
        case .pending: .pending
        case .idle, .success, .cancelled, .failed: nil
        }
    }

    private let driver: any TipJarDriver
    private var transactionTask: Task<Void, Never>?
    private let maxRetryAttempts: Int
    private let initialRetryDelay: Duration
    private let pendingPurchaseDefaults: UserDefaults
    private let now: () -> Date
    private let onTransactionEventHandled: @MainActor @Sendable (TipJarTransactionEvent) -> Void
    private var settlementGeneration: UInt64 = 0
    // The next three feed the formal trace only.
    private var reconcileActive = false
    private var reconcileCapturedGeneration: UInt64 = 0
    private var everSettledSuccess = false
    @ObservationIgnored var formalTraceObserver: (@MainActor @Sendable (FormalTraceObservation) -> Void)?

    private static let pendingPurchaseKey = "TipJarStore.pendingPurchase"
    private static let pendingPurchasePhaseKey = "TipJarStore.pendingPurchasePhase"
    private static let pendingSinceKey = "TipJarStore.pendingSince"
    private static let verifiedSettlementKey = "TipJarStore.verifiedSettlement"

    /// Apple drops an Ask to Buy request nobody approves within a day (https://support.apple.com/105055). StoreKit
    /// reports neither that nor a parent saying no.
    private static let longestWait: TimeInterval = 24 * 60 * 60

    private static var verificationFailureMessage: String {
        L10n.localized(
            "Purchase verification failed. Please try again.",
            comment: "Error when StoreKit verification fails"
        )
    }

    init(
        driver: any TipJarDriver = StoreKitTipJarDriver(
            productID: AppConstants.TipJar.productID,
            logger: Loggers.app
        ),
        maxRetryAttempts: Int = 3,
        initialRetryDelay: Duration = .milliseconds(500),
        pendingPurchaseDefaults: UserDefaults = .standard,
        now: @escaping () -> Date = { .now },
        onTransactionEventHandled: @escaping @MainActor @Sendable (TipJarTransactionEvent) -> Void = { _ in }
    ) {
        self.driver = driver
        self.maxRetryAttempts = maxRetryAttempts
        self.initialRetryDelay = initialRetryDelay
        self.pendingPurchaseDefaults = pendingPurchaseDefaults
        self.now = now
        self.onTransactionEventHandled = onTransactionEventHandled
        switch Self.storedPhase(in: pendingPurchaseDefaults) {
        case .attempting: purchaseState = .purchasing
        case .pending: purchaseState = .pending
        case nil: break
        }
        startTransactionListener()
    }

    // `isolated deinit` hops to the main actor if the last reference drops elsewhere;
    // `MainActor.assumeIsolated` would trap in that case.
    isolated deinit {
        transactionTask?.cancel()
    }

    var product: TipJarProduct? {
        if case .loaded(let product) = loadState {
            return product
        }
        return nil
    }

    var displayPrice: String? {
        product?.displayPrice
    }

    var isPurchasing: Bool {
        purchaseState == .purchasing
    }

    var canPurchase: Bool {
        product != nil && phase == nil && driver.canMakePayments
    }

    func loadProduct() async {
        releaseExpiredRequest()
        if case .loading = loadState {
            return
        }
        if case .loaded = loadState {
            return
        }

        loadState = .loading

        guard driver.canMakePayments else {
            loadState = .failed(
                L10n.localized(
                    "In-app purchases are not allowed on this device.",
                    comment: "Tip jar message when in-app purchases are restricted"
                )
            )
            Loggers.app.warning("tip_jar.payments_restricted")
            return
        }

        do {
            let product = try await loadProductWithRetry()
            if Task.isCancelled {
                loadState = .idle
                return
            }
            guard let product else {
                let message: String
                #if DEBUG
                message = L10n.localized(
                    "Product unavailable. Launch from Xcode (⌘R) to activate StoreKit test configuration.",
                    comment: "Debug tip jar message explaining StoreKit configuration activation requirement"
                )
                #else
                message = L10n.localized(
                    "Product not available. Please try again later.",
                    comment: "Tip jar product unavailable"
                )
                #endif
                loadState = .failed(message)
                Loggers.app.warning("tip_jar.product_unavailable", metadata: [
                    "attempts": "\(maxRetryAttempts)"
                ])
                return
            }
            loadState = .loaded(product)
            await reconcilePurchaseAttempt()
        } catch is CancellationError {
            loadState = .idle
        } catch {
            let message = L10n.localized(
                "Unable to load price. Please try again.",
                comment: "Tip jar product load failure message"
            )
            loadState = .failed(message)
            Loggers.app.error("tip_jar.product_load_failed", metadata: ["error": error.localizedDescription])
        }
    }

    func reloadProduct() async {
        loadState = .idle
        await loadProduct()
    }

    /// Loads product with exponential backoff retry (0.5s → 1s → 2s).
    /// Returns nil if all attempts return empty products.
    private func loadProductWithRetry() async throws -> TipJarProduct? {
        var delay = initialRetryDelay

        for attempt in 1...maxRetryAttempts {
            let product = try await driver.loadProduct()
            if let product {
                if attempt > 1 {
                    Loggers.app.info("tip_jar.loaded_after_retry", metadata: [
                        "attempt": "\(attempt)"
                    ])
                }
                return product
            }

            guard attempt < maxRetryAttempts else { break }

            Loggers.app.info("tip_jar.retry", metadata: [
                "attempt": "\(attempt)",
                "next_delay_ms": "\(Int(delay / .milliseconds(1)))"
            ])

            try await Task.sleep(for: delay)
            delay *= 2
        }

        return nil
    }

    func purchase() async {
        guard product != nil, phase == nil else { return }

        purchaseState = .purchasing

        do {
            switch try await driver.purchase() {
            case .success(let transactionID):
                await settleVerifiedTransaction(transactionID, surfaceSuccess: true)
                Loggers.app.info("tip_jar.purchase_success", metadata: [
                    "product_id": AppConstants.TipJar.productID
                ])
            case .pending:
                purchaseState = .pending
                Loggers.app.info("tip_jar.purchase_pending")
            case .cancelled:
                purchaseState = .cancelled
            case .failedVerification:
                // The transaction stays unfinished, so StoreKit keeps it: trying again is safe.
                purchaseState = .failed(Self.verificationFailureMessage)
            case .unknown:
                purchaseState = .failed(L10n.localized("Please try again later.", comment: "Generic retry message"))
            }
        } catch {
            let message = error is TipJarDriverError
                ? error.localizedDescription
                : L10n.localized(
                    "Unable to complete purchase. Please try again.",
                    comment: "Tip jar purchase failed message"
                )
            purchaseState = .failed(message)
            Loggers.app.error("tip_jar.purchase_failed", metadata: ["error": error.localizedDescription])
        }
    }

    private func startTransactionListener() {
        transactionTask?.cancel()
        transactionTask = Task { [weak self] in
            guard let self else { return }
            let events = await self.driver.transactionEvents()
            for await event in events {
                switch event {
                case .tipDelivered(let transactionID):
                    let shouldSurfaceSuccess = self.phase != nil
                    await self.settleVerifiedTransaction(
                        transactionID,
                        surfaceSuccess: shouldSurfaceSuccess
                    )
                    if shouldSurfaceSuccess {
                        Loggers.app.info("tip_jar.purchase_completed_via_update", metadata: [
                            "product_id": AppConstants.TipJar.productID
                        ])
                    }
                case .verificationFailed(let productID):
                    // Only a purchase that was waiting resolves here. A `purchase()` call in flight
                    // reports its own outcome, and unblocking under it would allow a second one.
                    if productID == AppConstants.TipJar.productID, self.purchaseState == .pending {
                        self.purchaseState = .failed(Self.verificationFailureMessage)
                    }
                }
                self.onTransactionEventHandled(event)
            }
        }
    }

    private func persistPhase() {
        if let phase {
            pendingPurchaseDefaults.set(true, forKey: Self.pendingPurchaseKey)
            pendingPurchaseDefaults.set(phase.rawValue, forKey: Self.pendingPurchasePhaseKey)
        } else {
            pendingPurchaseDefaults.removeObject(forKey: Self.pendingPurchaseKey)
            pendingPurchaseDefaults.removeObject(forKey: Self.pendingPurchasePhaseKey)
        }
        if phase == .pending {
            // `didSet` also runs when `init` restores the state, and a relaunch must not restart the wait.
            if pendingPurchaseDefaults.object(forKey: Self.pendingSinceKey) == nil {
                pendingPurchaseDefaults.set(now(), forKey: Self.pendingSinceKey)
            }
        } else {
            pendingPurchaseDefaults.removeObject(forKey: Self.pendingSinceKey)
        }
    }

    private func releaseExpiredRequest() {
        guard purchaseState == .pending,
              let since = pendingPurchaseDefaults.object(forKey: Self.pendingSinceKey) as? Date,
              now().timeIntervalSince(since) > Self.longestWait
        else { return }
        purchaseState = .idle
    }

    /// Reads the three keys installed apps have written.
    private static func storedPhase(in defaults: UserDefaults) -> PurchasePhase? {
        if defaults.string(forKey: verifiedSettlementKey) != nil {
            // A verified transaction was handed off before a previous process ended.
            // StoreKit will redeliver it if it was not finished; it is no longer pending.
            defaults.removeObject(forKey: pendingPurchaseKey)
            defaults.removeObject(forKey: pendingPurchasePhaseKey)
            defaults.removeObject(forKey: verifiedSettlementKey)
        }
        guard defaults.bool(forKey: pendingPurchaseKey) else { return nil }
        // The first released marker was the boolean alone.
        return defaults.string(forKey: pendingPurchasePhaseKey).flatMap(PurchasePhase.init) ?? .pending
    }

    private func reconcilePurchaseAttempt() async {
        guard purchaseState == .purchasing else {
            emitTipJarFormalTrace(action: "LoadProductComplete")
            return
        }
        let generation = settlementGeneration
        reconcileActive = true
        reconcileCapturedGeneration = generation
        emitTipJarFormalTrace(action: "LoadProductComplete")

        let hasUnfinished = await driver.hasVerifiedUnfinishedTransaction(productID: AppConstants.TipJar.productID)
        reconcileActive = false
        // A settlement during the await wins, even if a new purchase has started since.
        if generation == settlementGeneration, purchaseState == .purchasing {
            purchaseState = hasUnfinished ? .pending : .idle
        }
        emitTipJarFormalTrace(action: "CommitReconcile")
    }

    private func settleVerifiedTransaction(
        _ transactionID: String,
        surfaceSuccess: Bool
    ) async {
        settlementGeneration &+= 1
        // Persist the verified handoff before the irreversible StoreKit finish.
        // If the process ends first, StoreKit redelivers the unfinished transaction.
        pendingPurchaseDefaults.set(transactionID, forKey: Self.verifiedSettlementKey)
        if surfaceSuccess {
            purchaseState = .success
            everSettledSuccess = true
        }
        emitTipJarFormalTrace(action: "SettleVerifiedTransaction")
        await driver.finish(transactionID: transactionID)
        if pendingPurchaseDefaults.string(forKey: Self.verifiedSettlementKey) == transactionID {
            pendingPurchaseDefaults.removeObject(forKey: Self.verifiedSettlementKey)
        }
    }

    func emitTipJarFormalTrace(action: String?) {
        guard let formalTraceObserver else { return }
        let loadString = switch loadState {
        case .idle: "idle"
        case .loading: "loading"
        case .loaded: "loaded"
        case .failed: "idle"
        }
        let purchaseString = switch purchaseState {
        case .idle, .cancelled, .failed: "idle"
        case .purchasing: "purchasing"
        case .pending: "pending"
        case .success: "success"
        }
        formalTraceObserver(FormalTraceObservation(
            action: action,
            state: [
                "loadState": .string(loadString),
                "purchaseState": .string(purchaseString),
                "marker": .string(phase?.rawValue ?? "none"),
                "settlementGen": .int(Int(settlementGeneration % 4) + 1),
                "reconcileActive": .bool(reconcileActive),
                "reconcileCapturedGen": .int(Int(reconcileCapturedGeneration % 4) + 1),
                "everSettledSuccess": .bool(everSettledSuccess)
            ]
        ))
    }
}

enum TipJarPurchaseOutcome: Sendable, Equatable {
    case success(transactionID: String)
    case pending
    case cancelled
    case failedVerification
    case unknown
}

enum TipJarTransactionEvent: Sendable, Equatable {
    case tipDelivered(transactionID: String)
    case verificationFailed(productID: String)
}

protocol TipJarDriver: Actor {
    nonisolated var canMakePayments: Bool { get }
    func loadProduct() async throws -> TipJarStore.TipJarProduct?
    func purchase() async throws -> TipJarPurchaseOutcome
    func hasVerifiedUnfinishedTransaction(productID: String) async -> Bool
    func finish(transactionID: String) async
    func transactionEvents() -> AsyncStream<TipJarTransactionEvent>
}

enum TipJarDriverError: LocalizedError {
    case failedVerification
    case productUnavailable

    var errorDescription: String? {
        switch self {
        case .failedVerification:
            return L10n.localized(
                "Purchase verification failed. Please try again.",
                comment: "Error when StoreKit verification fails"
            )
        case .productUnavailable:
            return L10n.localized(
                "Product not available. Please try again later.",
                comment: "Error when product is not found"
            )
        }
    }
}

actor StoreKitTipJarDriver: TipJarDriver {
    nonisolated var canMakePayments: Bool {
        AppStore.canMakePayments
    }

    private let productID: String
    private let logger: AppLogger

    private var cachedProduct: Product?
    private var cachedTransactions: [String: Transaction] = [:]
    private var finishedTransactionIDs: Set<Transaction.ID> = []
    private var listenerStarted = false

    init(productID: String, logger: AppLogger) {
        self.productID = productID
        self.logger = logger
    }

    func loadProduct() async throws -> TipJarStore.TipJarProduct? {
        if let cachedProduct {
            return TipJarStore.TipJarProduct(id: cachedProduct.id, displayPrice: cachedProduct.displayPrice)
        }

        let products = try await Product.products(for: [productID])
        guard let product = products.first else { return nil }
        cachedProduct = product
        return TipJarStore.TipJarProduct(id: product.id, displayPrice: product.displayPrice)
    }

    func purchase() async throws -> TipJarPurchaseOutcome {
        let product = try await resolveProductForPurchase()
        let result = try await product.purchase()

        switch result {
        case .success(let verification):
            do {
                let transaction = try checkVerified(verification)
                let transactionID = String(transaction.id)
                cachedTransactions[transactionID] = transaction
                return .success(transactionID: transactionID)
            } catch {
                return .failedVerification
            }
        case .pending:
            return .pending
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .unknown
        }
    }

    func hasVerifiedUnfinishedTransaction(productID: String) async -> Bool {
        for await result in Transaction.unfinished {
            guard case .verified(let transaction) = result else { continue }
            if transaction.productID == productID {
                return true
            }
        }
        return false
    }

    func transactionEvents() -> AsyncStream<TipJarTransactionEvent> {
        AsyncStream { continuation in
            startListenerIfNeeded(continuation: continuation)
        }
    }

    func finish(transactionID: String) async {
        guard let transaction = cachedTransactions[transactionID] else { return }
        await finishIfNeeded(transaction)
        cachedTransactions.removeValue(forKey: transactionID)
    }

    private func startListenerIfNeeded(continuation: AsyncStream<TipJarTransactionEvent>.Continuation) {
        guard !listenerStarted else { return }
        listenerStarted = true

        let listenerTask = Task { [weak self] in
            // Drain unfinished transactions first to avoid leaving tips un-finished.
            for await result in Transaction.unfinished {
                guard !Task.isCancelled, let self else { return }
                await self.handleTransactionResult(result, continuation: continuation)
            }
            for await result in Transaction.updates {
                guard !Task.isCancelled, let self else { return }
                await self.handleTransactionResult(result, continuation: continuation)
            }
        }
        continuation.onTermination = { _ in
            listenerTask.cancel()
        }
    }

    private func handleTransactionResult(
        _ result: VerificationResult<Transaction>,
        continuation: AsyncStream<TipJarTransactionEvent>.Continuation
    ) async {
        switch result {
        case .verified(let transaction):
            guard transaction.productID == productID else { return }
            let transactionID = String(transaction.id)
            cachedTransactions[transactionID] = transaction
            continuation.yield(.tipDelivered(transactionID: transactionID))
        case .unverified(let unsafeTransaction, _):
            let unsafeProductID = unsafeTransaction.productID
            guard unsafeProductID == productID else { return }
            logger.error("tip_jar.transaction_verification_failed", metadata: [
                "product_id": unsafeProductID
            ])
            continuation.yield(.verificationFailed(productID: unsafeProductID))
        }
    }

    private func resolveProductForPurchase() async throws -> Product {
        if let cachedProduct { return cachedProduct }
        let products = try await Product.products(for: [productID])
        guard let product = products.first else { throw TipJarDriverError.productUnavailable }
        cachedProduct = product
        return product
    }

    private func finishIfNeeded(_ transaction: Transaction) async {
        guard !finishedTransactionIDs.contains(transaction.id) else { return }
        finishedTransactionIDs.insert(transaction.id)
        await transaction.finish()
        logger.info("tip_jar.transaction_finished", metadata: [
            "product_id": transaction.productID
        ])
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw TipJarDriverError.failedVerification
        case .verified(let safe):
            return safe
        }
    }
}
