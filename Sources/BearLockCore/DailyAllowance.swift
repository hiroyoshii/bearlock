import Foundation

public enum DailyAllowanceError: Error, Equatable, Sendable {
    case invalidDailyLimit
    case missingTarget
    case notAvailableToday
    case invalidDuration
    case insufficientMinutes
    case grantAlreadyActive
    case grantNotActive
    case blockedByNormalLock
    case monitoringUnavailable
    case invalidGrant
    case subscriptionRequired
}

public struct DailyAllowancePolicy: Codable, Equatable, Sendable {
    public static let allowedDailyLimits = [15, 30, 60, 120]
    public static let defaultDailyLimitMinutes = 60

    public var isEnabled: Bool
    public var targetSelection: LockTargetSelectionRef?
    public var dailyLimitMinutes: Int

    public init(
        isEnabled: Bool = false,
        targetSelection: LockTargetSelectionRef? = nil,
        dailyLimitMinutes: Int = Self.defaultDailyLimitMinutes
    ) {
        self.isEnabled = isEnabled
        self.targetSelection = targetSelection
        self.dailyLimitMinutes = dailyLimitMinutes
    }

    fileprivate func validate() throws {
        guard Self.allowedDailyLimits.contains(dailyLimitMinutes) else {
            throw DailyAllowanceError.invalidDailyLimit
        }
        if isEnabled {
            guard let targetSelection, targetSelection.tokenData != nil else {
                throw DailyAllowanceError.missingTarget
            }
        }
    }
}

public struct ScheduledDailyAllowancePolicy: Codable, Equatable, Sendable {
    public var policy: DailyAllowancePolicy
    public var effectiveAt: Date

    public init(policy: DailyAllowancePolicy, effectiveAt: Date) {
        self.policy = policy
        self.effectiveAt = effectiveAt
    }
}

public struct DailyAllowanceGrant: Codable, Equatable, Sendable, Identifiable {
    public static let monitoringNamePrefix = "bearlock.daily.grant."
    public var id: UUID
    public var durationMinutes: Int
    public private(set) var startedAt: Date?
    public var expiresAt: Date
    // Preserve the balance when ending an unlock bought before subscriptions.
    private(set) var purchaseTransactionID: UInt64?

    public init(id: UUID, durationMinutes: Int, expiresAt: Date, startedAt: Date? = nil) {
        self.startedAt = startedAt
        self.id = id
        self.durationMinutes = durationMinutes
        self.expiresAt = expiresAt
    }

    func contains(_ date: Date) -> Bool {
        // Older snapshots only recorded the end, sometimes shortened by a manual stop.
        (startedAt ?? .distantPast) <= date && date < expiresAt
    }

    public var monitoringName: String { "\(Self.monitoringNamePrefix)\(id.uuidString)" }
}

public struct DailyAllowanceState: Codable, Equatable, Sendable {
    public static let shieldStoreName = "bearlock.daily"
    public static let minimumGrantMinutes = 5
    public static let allowanceDurations = [minimumGrantMinutes, 10, 15]

    public var currentPolicy: DailyAllowancePolicy
    public var pendingPolicy: ScheduledDailyAllowancePolicy?
    public var usageDayStart: Date?
    public var consumedMinutes: Int
    public var grant: DailyAllowanceGrant?
    public var subscriptionExpiresAt: Date?
    public private(set) var dayTimeZoneIdentifier: String?
    public var isConfigured: Bool { currentPolicy.targetSelection != nil || pendingPolicy != nil }

    public init(
        currentPolicy: DailyAllowancePolicy = DailyAllowancePolicy(),
        pendingPolicy: ScheduledDailyAllowancePolicy? = nil,
        usageDayStart: Date? = nil,
        consumedMinutes: Int = 0,
        grant: DailyAllowanceGrant? = nil,
        subscriptionExpiresAt: Date? = nil
    ) {
        self.currentPolicy = currentPolicy
        self.pendingPolicy = pendingPolicy
        self.usageDayStart = usageDayStart
        self.consumedMinutes = consumedMinutes
        self.grant = grant
        self.subscriptionExpiresAt = subscriptionExpiresAt
    }

