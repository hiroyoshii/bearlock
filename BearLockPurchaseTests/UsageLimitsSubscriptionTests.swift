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
        XCTAssertEqual(product.price, 100)
        XCTAssertEqual(product.subscription?.subscriptionPeriod.unit, .month)
        XCTAssertEqual(product.subscription?.subscriptionPeriod.value, 1)

        var expiry: Date?
        let observer = Task {
            await store.observeTransactions {
                expiry = $0
                return true
            }
        }
        defer { observer.cancel() }

        await store.subscribe(purchase: { try await $0.purchase() }) {
            expiry = $0
            return true
        }
        let purchasedExpiry = try XCTUnwrap(expiry)
        XCTAssertGreaterThan(purchasedExpiry, Date())
        XCTAssertNil(store.message)

        let relaunched = UsageLimitsSubscriptionStore()
        let recovered = await relaunched.refreshEntitlement {
            expiry = $0
            return true
        }
        XCTAssertTrue(recovered)
        XCTAssertEqual(expiry, purchasedExpiry)

        try session.expireSubscription(productIdentifier: product.id)
        try await awaitStoreKitState {
            await relaunched.restore {
                expiry = $0
                return true
            }
            return expiry == nil
        }
    }

    func testUnrelatedPurchaseDoesNotGrantUsageLimits() async throws {
        _ = try await session.buyProduct(identifier: "com.hiyozoo.bearlock.test.unrelated", options: [])
        let store = UsageLimitsSubscriptionStore()
        var expiry: Date? = .distantFuture
        let refreshed = await store.refreshEntitlement {
            expiry = $0
            return true
        }
        XCTAssertTrue(refreshed)
        XCTAssertNil(expiry)
    }
}
