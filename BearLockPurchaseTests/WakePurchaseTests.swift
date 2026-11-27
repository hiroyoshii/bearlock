import BearLockCore
import StoreKit
import StoreKitTest
import XCTest

@MainActor
final class WakePurchaseTests: XCTestCase {
    private var session: SKTestSession!
    private var store: WakePurchaseStore!
    private var deliveredTransactions: [UInt64] = []
    private var abandonCount = 0
    private var deliveryToReturn: WakePurchaseDelivery = .allowanceUnlocked

    override func setUp() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "SupportProducts", withExtension: "storekit"))
        session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        let unfinished = try await synchronizedUnfinishedTransactionIDs()
        XCTAssertTrue(unfinished.isEmpty)
        DiagnosticsLogger.shared.clear()
        store = WakePurchaseStore()
        store.start(deliver: { [weak self] transactionID, _ in
            self?.deliveredTransactions.append(transactionID)
            return self?.deliveryToReturn
        }, abandon: { [weak self] in
            self?.abandonCount += 1
        })
    }

    override func tearDown() async throws {
        store = nil
        session.clearTransactions()
        session.resetToDefaultState()
        session = nil
        deliveredTransactions = []
        abandonCount = 0
    }

    func testVerifiedTimedAllowancePurchaseIsDeliveredBeforeTransactionFinish() async throws {
        deliveryToReturn = .allowanceUnlocked
        await store.loadProduct()

        await store.purchaseDailyAllowanceUnlock(using: performPurchase)

        XCTAssertEqual(deliveredTransactions.count, 1)
        XCTAssertEqual(store.lastDelivery, .allowanceUnlocked)
        XCTAssertNil(store.message)
        let finishedEvent = try XCTUnwrap(DiagnosticsLogger.shared.snapshot().events.first { $0.name == "Purchase.wake.finished" })
        XCTAssertTrue(finishedEvent.detail?.contains("product=\(WakePurchaseStore.honeyProductID)") == true)
        XCTAssertTrue(finishedEvent.detail?.contains("delivery=allowanceUnlocked") == true)
    }

    func testPurchaseFailureAbandonsPendingIntent() async throws {
        await store.loadProduct()
        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)

        await store.purchaseDailyAllowanceUnlock(using: performPurchase)

        XCTAssertEqual(abandonCount, 1)
        XCTAssertTrue(deliveredTransactions.isEmpty)
        XCTAssertNil(store.lastDelivery)
        XCTAssertEqual(store.message, L10n.string("The purchase could not be completed."))
        XCTAssertFalse(session.allTransactions().contains { $0.state == .purchased })
        XCTAssertTrue(DiagnosticsLogger.shared.snapshot().events.contains { $0.name == "Purchase.wake.failed" })
    }

    func testApprovedAskToBuyDeliversTimedUnlock() async throws {
        store = WakePurchaseStore()
        store.start(deliver: { _, _ in .allowanceUnlocked }, abandon: {})
        await store.loadProduct()
        session.askToBuyEnabled = true

        await store.purchaseDailyAllowanceUnlock(using: performPurchase)
        let transaction = try XCTUnwrap(session.allTransactions().first)
        try session.approveAskToBuyTransaction(identifier: transaction.identifier)

        try await eventually { self.store.lastDelivery == .allowanceUnlocked }
        XCTAssertNil(store.message)
        XCTAssertTrue(DiagnosticsLogger.shared.snapshot().events.contains { $0.name == "Purchase.wake.finished" })
    }

    func testDeferredTimedPurchaseRemainsUnfinishedAndIsDeliveredOnForegroundRetry() async throws {
        deliveryToReturn = .deferred
        await store.loadProduct()
        await store.purchaseDailyAllowanceUnlock(using: performPurchase)
        XCTAssertEqual(store.lastDelivery, .deferred)
        XCTAssertNotNil(store.message)
        let unfinished = try await synchronizedUnfinishedTransactionIDs()
        XCTAssertFalse(unfinished.isEmpty)
        XCTAssertFalse(DiagnosticsLogger.shared.snapshot().events.contains { $0.name == "Purchase.wake.finished" })

        deliveryToReturn = .allowanceUnlocked
        await store.retryUnfinishedPurchases()
        XCTAssertEqual(store.lastDelivery, .allowanceUnlocked)
        XCTAssertNil(store.message)
        try await eventually { (try? await synchronizedUnfinishedTransactionIDs().isEmpty) == true }
    }

    private func performPurchase(_ product: Product) async throws -> Product.PurchaseResult {
        try await product.purchase()
    }

    private func eventually(_ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("StoreKit did not reach the expected state within 10 seconds", file: file, line: line)
    }
}