    public func hasSubscription(at date: Date) -> Bool {
        date < (subscriptionExpiresAt ?? .distantPast)
    }

    public func policy(at date: Date, calendar: Calendar = .current) -> DailyAllowancePolicy {
        var policy = savedPolicy(at: date)
        policy.isEnabled = policy.isEnabled && hasSubscription(at: date)
        return policy
    }

    private func savedPolicy(at date: Date) -> DailyAllowancePolicy {
        guard let pendingPolicy, pendingPolicy.effectiveAt <= date else { return currentPolicy }
        return pendingPolicy.policy
    }

    public func upcomingPolicy(at date: Date) -> ScheduledDailyAllowancePolicy? {
        guard let pendingPolicy, pendingPolicy.effectiveAt > date else { return nil }
        return pendingPolicy
    }

    public func policyForEditing(at date: Date, calendar: Calendar = .current) -> DailyAllowancePolicy {
        upcomingPolicy(at: date)?.policy ?? savedPolicy(at: date)
    }

    public func requiresBoundaryMonitoring(at date: Date, calendar: Calendar = .current) -> Bool {
        hasSubscription(at: date) && hasEnabledPolicy(at: date)
    }

    func hasEnabledPolicy(at date: Date) -> Bool {
        if savedPolicy(at: date).isEnabled { return true }
        return upcomingPolicy(at: date)?.policy.isEnabled == true
    }

    public func dayCalendar(from calendar: Calendar = .current) -> Calendar {
        var calendar = calendar
        if let dayTimeZoneIdentifier, let timeZone = TimeZone(identifier: dayTimeZoneIdentifier) {
            calendar.timeZone = timeZone
        }
        return calendar
    }

    mutating func saveDayTimeZoneIfNeeded(from calendar: Calendar) {
        if dayTimeZoneIdentifier == nil { dayTimeZoneIdentifier = calendar.timeZone.identifier }
    }

    public func nextDayBoundary(at date: Date, calendar: Calendar = .current) -> Date? {
        dayCalendar(from: calendar).dateInterval(of: .day, for: date)?.end
    }

    public func remainingMinutes(at date: Date, calendar: Calendar = .current) -> Int {
        let policy = policy(at: date, calendar: calendar)
        guard policy.isEnabled else { return 0 }
        return max(0, policy.dailyLimitMinutes - usedMinutes(on: date, calendar: calendar))
    }

    // Registration may trigger intervalDidStart before the app saves the grant.
    public func shouldHandleGrantExpiry(named name: String, at date: Date) -> Bool {
        guard let grant, grant.monitoringName == name else { return false }
        return date >= grant.expiresAt
    }

    public func activeGrant(at date: Date) -> DailyAllowanceGrant? {
        guard hasSubscription(at: date), let grant, grant.contains(date) else { return nil }
        return grant
    }

    public func availableDurations(at date: Date, calendar: Calendar = .current) -> [Int] {
        let maximum = maximumGrantMinutes(at: date, calendar: calendar)
        return Self.allowanceDurations.filter { $0 <= maximum }
    }

    public func maximumGrantMinutes(at date: Date, calendar: Calendar = .current) -> Int {
        let policy = policy(at: date, calendar: calendar)
        guard policy.isEnabled,
              policy.targetSelection?.tokenData != nil,
              activeGrant(at: date) == nil,
              let dayEnd = nextDayBoundary(at: date, calendar: calendar)
        else { return 0 }

        let untilBoundary = max(0, Int(dayEnd.timeIntervalSince(date) / 60))
        return min(remainingMinutes(at: date, calendar: calendar), untilBoundary)
    }

    mutating func reconcileTime(at date: Date, calendar: Calendar = .current) {
        if let grant, !grant.contains(date) { self.grant = nil }
        // Keep the debit on the corrected day, never a future reset date.
        if let usageDayStart {
            self.usageDayStart = min(usageDayStart, dayCalendar(from: calendar).startOfDay(for: date))
        }
    }

