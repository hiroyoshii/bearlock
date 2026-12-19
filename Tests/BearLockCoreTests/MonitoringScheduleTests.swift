import XCTest
@testable import BearLockCore

final class MonitoringScheduleTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-09-10T12:00:00Z")!

    func testFractionalWakeDoesNotFireBeforeEffectiveEnd() async throws {
        let began = ISO8601DateFormatter().date(from: "2026-09-10T11:00:00Z")!
        let target = LockTargetSelectionRef(displayName: "Apps")
        let rule = LockRule(kind: .immediate, startsAt: began, duration: 7200, targetSelectionID: target.id)
        let lock = ActiveLock(id: rule.id, startedAt: began, endsAt: began.addingTimeInterval(7200),
                              targetSelectionID: target.id)
        for fraction in [0.75, 0] {
            let requestedAt = began.addingTimeInterval(1800 + fraction)
            let repository = WakeMemoryRepository(state: LockState(targetSelections: [target], rules: [rule]))
            let store = LockStore(repository: repository)
            let wake = try await store.scheduleFreeWake(for: lock, at: requestedAt)
            let state = try await store.snapshot(at: requestedAt)
            let monitor = try XCTUnwrap(MonitoringSchedule.desired(for: state, at: requestedAt)
                .first { $0.name == "bearlock.wake.\(wake.id.uuidString)" })
            let start = try XCTUnwrap(Calendar.current.date(from: monitor.start))
            let end = try XCTUnwrap(Calendar.current.date(from: monitor.end))
            XCTAssertLessThanOrEqual(start, requestedAt)

            XCTAssertEqual(end.timeIntervalSince(wake.wakesAt), fraction == 0 ? 0 : 0.25, accuracy: 0.001)
            XCTAssertEqual(try state.shieldSlotDecisions(at: wake.wakesAt.addingTimeInterval(-0.001)).count, 1)
            XCTAssertTrue(try state.shieldSlotDecisions(at: wake.wakesAt).isEmpty)
            XCTAssertTrue(try state.shieldSlotDecisions(at: end).isEmpty)
        }
    }

    func testRecurringRegistrationUsesWeekdayAndWallTimeWithoutAnExpiredDate() throws {
        let recurrence = RecurrenceRule(weekdays: [.thursday, .saturday], startsAt: TimeOfDay(hour: 23, minute: 0),
            endsAt: TimeOfDay(hour: 7, minute: 0), timeZoneIdentifier: "Asia/Tokyo")
        let rule = LockRule(
            recurrence: recurrence, targetSelectionID: UUID())
        let schedules = MonitoringSchedule.desired(for: [rule], at: now)
        XCTAssertEqual(schedules.count, 2)
        XCTAssertEqual(schedules.map(\.start.weekday), [5, 7])
        XCTAssertEqual(schedules.map(\.end.weekday), [6, 1])
        for schedule in schedules {
            XCTAssertTrue(schedule.repeats)
            XCTAssertNil(schedule.start.year)
            XCTAssertNil(schedule.start.month)
            XCTAssertNil(schedule.start.day)
            XCTAssertEqual(schedule.start.hour, 23)
            XCTAssertEqual(schedule.end.hour, 7)
            XCTAssertEqual(schedule.end.timeZone?.identifier, "Asia/Tokyo")
        }
        XCTAssertEqual(MonitoringSchedule.desired(for: [rule], at: now.addingTimeInterval(86400 * 7)), schedules)
    }

    func testDisabledAndExpiredRulesHaveNoMonitorWhileFutureAndActiveOneShotsDo() {
        let active = LockRule(kind: .immediate, startsAt: now.addingTimeInterval(-123), duration: 900, targetSelectionID: UUID())
        var disabled = active; disabled.id = UUID(); disabled.status = .disabled
        var expired = active; expired.id = UUID()
        var expiredSchedule = expired.single!; expiredSchedule.startsAt = now.addingTimeInterval(-900); expired.schedule = .single(expiredSchedule)
        var future = active; future.id = UUID()
        var futureSchedule = future.single!; futureSchedule.startsAt = now.addingTimeInterval(61); future.schedule = .single(futureSchedule)
        let schedules = MonitoringSchedule.desired(for: [active, disabled, expired, future], at: now)
        XCTAssertEqual(schedules.count, 2)
        XCTAssertEqual(Calendar.current.date(from: schedules[0].end), active.single!.endsAt)
        XCTAssertEqual(Calendar.current.date(from: schedules[1].start), future.single!.startsAt)
        XCTAssertTrue(schedules.allSatisfy { !$0.repeats })
    }

    func testPartialFailureRetainsSuccessfulRegistrationsAndRetryOnlyStartsMissingOne() throws {
        let desired = [descriptor("a"), descriptor("b"), descriptor("c")]
        var registered: [MonitoringSchedule] = []
        var calls: [String] = []
        XCTAssertNotNil(MonitoringSchedule.synchronize(desired: desired, existing: [], start: {
            calls.append($0.name)
            if $0.name == "bearlock.b" { throw Failure.unavailable }
            registered.append($0)
        }, stop: { _ in XCTFail("Unexpected stop") }).failure)
        XCTAssertEqual(calls, desired.map(\.name))
        calls = []
        XCTAssertNil(MonitoringSchedule.synchronize(desired: desired, existing: registered, start: {
            calls.append($0.name); registered.append($0)
        }, stop: { _ in XCTFail("Unexpected stop") }).failure)
        XCTAssertEqual(calls, ["bearlock.b"])
        XCTAssertNil(MonitoringSchedule.synchronize(desired: desired, existing: registered,
            start: { _ in XCTFail("Unchanged monitor restarted") }, stop: { _ in XCTFail("Unexpected stop") }).failure)
    }

    func testChangedScheduleReplacesSameNameAndObsoleteOwnedMonitorsStop() throws {
        let old = descriptor("a")
        var changed = old; changed.end.minute = 45
        var unrelated = descriptor("external"); unrelated.name = "another-app"
        var starts: [MonitoringSchedule] = [], stops: [String] = []
        XCTAssertNil(MonitoringSchedule.synchronize(desired: [changed], existing: [old, descriptor("removed"), unrelated],
            start: { starts.append($0) }, stop: { stops.append($0) }).failure)
        XCTAssertEqual(starts, [changed])
        XCTAssertEqual(stops, ["bearlock.removed"])
    }

    func testStopFailureDoesNotSuppressIndependentStarts() {
        var started = false
        XCTAssertNotNil(MonitoringSchedule.synchronize(desired: [descriptor("new")], existing: [descriptor("old")],
            start: { _ in started = true }, stop: { _ in throw Failure.unavailable }).failure)
        XCTAssertTrue(started)
    }

    func testDSTKeepsTheConfiguredMorningEndInsteadOfAddingEightHours() throws {
        let recurrence = RecurrenceRule(weekdays: [.saturday], startsAt: TimeOfDay(hour: 23, minute: 0),
            endsAt: TimeOfDay(hour: 7, minute: 0), timeZoneIdentifier: "America/New_York")
        let dates = [("2026-03-08T05:00:00Z", "2026-03-08T11:00:00Z", 7.0),
                     ("2026-11-01T04:00:00Z", "2026-11-01T12:00:00Z", 9.0)]
        for (current, end, hours) in dates {
            let interval = try XCTUnwrap(recurrence.nextInterval(after: ISO8601DateFormatter().date(from: current)!))
            XCTAssertEqual(interval.end, ISO8601DateFormatter().date(from: end))
            XCTAssertEqual(interval.duration, hours * 3600)
        }
    }

    func testCapacityCountsDailyMonitorsAndAllowsReducingAnExistingOverage() throws {
        let targetID = UUID()
        let rules = (0..<21).map { offset in
            LockRule(
                kind: .fixedDateTime,
                startsAt: now.addingTimeInterval(Double(offset + 1) * 10_000),
                duration: 900,
                targetSelectionID: targetID
            )
        }

        var state = LockState(rules: Array(rules.prefix(20)))
        XCTAssertNoThrow(try MonitoringSchedule.validateCapacity(for: state, at: now))
        state.rules = rules
        XCTAssertThrowsError(try MonitoringSchedule.validateCapacity(for: state, at: now)) { error in
            XCTAssertEqual(error as? LockValidationError, .monitoringCapacityExceeded)
        }

        state.dailyAllowance.currentPolicy = DailyAllowancePolicy(isEnabled: true,
            targetSelection: LockTargetSelectionRef(id: targetID, tokenData: Data([1])))
        // An expired subscription still needs room to resume without displacing existing monitors.
        let overCapacityCount = MonitoringSchedule.requiredActivityCount(for: state, at: now)
        state.rules.removeLast()
        XCTAssertThrowsError(try MonitoringSchedule.validateCapacity(for: state, at: now))
        XCTAssertNoThrow(try MonitoringSchedule.validateCapacity(for: state, at: now, previousCount: overCapacityCount))
        state.rules = Array(rules.prefix(17))
        XCTAssertNoThrow(try MonitoringSchedule.validateCapacity(for: state, at: now))
    }

    private func descriptor(_ name: String) -> MonitoringSchedule {
        MonitoringSchedule(name: "bearlock.\(name)", start: DateComponents(hour: 10), end: DateComponents(hour: 11), repeats: false)
    }
    private enum Failure: Error { case unavailable }
}
