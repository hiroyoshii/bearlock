import Foundation

public enum WakePolicy {
    public static let freeDelay: TimeInterval = 30 * 60
}

public enum WakeProduct {
    public static let honeyID = "com.hiyozoo.bearlock.honey"
}

public struct WakeRequest: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var ruleID: UUID
    public var occurrenceStartedAt: Date
    public var requestedAt: Date
    public var wakesAt: Date

    public init(
        id: UUID = UUID(),
        ruleID: UUID,
        occurrenceStartedAt: Date,
        requestedAt: Date,
        wakesAt: Date
    ) {
        self.id = id
        self.ruleID = ruleID
        self.occurrenceStartedAt = occurrenceStartedAt
        self.requestedAt = requestedAt
        self.wakesAt = wakesAt
    }

    public func matches(_ lock: ActiveLock) -> Bool {
        ruleID == lock.id && occurrenceStartedAt == lock.startedAt
    }
}

public struct WakePurchaseIntent: Codable, Equatable, Sendable {
    public var dailyAllowanceDurationMinutes: Int?

    public init(dailyAllowanceDurationMinutes: Int) {
        self.dailyAllowanceDurationMinutes = dailyAllowanceDurationMinutes
    }
}

public struct WakeState: Codable, Equatable, Sendable {
    public var requests: [WakeRequest]
    public var pendingPurchase: WakePurchaseIntent?

    public init(
        requests: [WakeRequest] = [],
        pendingPurchase: WakePurchaseIntent? = nil
    ) {
        self.requests = requests
        self.pendingPurchase = pendingPurchase
    }

    public func request(for lock: ActiveLock) -> WakeRequest? {
        requests.last { $0.matches(lock) }
    }

    public func effectiveEnd(of lock: ActiveLock) -> Date {
        requests
            .filter { $0.matches(lock) }
            .map(\.wakesAt)
            .filter { lock.startedAt <= $0 && $0 < lock.endsAt }
            .min() ?? lock.endsAt
    }
}

public enum WakeError: Error, Equatable, Sendable {
    case activeLockNotFound
    case freeWakeUnavailable
    case noWakeRequest
    case purchaseAlreadyPending
    case invalidPurchaseIntent
}

public enum WakePurchaseDelivery: Equatable, Sendable {
    case allowanceUnlocked
    case deferred
    case alreadyHandled
}

public enum DailyAllowancePurchasePreparation: Equatable, Sendable {
    case grant(DailyAllowanceGrant)
    case deferred
    case alreadyHandled
}