    public mutating func configure(_ policy: DailyAllowancePolicy, at date: Date, calendar: Calendar = .current) throws {
        guard !policy.isEnabled || hasSubscription(at: date) else { throw DailyAllowanceError.subscriptionRequired }
        try policy.validate()
        if policy.isEnabled || isConfigured {
            saveDayTimeZoneIfNeeded(from: calendar)
        }
        if let pendingPolicy, pendingPolicy.effectiveAt <= date {
            currentPolicy = pendingPolicy.policy
            self.pendingPolicy = nil
        }

        if currentPolicy.targetSelection == nil, pendingPolicy == nil {
            currentPolicy = policy
            return
        }

        let tomorrow = try nextDayBoundary(at: date, calendar: calendar).unwrap(or: DailyAllowanceError.invalidGrant)
        pendingPolicy = ScheduledDailyAllowancePolicy(policy: policy, effectiveAt: tomorrow)
    }

    @discardableResult
    public mutating func beginGrant(
        minutes: Int,
        id: UUID = UUID(),
        at date: Date,
        calendar: Calendar = .current
    ) throws -> DailyAllowanceGrant {
        guard minutes >= Self.minimumGrantMinutes else { throw DailyAllowanceError.invalidDuration }
        guard activeGrant(at: date) == nil else { throw DailyAllowanceError.grantAlreadyActive }
        guard minutes <= maximumGrantMinutes(at: date, calendar: calendar) else {
            let policy = policy(at: date, calendar: calendar)
            guard policy.isEnabled, policy.targetSelection?.tokenData != nil else {
                throw DailyAllowanceError.notAvailableToday
            }
            throw DailyAllowanceError.insufficientMinutes
        }

        let value = DailyAllowanceGrant(id: id, durationMinutes: minutes,
            expiresAt: date.addingTimeInterval(TimeInterval(minutes * 60)), startedAt: date)
        saveDayTimeZoneIfNeeded(from: calendar)
        consumedMinutes = usedMinutes(on: date, calendar: calendar) + minutes
        usageDayStart = dayCalendar(from: calendar).startOfDay(for: date)
        grant = value
        return value
    }

    public mutating func endGrant(id: UUID, at date: Date, calendar: Calendar = .current) throws {
        guard let grant, grant.id == id else { throw DailyAllowanceError.invalidGrant }
        guard grant.contains(date) else { throw DailyAllowanceError.grantNotActive }
        if grant.purchaseTransactionID == nil, (usageDayStart ?? .distantPast) >= dayCalendar(from: calendar).startOfDay(for: date) {
            let remainingWholeMinutes = max(0, Int(grant.expiresAt.timeIntervalSince(date) / 60))
            let returnedMinutes = min(grant.durationMinutes, remainingWholeMinutes)
            consumedMinutes = max(0, consumedMinutes - returnedMinutes)
        }
        self.grant = nil
    }

    public func shieldTarget(at date: Date, calendar: Calendar = .current) throws -> LockTargetSelectionRef? {
        let policy = policy(at: date, calendar: calendar)
        guard policy.isEnabled, activeGrant(at: date) == nil else { return nil }
        guard let target = policy.targetSelection else { throw DailyAllowanceError.missingTarget }
        return target
    }

    public func isNearLocalDayBoundary(at date: Date, calendar: Calendar = .current) -> Bool {
        guard let dayEnd = nextDayBoundary(at: date, calendar: calendar) else { return false }
        return Int(dayEnd.timeIntervalSince(date) / 60) < Self.minimumGrantMinutes
    }

    private func usedMinutes(on date: Date, calendar: Calendar) -> Int {
        (usageDayStart ?? .distantPast) >= dayCalendar(from: calendar).startOfDay(for: date) ? consumedMinutes : 0
    }
}

public enum DailyAllowanceAccessState: Equatable, Sendable {
    case notConfigured
    case subscriptionRequired
    case disabled
    case blockedByNormalLock
    case temporarilyUnlocked(DailyAllowanceGrant)
    case exhausted
    case dayBoundaryTooClose
    case available
}

private extension Optional {
    func unwrap<E: Error>(or error: E) throws -> Wrapped {
        guard let self else { throw error }
        return self
    }
}
