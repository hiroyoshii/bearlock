import BearLockCore
import StoreKit
import StoreKitTest
import XCTest

@MainActor
final class UsageLimitsSubscriptionTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "SupportProducts", withExtension: "storekit"))
        session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
    }

    override func tearDown() async throws {
        session.clearTransactions()
        session.resetToDefaultState()
    }

    func testMonthlySubscriptionCanBeBoughtRecoveredAndExpired() async throws {
        let store = UsageLimitsSubscriptionStore()
        await store.loadProduct()
        let product = try XCTUnwrap(store.product)
        XCTAssertEqual(product.type, .autoRenewable)
        XCTAssertEqual(product.price, 200)
        XCTAssertEqual(product.subscription?.subscriptionPeriod.unit, .month)
        XCTAssertEqual(product.subscription?.subscriptionPeriod.value, 1)

        var expiry: Date?
        let observer = Task {
            await store.observeTransactions { date in
                expiry = date
                return true
            }
        }
        defer { observer.cancel() }

        await store.subscribe(purchase: { try await $0.purchase() }) { date in
            expiry = date
            return true
        }
        let purchasedExpiry = try XCTUnwrap(expiry)
        XCTAssertGreaterThan(purchasedExpiry, Date())
        XCTAssertNil(store.message)

        let relaunched = UsageLimitsSubscriptionStore()
        let recovered = await relaunched.refreshEntitlement { date in
            expiry = date
            return true
        }
        XCTAssertTrue(recovered)
        XCTAssertEqual(expiry, purchasedExpiry)

        let purchase = await Transaction.latest(for: product.id)
        let original = try XCTUnwrap(try purchase?.payloadValue)
        await store.subscribe(purchase: { _ in .success(.unverified(original, .invalidSignature)) }) { value in
            expiry = value
            XCTFail("An unverified transaction must never reach persistence")
            return true
        }
        XCTAssertEqual(expiry, purchasedExpiry)
        XCTAssertNotNil(store.message)

        try session.forceRenewalOfSubscription(productIdentifier: product.id)
        try await awaitStoreKitState {
            guard let latest = await Transaction.latest(for: product.id),
                  case let .verified(renewal) = latest, renewal.id != original.id,
                  let renewedExpiry = renewal.expirationDate else { return false }
            let refreshed = await relaunched.refreshEntitlement { date in
                expiry = date
                return true
            }
            return refreshed && expiry == renewedExpiry
        }

        try session.expireSubscription(productIdentifier: product.id)
        try await awaitStoreKitState {
            await relaunched.restore { date in
                expiry = date
                return true
            }
            return expiry == nil
        }
    }

    func testCancellationKeepsPaidPeriodUntilExpiry() async throws {
        let store = UsageLimitsSubscriptionStore()
        let id = UsageLimitsSubscriptionStore.productID
        session.timeRate = .oneRenewalEveryTenSeconds
        let transaction = try await session.buyProduct(identifier: id, options: [])
        await transaction.finish()
        let purchase = try XCTUnwrap(session.allTransactions().first)
        try session.disableAutoRenewForTransaction(identifier: purchase.identifier)
        try await awaitStoreKitState {
            var cancelled = false
            await store.refreshEntitlement { expiry in
                cancelled = (expiry ?? .distantPast) > Date()
                return true
            }
            return cancelled
        }
        // Let the paid period elapse with auto-renew disabled.
        try await awaitStoreKitState(timeout: 30) {
            var released = false
            await store.refreshEntitlement { expiry in
                released = expiry == nil
                return true
            }
            return released
        }
    }

    func testRefundRevokesBeforePaidExpiry() async throws {
        let store = UsageLimitsSubscriptionStore()
        let purchase = try await session.buyProduct(identifier: UsageLimitsSubscriptionStore.productID, options: [])
        await purchase.finish()
        var expiry: Date?
        try await awaitStoreKitState {
            await store.refreshEntitlement { expiry = $0; return true }
            return (expiry ?? .distantPast) > Date()
        }
        let transaction = try XCTUnwrap(session.allTransactions().first)
        try session.refundTransaction(identifier: transaction.identifier)
        try await awaitStoreKitState {
            await store.refreshEntitlement { expiry = $0; return true }
            return expiry == nil
        }
    }

    func testRenewalAcrossOldExpiry() async throws {
        let calendar = Calendar(identifier: .gregorian)
        let expiry = ISO8601DateFormatter().date(from: "2026-12-14T12:00:00Z")!
        let nextExpiry = try XCTUnwrap(calendar.date(byAdding: .month, value: 1, to: expiry))
        let target = LockTargetSelectionRef(displayName: "Apps", tokenData: Data([1]))
        let regular = LockRule(kind: .fixedDateTime, startsAt: expiry.addingTimeInterval(-900),
                               duration: 1800, targetSelectionID: target.id)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = JSONFileLockRepository(fileURL: directory.appending(path: "state.json"))
        let allowance = DailyAllowanceState(currentPolicy: DailyAllowancePolicy(isEnabled: true, targetSelection: target),
            usageDayStart: calendar.startOfDay(for: expiry), consumedMinutes: 10, subscriptionExpiresAt: expiry)
        try repository.save(LockState(targetSelections: [target], rules: [regular], dailyAllowance: allowance))
        let store = LockStore(repository: repository)
        let daily = DailyAllowanceState.shieldStoreName
        let regularStore = try XCTUnwrap(regular.shieldStoreNames.first)
        let oldMonitor = try XCTUnwrap(expiryMonitor(in: repository.load(), at: expiry.addingTimeInterval(-1)))

        try await store.setDailyAllowanceSubscriptionExpiry(nextExpiry, calendar: calendar)
        let renewed = try repository.load()
        XCTAssertNotEqual(try XCTUnwrap(expiryMonitor(in: renewed, at: expiry)).name, oldMonitor.name)
        XCTAssertEqual(try renewed.shieldSlotDecision(named: daily, at: expiry)?.selection, target)
        XCTAssertEqual(try renewed.shieldSlotDecision(named: regularStore, at: expiry)?.selection, target)

        try await store.setDailyAllowanceSubscriptionExpiry(nil, calendar: calendar)
        let revoked = try repository.load()
        XCTAssertNil(try revoked.shieldSlotDecision(named: daily, at: expiry))
        XCTAssertEqual(try revoked.shieldSlotDecision(named: regularStore, at: expiry)?.selection, target)

        try await store.setDailyAllowanceSubscriptionExpiry(nextExpiry, calendar: calendar)
        let resubscribed = try repository.load()
        XCTAssertEqual(resubscribed.dailyAllowance.remainingMinutes(at: expiry, calendar: calendar), 50)
        XCTAssertEqual(try resubscribed.shieldSlotDecision(named: daily, at: expiry)?.selection, target)
    }

    private func expiryMonitor(in state: LockState, at date: Date) -> MonitoringSchedule? {
        MonitoringSchedule.desired(for: state, at: date).first {
            $0.name.hasPrefix(MonitoringSchedule.subscriptionExpiryPrefix)
        }
    }

    func testUnrelatedPurchaseDoesNotGrantUsageLimits() async throws {
        _ = try await session.buyProduct(identifier: "com.hiyozoo.bearlock.test.unrelated", options: [])
        let store = UsageLimitsSubscriptionStore()
        var expiry: Date? = .distantFuture
        let refreshed = await store.refreshEntitlement { date in
            expiry = date
            return true
        }
        XCTAssertTrue(refreshed)
        XCTAssertNil(expiry)
    }
}
