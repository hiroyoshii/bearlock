import Foundation

public enum WakePolicy {
    public static let freeDelay: TimeInterval = 30 * 60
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

public struct WakeState: Codable, Equatable, Sendable {
    public var requests: [WakeRequest]

    public init(requests: [WakeRequest] = []) {
        self.requests = requests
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
}
