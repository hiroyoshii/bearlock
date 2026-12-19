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
            // Cover first use after overnight sleep, even without the boundary callback.
            let release = Date(timeIntervalSince1970: TimeInterval(expirySecond))
            let expiryMonitor = oneShot(named: "\(subscriptionExpiryPrefix)\(expirySecond)",
                from: release, to: release.addingTimeInterval(24 * 3600))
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
            return endingMonitor(named: "bearlock.wake.\(request.id.uuidString)",
                from: request.requestedAt, until: request.wakesAt)
        }
    }

    public static let subscriptionExpiryPrefix = "bearlock.daily.subscription."

    public static func allowanceExpiry(for grant: DailyAllowanceGrant) -> Self {
        // DeviceActivity needs use inside the interval. Include the unlock itself
        // so first use after sleep can deliver intervalDidEnd, even the next day.
        endingMonitor(named: grant.monitoringName,
            from: grant.startedAt ?? grant.expiresAt.addingTimeInterval(-TimeInterval(grant.durationMinutes) * 60),
            until: grant.expiresAt)
    }

    private static func endingMonitor(named name: String, from requested: Date, until deadline: Date) -> Self {
        let earliest = min(requested, deadline.addingTimeInterval(-TimeInterval(minimumIntervalMinutes * 60)))
        let start = Date(timeIntervalSince1970: earliest.timeIntervalSince1970.rounded(.down))
        let end = Date(timeIntervalSince1970: deadline.timeIntervalSince1970.rounded(.up))
        return oneShot(named: name, from: start, to: end)
    }

    private static func oneShot(named name: String, from startDate: Date, to endDate: Date) -> Self {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var start = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute, .second], from: startDate)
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

    // Registration errors and obsolete unlock monitors are independent outputs.
    public struct Update: Sendable {
        public var obsoleteGrants: [String] = []
        public var failure: Error?

        public init(failure: Error? = nil) { self.failure = failure }
    }

    /// Retry derives the missing work from the saved rules and OS registrations.
    /// Attempt independent registrations even if one fails; surface the first error.
    public static func synchronize(
        desired: [Self], existing: [Self],
        start: (Self) throws -> Void, stop: (String) throws -> Void
    ) -> Update {
        var update = Update()
        let names = Set(desired.map(\.name))
        for old in existing where old.name.hasPrefix("bearlock.") && !names.contains(old.name) {
            if old.name.hasPrefix(DailyAllowanceGrant.monitoringNamePrefix) {
                update.obsoleteGrants.append(old.name)
            } else {
                do { try stop(old.name) } catch { update.failure = update.failure ?? error }
            }
        }
        for schedule in desired where !existing.contains(schedule) {
            do { try start(schedule) } catch { update.failure = update.failure ?? error }
        }
        return update
    }
}
