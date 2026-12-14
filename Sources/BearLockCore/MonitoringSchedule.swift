import Foundation

public struct MonitoringSchedule: Equatable, Sendable {
    public static let maximumActivityCount = 20
    public static let minimumIntervalMinutes = 15
    public var name: String
    public var start: DateComponents
    public var end: DateComponents
    public var repeats: Bool

    public init(name: String, start: DateComponents, end: DateComponents, repeats: Bool) {
        self.name = name; self.start = start; self.end = end; self.repeats = repeats
    }

    public static func desired(for rules: [LockRule], at now: Date) -> [Self] {
        rules.filter { $0.isScheduled(at: now) }.flatMap { rule -> [Self] in
            let name = "bearlock.\(rule.id.uuidString)"
            if let recurrence = rule.recurrence {
                var calendar = Calendar(identifier: recurrence.calendarIdentifier)
                calendar.timeZone = TimeZone(identifier: recurrence.timeZoneIdentifier) ?? .current
                return recurrence.weekdays.sorted().map { day in
                    let overnight = recurrence.endsAt <= recurrence.startsAt
                    let endDay = overnight ? day.rawValue % 7 + 1 : day.rawValue
                    let start = DateComponents(calendar: calendar, timeZone: calendar.timeZone,
                        hour: recurrence.startsAt.hour, minute: recurrence.startsAt.minute, second: 0, weekday: day.rawValue)
                    let end = DateComponents(calendar: calendar, timeZone: calendar.timeZone,
                        hour: recurrence.endsAt.hour, minute: recurrence.endsAt.minute, second: 0, weekday: endDay)
                    return Self(name: "\(name).\(day.rawValue)", start: start, end: end, repeats: true)
                }
            }
            guard let single = rule.single, single.endsAt > now else { return [] }
            let components = single.monitoringComponents()
            return [Self(name: name, start: components.start, end: components.end, repeats: false)]
        }
    }

    public static func desired(for state: LockState, at now: Date) -> [Self] {
        var daily: [Self] = []
        if state.dailyAllowance.requiresBoundaryMonitoring(at: now),
           let expiration = state.dailyAllowance.subscriptionExpiresAt {
            // Give each renewal its own name so synchronization replaces the old monitor.
            let expirySecond = Int(expiration.timeIntervalSince1970.rounded(.up))
            let expiryMonitor = oneShotCallback(named: "\(subscriptionExpiryPrefix)\(expirySecond)",
                at: Date(timeIntervalSince1970: TimeInterval(expirySecond)), calendar: .current)
            daily = [dailyAllowanceBoundary(calendar: state.dailyAllowance.dayCalendar()), expiryMonitor]
            if let grant = state.dailyAllowance.activeGrant(at: now) {
                daily.append(allowanceExpiry(for: grant))
            }
        }
        return desired(for: state.rules, at: now) + daily + state.wakeState.requests.compactMap { request in
            guard request.wakesAt > now,
                  let rule = state.rules.first(where: { $0.id == request.ruleID }),
                  let interval = rule.nextInterval(after: request.occurrenceStartedAt),
                  interval.start == request.occurrenceStartedAt,
                  request.wakesAt < interval.end
            else { return nil }
            return oneShotCallback(named: "bearlock.wake.\(request.id.uuidString)",
                at: request.wakesAt, calendar: .current)
        }
    }

    public static let subscriptionExpiryPrefix = "bearlock.daily.subscription."

    public static func allowanceExpiry(for grant: DailyAllowanceGrant, calendar: Calendar = .current) -> Self {
        oneShotCallback(named: grant.monitoringName, at: grant.expiresAt, calendar: calendar)
    }

    private static func oneShotCallback(named name: String, at date: Date, calendar: Calendar) -> Self {
        let startDate = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.up))
        var start = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute, .second], from: startDate)
        let endDate = startDate.addingTimeInterval(TimeInterval(minimumIntervalMinutes * 60))
        var end = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute, .second], from: endDate)
        start.timeZone = calendar.timeZone
        end.timeZone = calendar.timeZone
        return Self(name: name, start: start, end: end, repeats: false)
    }

    public static func dailyAllowanceBoundary(calendar: Calendar = .current) -> Self {
        let zone = calendar.timeZone
        let start = DateComponents(timeZone: zone, hour: 0, minute: 0, second: 0)
        let end = DateComponents(timeZone: zone, hour: 23, minute: 59, second: 59)
        return Self(name: "bearlock.daily.boundary", start: start, end: end, repeats: true)
    }

    static func requiredActivityCount(for state: LockState, at now: Date) -> Int {
        let nonDaily = desired(for: state, at: now).filter { !$0.name.hasPrefix("bearlock.daily.") }
        // Reserve the boundary, subscription expiry and a timed unlock for enabled policies.
        // A subscription renewal must be able to restore monitoring without changing other rules.
        return nonDaily.count + (state.dailyAllowance.hasEnabledPolicy(at: now) ? 3 : 0)
    }

    static func validateCapacity(for state: LockState, at now: Date, previousCount: Int = 0) throws {
        let count = requiredActivityCount(for: state, at: now)
        guard count <= maximumActivityCount || count < previousCount else {
            throw LockValidationError.monitoringCapacityExceeded
        }
    }

    /// The caller stops the last grant monitor only after successfully restoring shields.
    public static func synchronize(
        state: LockState, at now: Date, existing: [Self],
        start: (Self) throws -> Void, stop: (String) throws -> Void
    ) throws -> String? {
        var pendingStop: String?
        try synchronize(desired: desired(for: state, at: now), existing: existing, start: start) { name in
            if name == state.dailyAllowance.grant?.monitoringName {
                pendingStop = name
            } else {
                try stop(name)
            }
        }
        return pendingStop
    }

    /// Retry derives the missing work from the saved rules and OS registrations.
    /// Attempt independent registrations even if one fails; surface the first error.
    public static func synchronize(
        desired: [Self], existing: [Self],
        start: (Self) throws -> Void, stop: (String) throws -> Void
    ) throws {
        var failure: Error?
        let names = Set(desired.map(\.name))
        for old in existing where old.name.hasPrefix("bearlock.") && !names.contains(old.name) {
            do { try stop(old.name) } catch { failure = failure ?? error }
        }
        for schedule in desired where !existing.contains(schedule) {
            do { try start(schedule) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }
}
