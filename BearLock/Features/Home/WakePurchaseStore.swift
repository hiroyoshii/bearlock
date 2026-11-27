import BearLockCore
import Combine
import Foundation
import StoreKit

@MainActor
final class WakePurchaseStore: ObservableObject {
    static let honeyProductID = WakeProduct.honeyID

    @Published private(set) var dailyAllowanceProduct: Product?
    @Published private(set) var isLoading = false
    @Published private(set) var isPurchasing = false
    @Published private(set) var message: String?
    @Published private(set) var lastDelivery: WakePurchaseDelivery?

    private let diagnostics = DiagnosticsLogger.shared
    private var deliver: (@MainActor @Sendable (UInt64, String) async -> WakePurchaseDelivery?)?
    private var abandon: (@MainActor @Sendable () async -> Void)?
    private var updatesTask: Task<Void, Never>?
    private var unfinishedTask: Task<Void, Never>?
    private var isRetryingUnfinished = false

    var dailyAllowanceDisplayPrice: String? {
        #if DEBUG
        if usesStaticProduct || usesUITesting { return "¥500" }
        #endif
        return dailyAllowanceProduct?.displayPrice
    }

    var isDailyAllowancePurchaseAvailable: Bool {
        #if DEBUG
        if usesStaticProduct || usesUITesting { return true }
        #endif
        return dailyAllowanceProduct != nil
    }

    func start(
        deliver: @escaping @MainActor @Sendable (UInt64, String) async -> WakePurchaseDelivery?,
        abandon: @escaping @MainActor @Sendable () async -> Void
    ) {
        self.deliver = deliver
        self.abandon = abandon
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard !Task.isCancelled else { return }
                await self?.complete(result)
            }
        }
        unfinishedTask = Task { [weak self] in
            await self?.retryUnfinishedPurchases()
        }
    }

    deinit {
        updatesTask?.cancel()
        unfinishedTask?.cancel()
    }

    func retryUnfinishedPurchases() async {
        guard deliver != nil, !isRetryingUnfinished else { return }
        isRetryingUnfinished = true
        defer { isRetryingUnfinished = false }
        for await result in Transaction.unfinished {
            guard !Task.isCancelled else { return }
            await complete(result)
        }
    }

    func loadProduct() async {
        guard !usesStaticProduct, !usesUITesting,
              dailyAllowanceProduct == nil, !isLoading
        else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let loadedProducts = try await Product.products(for: [Self.honeyProductID])
                .filter { $0.type == .consumable }
            dailyAllowanceProduct = loadedProducts.first { $0.id == Self.honeyProductID }
            if dailyAllowanceProduct == nil {
                diagnostics.record("Purchase.dailyUnlock.product.unavailable", level: .warning,
                    detail: "product=\(Self.honeyProductID)")
            } else {
                diagnostics.record("Purchase.dailyUnlock.product.loaded", detail: "product=\(Self.honeyProductID)")
            }
        } catch {
            diagnostics.recordError(
                "Purchase.wake.product.failed",
                error: error,
                detail: "product=\(Self.honeyProductID)"
            )
            message = L10n.string("Timed unlock could not be loaded.")
        }
    }

    func purchaseDailyAllowanceUnlock(
        using performPurchase: @MainActor (Product) async throws -> Product.PurchaseResult
    ) async {
        guard !usesStaticProduct, !usesUITesting, !isPurchasing, let product = dailyAllowanceProduct else { return }
        guard AppStore.canMakePayments else {
            diagnostics.record(
                "Purchase.wake.notAllowed",
                level: .warning,
                detail: "product=\(product.id)"
            )
            await abandon?()
            message = L10n.string("Purchases are not allowed on this device.")
            return
        }
        diagnostics.record("Purchase.wake.started", detail: "product=\(product.id)")
        message = nil
        lastDelivery = nil
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            switch try await performPurchase(product) {
            case let .success(verification):
                await complete(verification)
            case .userCancelled:
                diagnostics.record("Purchase.wake.failed", detail: "product=\(product.id) result=userCancelled")
                await abandon?()
                message = L10n.string("The purchase could not be completed.")
            case .pending:
                diagnostics.record("Purchase.wake.pending", detail: "product=\(product.id)")
                message = L10n.string("The timed unlock purchase is pending approval.")
            @unknown default:
                diagnostics.record(
                    "Purchase.wake.failed",
                    level: .warning,
                    detail: "product=\(product.id) result=unknown"
                )
                await abandon?()
                message = L10n.string("The purchase could not be completed.")
            }
        } catch {
            diagnostics.recordError(
                "Purchase.wake.failed",
                error: error,
                detail: "product=\(product.id)"
            )
            await abandon?()
            message = L10n.string("The purchase could not be completed.")
        }
    }

    func clearResult() {
        lastDelivery = nil
        message = nil
    }

    private func complete(_ result: VerificationResult<Transaction>) async {
        switch result {
        case let .verified(transaction):
            guard transaction.productID == Self.honeyProductID,
                  transaction.productType == .consumable else { return }
            diagnostics.record(
                "Purchase.wake.verified",
                detail: "product=\(transaction.productID) transaction=\(transaction.id) revoked=\(transaction.revocationDate != nil)"
            )
            guard transaction.revocationDate == nil,
                  let delivery = await deliver?(transaction.id, transaction.productID)
            else {
                diagnostics.record(
                    "Purchase.wake.delivery.failed",
                    level: .error,
                    detail: "product=\(transaction.productID) transaction=\(transaction.id)"
                )
                message = L10n.string("The purchase could not be verified.")
                return
            }
            lastDelivery = delivery
            guard delivery != .deferred else {
                message = L10n.string("This purchase is waiting for delivery. Reopen Bear Lock when a temporary unlock is available.")
                return
            }
            await transaction.finish()
            diagnostics.record(
                "Purchase.wake.finished",
                detail: "product=\(transaction.productID) transaction=\(transaction.id) delivery=\(delivery)"
            )
            message = nil
        case let .unverified(transaction, error):
            guard transaction.productID == Self.honeyProductID else { return }
            diagnostics.recordError(
                "Purchase.wake.unverified",
                error: error,
                detail: "product=\(transaction.productID) transaction=\(transaction.id)"
            )
            await abandon?()
            message = L10n.string("The purchase could not be verified.")
        }
    }

    private var usesStaticProduct: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--screenshot")
        #else
        false
        #endif
    }

    private var usesUITesting: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-testing")
        #else
        false
        #endif
    }
}
