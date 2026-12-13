import StoreKit
import SwiftUI

@MainActor
final class UsageLimitsSubscriptionStore: ObservableObject {
    static let productID = "com.hiyozoo.bearlock.usage-limits.monthly"

    @Published private(set) var product: Product?
    @Published private(set) var isLoading = false
    @Published private(set) var isWorking = false
    @Published private(set) var message: LocalizedStringKey?

    typealias SaveEntitlement = @MainActor (Date?) async -> Bool

    private var entitlementRefresh: Task<Bool, Never>?

    func loadProduct() async {
        guard product == nil, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            product = try await Product.products(for: [Self.productID]).first {
                guard let period = $0.subscription?.subscriptionPeriod else { return false }
                return $0.id == Self.productID && $0.type == .autoRenewable
                    && period.unit == .month && period.value == 1
            }
        } catch {
            product = nil
        }
    }

    func observeTransactions(save: @escaping SaveEntitlement) async {
        // Start listening before processing purchases interrupted by a previous launch.
        async let unfinished: Void = finishUnfinished(save: save)
        for await result in StoreKit.Transaction.updates {
            _ = await apply(result, save: save)
        }
        _ = await unfinished
    }

    private func finishUnfinished(save: @escaping SaveEntitlement) async {
        for await result in StoreKit.Transaction.unfinished {
            _ = await apply(result, save: save)
        }
    }

    @discardableResult
    func refreshEntitlement(save: @escaping SaveEntitlement) async -> Bool {
        let previous = entitlementRefresh
        let refresh = Task {
            _ = await previous?.value
            return await readEntitlement(save: save)
        }
        entitlementRefresh = refresh
        return await refresh.value
    }

    private func readEntitlement(save: SaveEntitlement) async -> Bool {
        let entitlements = StoreKit.Transaction.currentEntitlements
        var expiry: Date?
        for await result in entitlements where result.unsafePayloadValue.productID == Self.productID {
            guard case let .verified(transaction) = result else { return false }
            guard transaction.revocationDate == nil, !transaction.isUpgraded else { continue }

            var entitlementExpiry = transaction.expirationDate
            if let date = entitlementExpiry, date <= Date(),
               let status = await transaction.subscriptionStatus,
               status.state == .inGracePeriod,
               case let .verified(renewal) = status.renewalInfo {
                entitlementExpiry = renewal.gracePeriodExpirationDate
            }
            if let entitlementExpiry, entitlementExpiry > (expiry ?? .distantPast) {
                expiry = entitlementExpiry
            }
        }
        return await save(expiry)
    }

    func subscribe(purchase: (Product) async throws -> Product.PurchaseResult, save: @escaping SaveEntitlement) async {
        guard let product, !isWorking else { return }
        isWorking = true
        message = nil
        defer { isWorking = false }
        do {
            switch try await purchase(product) {
            case let .success(result):
                if !(await apply(result, save: save)) { message = "Could not verify the subscription. Try restoring purchases." }
            case .pending:
                message = "Your subscription is waiting for approval."
            case .userCancelled:
                break
            @unknown default:
                message = "Purchase failed"
            }
        } catch {
            message = "Purchase failed"
        }
    }

    func restore(save: @escaping SaveEntitlement) async {
        guard !isWorking else { return }
        isWorking = true
        message = nil
        defer { isWorking = false }
        do {
            try await AppStore.sync()
            let restored = await refreshEntitlement { expiry in
                guard await save(expiry) else { return false }
                if !(expiry.map { $0 > Date() } ?? false) { self.message = "No active usage limits subscription was found." }
                return true
            }
            if !restored { message = "Could not verify the subscription. Try restoring purchases." }
        } catch {
            message = "Could not restore purchases."
        }
    }

    private func apply(_ result: VerificationResult<StoreKit.Transaction>, save: @escaping SaveEntitlement) async -> Bool {
        guard case let .verified(transaction) = result, transaction.productID == Self.productID,
              await refreshEntitlement(save: save)
        else { return false }
        await transaction.finish()
        return true
    }
}
