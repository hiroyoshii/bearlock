import XCTest
@testable import BearLockCore

final class DailyAllowanceTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    func testDailyAllowanceAccepts120MinutesAndRejectsUnsupportedLimits() throws {
        let now = date("2026-11-14T12:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: now)

        XCTAssertEqual(DailyAllowancePolicy().dailyLimitMinutes, 60)
        XCTAssertNoThrow(try allowance.configure(policy(limit: 120, target: allowance.currentPolicy.targetSelection), at: now, calendar: calendar))

        for limit in [90, 150] {
            XCTAssertThrowsError(try allowance.configure(policy(limit: limit, target: allowance.currentPolicy.targetSelection), at: now, calendar: calendar)) {
                XCTAssertEqual($0 as? DailyAllowanceError, .invalidDailyLimit)
            }
        }
    }

    func testAvailableDurationsFitRemainingBudgetAndLocalDay() throws {
        let now = date("2026-11-14T23:50:00Z")
        var allowance = configuredAllowance(limit: 60, at: now)
        allowance.consumedMinutes = 55
        allowance.usageDayStart = calendar.startOfDay(for: now)

        XCTAssertEqual(allowance.availableDurations(at: now, calendar: calendar), [5])
    }

    func testCustomUnlockUsesOnlyTheRemainingAllowance() throws {
        let now = date("2026-11-14T12:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: now)
        allowance.consumedMinutes = 15
        allowance.usageDayStart = calendar.startOfDay(for: now)

        XCTAssertThrowsError(try allowance.beginGrant(minutes: 46, at: now, calendar: calendar)) {
            XCTAssertEqual($0 as? DailyAllowanceError, .insufficientMinutes)
        }
        XCTAssertThrowsError(try allowance.beginGrant(minutes: 4, at: now, calendar: calendar)) {
            XCTAssertEqual($0 as? DailyAllowanceError, .invalidDuration)
        }
        XCTAssertEqual(allowance.remainingMinutes(at: now, calendar: calendar), 45)

        let grant = try allowance.beginGrant(minutes: 45, at: now, calendar: calendar)
        XCTAssertEqual(grant.expiresAt, now.addingTimeInterval(45 * 60))
        XCTAssertEqual(allowance.remainingMinutes(at: now, calendar: calendar), 0)

        let end = now.addingTimeInterval(20 * 60)
        try allowance.endGrant(id: grant.id, at: end, calendar: calendar)
        XCTAssertEqual(allowance.remainingMinutes(at: end, calendar: calendar), 25)
    }

    func testCustomUnlockCannotExtendPastTheDailyReset() throws {
        let now = date("2026-11-14T23:32:00Z")
        var allowance = configuredAllowance(limit: 60, at: now)

        XCTAssertThrowsError(try allowance.beginGrant(minutes: 29, at: now, calendar: calendar)) {
            XCTAssertEqual($0 as? DailyAllowanceError, .insufficientMinutes)
        }
        let grant = try allowance.beginGrant(minutes: 28, at: now, calendar: calendar)
        XCTAssertEqual(grant.expiresAt, date("2026-11-15T00:00:00Z"))
    }

    func testLastGrantRemainsActiveAtZeroBalanceAndCannotBeStartedAgain() throws {
        let now = date("2026-11-14T12:00:00Z")
        var allowance = configuredAllowance(limit: 5, at: now)
        let grant = try allowance.beginGrant(minutes: 5, id: UUID(), at: now, calendar: calendar)

        XCTAssertEqual(allowance.remainingMinutes(at: now, calendar: calendar), 0)
        XCTAssertEqual(allowance.activeGrant(at: now), grant)
        XCTAssertThrowsError(try allowance.beginGrant(minutes: 5, id: UUID(), at: now.addingTimeInterval(60), calendar: calendar)) {
            XCTAssertEqual($0 as? DailyAllowanceError, .grantAlreadyActive)
        }
        XCTAssertEqual(allowance.consumedMinutes, 5)
        XCTAssertEqual(allowance.activeGrant(at: now), grant)
        XCTAssertNil(allowance.activeGrant(at: grant.expiresAt))
        XCTAssertEqual(allowance.consumedMinutes, 5, "Natural expiry does not return the reserved minutes")
    }

    func testRefundBelowMinimumIsNotAvailable() throws {
        let start = date("2026-11-14T12:00:00Z")
        for elapsed in 10...14 {
            var allowance = configuredAllowance(limit: 15, at: start)
            let grant = try allowance.beginGrant(minutes: 15, at: start, calendar: calendar)
            let now = start.addingTimeInterval(TimeInterval(elapsed * 60))
            try allowance.endGrant(id: grant.id, at: now, calendar: calendar)
            let state = LockState(dailyAllowance: allowance)

            XCTAssertEqual(allowance.remainingMinutes(at: now), 15 - elapsed)
            XCTAssertEqual(allowance.availableDurations(at: now), elapsed == 10 ? [5] : [])
            XCTAssertEqual(state.dailyAllowanceAccessState(at: now), elapsed == 10 ? .available : .exhausted)
        }
    }

    func testEndingGrantEarlyRefundsOnlyWholeUnusedMinutes() throws {
        let now = date("2026-11-14T12:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: now)
        let grant = try allowance.beginGrant(minutes: 10, id: UUID(), at: now, calendar: calendar)

        try allowance.endGrant(id: grant.id, at: now.addingTimeInterval(140), calendar: calendar)

        XCTAssertEqual(allowance.consumedMinutes, 3)
        XCTAssertNil(allowance.activeGrant(at: now.addingTimeInterval(140)))
        XCTAssertEqual(allowance.remainingMinutes(at: now.addingTimeInterval(140), calendar: calendar), 57)
    }

    func testEndingGrantWithLessThanOneWholeMinuteRemainingReturnsNothing() throws {
        let now = date("2026-11-14T12:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: now)
        let grant = try allowance.beginGrant(minutes: 5, id: UUID(), at: now, calendar: calendar)

        try allowance.endGrant(id: grant.id, at: now.addingTimeInterval(299), calendar: calendar)

        XCTAssertEqual(allowance.consumedMinutes, 5)
        XCTAssertEqual(allowance.remainingMinutes(at: now.addingTimeInterval(299), calendar: calendar), 55)
    }

    func testOldGrantIDCannotEndAnotherGrant() throws {
        let now = date("2026-11-14T12:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: now)
        let grant = try allowance.beginGrant(minutes: 5, id: UUID(), at: now, calendar: calendar)

        XCTAssertThrowsError(try allowance.endGrant(id: UUID(), at: now.addingTimeInterval(60), calendar: calendar)) {
            XCTAssertEqual($0 as? DailyAllowanceError, .invalidGrant)
        }
        XCTAssertEqual(allowance.grant, grant)
        XCTAssertEqual(allowance.consumedMinutes, 5)
    }

    func testStaleExpiryCannotStopNewGrant() throws {
        let start = date("2026-11-14T12:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: start)
        let old = try allowance.beginGrant(minutes: 5, at: start, calendar: calendar)
        let new = try allowance.beginGrant(minutes: 10, at: old.expiresAt, calendar: calendar)
        let state = LockState(dailyAllowance: allowance)
        let oldMonitor = MonitoringSchedule.allowanceExpiry(for: old)
        let newMonitor = MonitoringSchedule.allowanceExpiry(for: new)

        // Simulate end, delayed start and duplicate end for A against the snapshot containing B.
        for offset in [90.0, 91, 92] {
            let callbackTime = old.expiresAt.addingTimeInterval(offset)
            XCTAssertFalse(allowance.shouldHandleGrantExpiry(named: oldMonitor.name, at: callbackTime))
            XCTAssertFalse(allowance.shouldHandleGrantExpiry(named: newMonitor.name, at: callbackTime))
            XCTAssertNil(try state.shieldSlotDecision(named: DailyAllowanceState.shieldStoreName, at: callbackTime))
            var stopped: [String] = []
            let update = MonitoringSchedule.synchronize(desired: MonitoringSchedule.desired(for: state, at: callbackTime),
                existing: [oldMonitor, newMonitor], start: { _ in }, stop: { stopped.append($0) })
            XCTAssertTrue(stopped.isEmpty)
            XCTAssertNil(update.failure)
            XCTAssertEqual(update.obsoleteGrants, [oldMonitor.name])
        }
        let dailyStore = DailyAllowanceState.shieldStoreName
        XCTAssertNil(try state.shieldSlotDecision(named: dailyStore, at: new.expiresAt.addingTimeInterval(-0.001)))
        XCTAssertEqual(try state.shieldSlotDecision(named: dailyStore, at: new.expiresAt)?.selection,
                       allowance.currentPolicy.targetSelection)
        XCTAssertTrue(allowance.shouldHandleGrantExpiry(named: newMonitor.name, at: new.expiresAt))
    }

    func testUsageCounterRollsOverAtLocalDayBoundary() throws {
        let today = date("2026-11-14T12:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: today)
        _ = try allowance.beginGrant(minutes: 15, id: UUID(), at: today, calendar: calendar)

        let tomorrow = date("2026-11-15T00:00:00Z")
        XCTAssertEqual(allowance.remainingMinutes(at: tomorrow, calendar: calendar), 60)
        XCTAssertEqual(allowance.availableDurations(at: tomorrow, calendar: calendar), [5, 10, 15])
    }

    func testTravelKeepsTheSavedDailyBoundaryAndRemainingAllowance() throws {
        var tokyo = calendar
        tokyo.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        var taipei = calendar
        taipei.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Taipei"))
        let now = date("2026-11-14T12:00:00Z")
        let reset = date("2026-11-14T15:00:00Z")
        let policy = policy(limit: 15, target: LockTargetSelectionRef(tokenData: Data([1])))
        var allowance = DailyAllowanceState(subscriptionExpiresAt: .distantFuture)
        try allowance.configure(policy, at: now, calendar: tokyo)
        let grant = try allowance.beginGrant(minutes: 15, at: now, calendar: tokyo)
        let saved = try JSONDecoder().decode(DailyAllowanceState.self, from: JSONEncoder().encode(allowance))

        XCTAssertEqual(saved.remainingMinutes(at: grant.expiresAt, calendar: taipei), 0)
        XCTAssertEqual(saved.nextDayBoundary(at: grant.expiresAt, calendar: taipei), reset)
        XCTAssertEqual(saved.remainingMinutes(at: reset, calendar: taipei), 15)
        try allowance.endGrant(id: grant.id, at: now.addingTimeInterval(60), calendar: taipei)
        XCTAssertEqual(allowance.remainingMinutes(at: now.addingTimeInterval(60), calendar: taipei), 14)
        try allowance.configure(DailyAllowancePolicy(), at: now, calendar: taipei)
        XCTAssertEqual(allowance.pendingPolicy?.effectiveAt, reset)
        let boundary = MonitoringSchedule.desired(for: LockState(dailyAllowance: saved), at: now).first { $0.repeats }
        XCTAssertEqual(boundary?.start.timeZone, tokyo.timeZone)
    }

    func testAppliedPolicyStopsShowingAsPending() throws {
        var tokyo = calendar
        tokyo.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        var taipei = calendar
        taipei.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Taipei"))
        let before = date("2026-11-14T14:59:59Z")
        let boundary = date("2026-11-14T15:00:00Z")
        let target = LockTargetSelectionRef(displayName: "Apps", tokenData: Data([1]))
        var allowance = DailyAllowanceState(subscriptionExpiresAt: .distantFuture)
        try allowance.configure(policy(limit: 60, target: target), at: before, calendar: tokyo)
        try allowance.configure(policy(limit: 30, target: target), at: before, calendar: tokyo)

        let pending = try XCTUnwrap(allowance.upcomingPolicy(at: before))
        XCTAssertEqual(pending.effectiveAt, boundary)
        XCTAssertEqual(allowance.nextDayBoundary(at: before, calendar: taipei), boundary)
        XCTAssertEqual(taipei.component(.hour, from: pending.effectiveAt), 23)
        XCTAssertEqual(allowance.policy(at: before, calendar: taipei).dailyLimitMinutes, 60)
        XCTAssertEqual(allowance.policy(at: boundary, calendar: taipei).dailyLimitMinutes, 30)
        XCTAssertNil(allowance.upcomingPolicy(at: boundary))
        XCTAssertEqual(allowance.pendingPolicy, pending)
    }

    func testAppliedPendingPolicyStaysCurrentWhenFollowingChangeIsScheduled() throws {
        let monday = date("2026-11-16T10:00:00Z")
        let initial = policy(limit: 60, target: LockTargetSelectionRef(displayName: "A", tokenData: Data([1])))
        var allowance = DailyAllowanceState(currentPolicy: initial, subscriptionExpiresAt: .distantFuture)
        let tuesdayPolicy = policy(limit: 30, target: LockTargetSelectionRef(displayName: "B", tokenData: Data([2])))
        try allowance.configure(tuesdayPolicy, at: monday, calendar: calendar)

        let tuesday = date("2026-11-17T10:00:00Z")
        XCTAssertEqual(allowance.policy(at: tuesday, calendar: calendar), tuesdayPolicy)

        let wednesdayPolicy = policy(limit: 15, target: LockTargetSelectionRef(displayName: "C", tokenData: Data([3])))
        try allowance.configure(wednesdayPolicy, at: tuesday, calendar: calendar)

        XCTAssertEqual(allowance.policy(at: tuesday, calendar: calendar), tuesdayPolicy)
        XCTAssertEqual(allowance.policy(at: date("2026-11-18T10:00:00Z"), calendar: calendar), wednesdayPolicy)
    }

    func testGrantMonitorIncludesUnlockEvenWhenAsleepUntilNextMorning() throws {
        let now = date("2026-11-14T23:54:00Z")
        let morning = date("2026-11-15T08:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: now)
        let grant = try allowance.beginGrant(minutes: 5, at: now, calendar: calendar)
        let schedule = MonitoringSchedule.allowanceExpiry(for: grant)
        let start = try XCTUnwrap(calendar.date(from: schedule.start))
        let end = try XCTUnwrap(calendar.date(from: schedule.end))

        XCTAssertEqual(schedule.name, grant.monitoringName)
        XCTAssertLessThanOrEqual(start, now)
        XCTAssertEqual(end, grant.expiresAt)
        XCTAssertGreaterThanOrEqual(end.timeIntervalSince(start), 15 * 60)
        XCTAssertFalse(schedule.repeats)
        XCTAssertNil(try allowance.shieldTarget(at: now, calendar: calendar))
        XCTAssertTrue(allowance.shouldHandleGrantExpiry(named: schedule.name, at: morning))
        XCTAssertEqual(try allowance.shieldTarget(at: morning, calendar: calendar), allowance.currentPolicy.targetSelection)
        XCTAssertEqual(allowance.remainingMinutes(at: morning, calendar: calendar), 60)
    }

    func testFractionalExpiryKeepsEarlyCallbacksFromStoppingTheMonitor() throws {
        let now = date("2026-11-14T12:00:00Z").addingTimeInterval(0.75)
        var allowance = configuredAllowance(limit: 60, at: now)
        let grant = try allowance.beginGrant(minutes: 5, at: now, calendar: calendar)
        let schedule = MonitoringSchedule.allowanceExpiry(for: grant)
        let start = try XCTUnwrap(calendar.date(from: schedule.start))
        let end = try XCTUnwrap(calendar.date(from: schedule.end))

        XCTAssertEqual(end.timeIntervalSince(grant.expiresAt), 0.25, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(end.timeIntervalSince(start), 15 * 60)
        XCTAssertFalse(DailyAllowanceState().shouldHandleGrantExpiry(named: schedule.name, at: now))
        XCTAssertFalse(allowance.shouldHandleGrantExpiry(named: schedule.name, at: grant.expiresAt.addingTimeInterval(-0.75)))
        XCTAssertTrue(allowance.shouldHandleGrantExpiry(named: schedule.name, at: end))
        XCTAssertFalse(allowance.shouldHandleGrantExpiry(named: "old-grant", at: end))
        XCTAssertNotNil(try allowance.shieldTarget(at: end, calendar: calendar))
    }

    func testAllowanceShieldCoexistsWithRegularLockAndReturnsAfterGrantExpires() throws {
        let now = date("2026-11-14T12:00:00Z")
        let target = LockTargetSelectionRef(displayName: "Social", tokenData: Data([1]))
        var allowance = configuredAllowance(limit: 60, at: now, target: target)
        let grant = try allowance.beginGrant(minutes: 5, id: UUID(), at: now, calendar: calendar)
        var state = LockState(targetSelections: [target], dailyAllowance: allowance)
        let regular = LockRule(kind: .immediate, startsAt: now.addingTimeInterval(-60), duration: 1800,
            targetSelectionID: target.id)
        state.rules = [regular]

        XCTAssertFalse(try state.shieldSlotDecisions(at: now).contains { $0.storeName == DailyAllowanceState.shieldStoreName })
        XCTAssertTrue(try state.shieldSlotDecisions(at: now).contains { $0.storeName == regular.shieldStoreName(forOccurrenceStartingAt: regular.single!.startsAt) })

        state.dailyAllowance.grant = grant
        XCTAssertTrue(try state.shieldSlotDecisions(at: grant.expiresAt).contains { $0.storeName == DailyAllowanceState.shieldStoreName })
        XCTAssertTrue(try state.shieldSlotDecisions(at: grant.expiresAt).contains { $0.storeName == regular.shieldStoreName(forOccurrenceStartingAt: regular.single!.startsAt) })
    }

    func testNormalLockBlocksAllowanceOnlyWhenItCoversTheSameTarget() throws {
        let now = date("2026-11-14T12:00:00Z")
        let dailyTarget = LockTargetSelectionRef(displayName: "Social", tokenData: Data([1]))
        let otherTarget = LockTargetSelectionRef(displayName: "Work", tokenData: Data([2]))
        let allowance = configuredAllowance(limit: 60, at: now, target: dailyTarget)
        let sameTargetRule = LockRule(kind: .immediate, startsAt: now.addingTimeInterval(-60), duration: 1800,
            targetSelectionID: dailyTarget.id)
        let otherTargetRule = LockRule(kind: .immediate, startsAt: now.addingTimeInterval(-60), duration: 1800,
            targetSelectionID: otherTarget.id)
        let blockedState = LockState(targetSelections: [dailyTarget], rules: [sameTargetRule], dailyAllowance: allowance)
        var availableState = LockState(targetSelections: [dailyTarget, otherTarget], rules: [otherTargetRule], dailyAllowance: allowance)

        XCTAssertNotNil(blockedState.activeNormalLockBlockingDailyAllowance(at: now))
        XCTAssertNil(availableState.activeNormalLockBlockingDailyAllowance(at: now))
        let grant = try availableState.dailyAllowance.beginGrant(minutes: 5, at: now, calendar: calendar)
        XCTAssertEqual(availableState.dailyAllowanceAccessState(at: now), .temporarilyUnlocked(grant))
        XCTAssertEqual(try availableState.shieldSlotDecisions(at: now).map(\.selection), [otherTarget])
    }

    func testAllowanceRunsEveryDayEvenWhenLegacyPolicyStoredWeekdays() throws {
        let now = date("2026-11-14T12:00:00Z")
        let target = LockTargetSelectionRef(displayName: "Social", tokenData: Data([1]))
        let policy = DailyAllowancePolicy(isEnabled: true, targetSelection: target, dailyLimitMinutes: 60)
        var encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(policy)) as? [String: Any])
        encoded["weekdays"] = ["monday"]
        let legacyData = try JSONSerialization.data(withJSONObject: encoded)
        let decoded = try JSONDecoder().decode(DailyAllowancePolicy.self, from: legacyData)
        var state = LockState(dailyAllowance: DailyAllowanceState(currentPolicy: decoded, subscriptionExpiresAt: .distantFuture))
        XCTAssertEqual(state.dailyAllowanceAccessState(at: now), .available)
        let savedAgain = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        XCTAssertNil(savedAgain["weekdays"])

        state.dailyAllowance.consumedMinutes = 60
        state.dailyAllowance.usageDayStart = Calendar.current.startOfDay(for: now)
        XCTAssertEqual(state.dailyAllowanceAccessState(at: now), .exhausted)

        state.dailyAllowance.consumedMinutes = 55
        let grant = try state.dailyAllowance.beginGrant(minutes: 5, id: UUID(), at: now, calendar: calendar)
        XCTAssertEqual(state.dailyAllowanceAccessState(at: now), .temporarilyUnlocked(grant))
    }

    func testDailyAllowanceStopsAndResumesTomorrowWithoutChangingTodayUsage() throws {
        let now = date("2026-11-14T12:00:00Z")
        let original = configuredAllowance(limit: 60, at: now)
        var allowance = original
        allowance.consumedMinutes = 20

        try allowance.configure(DailyAllowancePolicy(isEnabled: false, targetSelection: original.currentPolicy.targetSelection, dailyLimitMinutes: 60), at: now, calendar: calendar)

        XCTAssertTrue(allowance.policy(at: now, calendar: calendar).isEnabled)
        XCTAssertEqual(allowance.consumedMinutes, 20)
        let tomorrow = date("2026-11-15T00:00:00Z")
        XCTAssertFalse(allowance.policy(at: tomorrow, calendar: calendar).isEnabled)

        try allowance.configure(DailyAllowancePolicy(isEnabled: true, targetSelection: original.currentPolicy.targetSelection, dailyLimitMinutes: 60), at: tomorrow, calendar: calendar)

        XCTAssertFalse(allowance.policy(at: tomorrow, calendar: calendar).isEnabled)
        XCTAssertTrue(allowance.policy(at: date("2026-11-16T00:00:00Z"), calendar: calendar).isEnabled)
        XCTAssertEqual(allowance.consumedMinutes, 20)
    }

    func testAllowanceClosesRequestsWhenFewerThanFiveMinutesRemainInDay() {
        let today = Calendar.current.startOfDay(for: Date())
        let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        let now = dayEnd.addingTimeInterval(-4 * 60)
        let allowance = configuredAllowance(limit: 60, at: now)
        let state = LockState(dailyAllowance: allowance)

        XCTAssertEqual(state.dailyAllowanceAccessState(at: now), .dayBoundaryTooClose)
        XCTAssertTrue(allowance.availableDurations(at: now).isEmpty)
        XCTAssertEqual(allowance.remainingMinutes(at: now, calendar: calendar), 60)
    }

    func testRollbackDoesNotRestoreAnUnlockOrResetConsumption() throws {
        let now = date("2026-11-14T12:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: now)
        let grant = try allowance.beginGrant(minutes: 10, at: now, calendar: calendar)
        XCTAssertNil(allowance.activeGrant(at: now.addingTimeInterval(-1)))
        XCTAssertThrowsError(try allowance.endGrant(id: grant.id, at: now.addingTimeInterval(-1), calendar: calendar))
        try allowance.endGrant(id: grant.id, at: now.addingTimeInterval(140), calendar: calendar)
        XCTAssertNil(allowance.activeGrant(at: now))
        XCTAssertThrowsError(try allowance.endGrant(id: grant.id, at: now, calendar: calendar))
        let yesterday = now.addingTimeInterval(-86400)
        XCTAssertEqual(allowance.remainingMinutes(at: yesterday, calendar: calendar), 57)
        _ = try allowance.beginGrant(minutes: 5, at: yesterday, calendar: calendar)
        XCTAssertEqual(allowance.remainingMinutes(at: yesterday, calendar: calendar), 52)
        XCTAssertEqual(allowance.remainingMinutes(at: now, calendar: calendar), 60)
    }

    func testOvernightExpiryOnlyPausesDailyUntilRenewed() async throws {
        let start = date("2026-11-14T23:54:00Z")
        let expiry = date("2026-11-15T02:00:00Z")
        let morning = date("2026-11-15T08:00:00Z")
        let cutoff = date("2026-11-15T14:00:00Z")
        var allowance = configuredAllowance(limit: 60, at: start)
        let target = try XCTUnwrap(allowance.currentPolicy.targetSelection)
        _ = try allowance.beginGrant(minutes: 5, at: start, calendar: calendar)
        let normal = LockRule(kind: .fixedDateTime, startsAt: morning, duration: 3600, targetSelectionID: target.id)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repository = JSONFileLockRepository(fileURL: url)
        try repository.save(LockState(targetSelections: [target], rules: [normal], dailyAllowance: allowance))
        let store = LockStore(repository: repository)
        try await store.setDailyAllowanceSubscriptionExpiry(expiry, calendar: calendar)
        XCTAssertFalse(MonitoringSchedule.desired(for: try repository.load(), at: morning)
            .contains { $0.name.hasPrefix("bearlock.daily.") })
        _ = try await store.snapshot(at: morning)
        let released = try repository.load()
        XCTAssertEqual(try released.shieldSlotDecisions(at: morning).map(\.storeName), normal.shieldStoreNames)
        XCTAssertEqual(released.dailyAllowance.currentPolicy, allowance.currentPolicy)
        XCTAssertEqual(released.dailyAllowance.consumedMinutes, 5)
        try await store.setDailyAllowanceSubscriptionExpiry(cutoff)
        let renewed = try repository.load()
        XCTAssertEqual(try renewed.shieldSlotDecisions(at: morning).count, 2)
        XCTAssertNil(try renewed.dailyAllowance.shieldTarget(at: cutoff))
        XCTAssertNil(renewed.dailyAllowance.activeGrant(at: start))
        try await store.setDailyAllowanceSubscriptionExpiry(nil)
        XCTAssertNil(try repository.load().dailyAllowance.shieldTarget(at: morning))
    }

    func testSubscriptionExpiryPausesOnlyDailyShieldsAndPreservesConfiguration() throws {
        let now = date("2026-11-14T12:00:00Z")
        let expiry = now.addingTimeInterval(6 * 60)
        var allowance = configuredAllowance(limit: 60, at: now)
        allowance.subscriptionExpiresAt = expiry
        let target = try XCTUnwrap(allowance.currentPolicy.targetSelection)
        let regular = LockRule(kind: .immediate, startsAt: now, duration: 3600, targetSelectionID: target.id)
        var state = LockState(targetSelections: [target], rules: [regular], dailyAllowance: allowance)

        XCTAssertEqual(try state.shieldSlotDecisions(at: now).count, 2)
        let schedule = try XCTUnwrap(MonitoringSchedule.desired(for: state, at: now).first {
            $0.name.hasPrefix(MonitoringSchedule.subscriptionExpiryPrefix)
        })
        XCTAssertEqual(Calendar.current.date(from: schedule.start), expiry)
        XCTAssertEqual(try state.shieldSlotDecisions(at: expiry).map(\.storeName), regular.shieldStoreNames)
        XCTAssertEqual(state.dailyAllowanceAccessState(at: expiry), .subscriptionRequired)
        XCTAssertEqual(state.dailyAllowance.policyForEditing(at: expiry), allowance.currentPolicy)
        XCTAssertThrowsError(try state.dailyAllowance.configure(allowance.currentPolicy, at: expiry)) {
            XCTAssertEqual($0 as? DailyAllowanceError, .subscriptionRequired)
        }

        state.dailyAllowance.subscriptionExpiresAt = expiry.addingTimeInterval(86_400)
        XCTAssertEqual(try state.shieldSlotDecisions(at: expiry).count, 2)
        let renewedSchedule = try XCTUnwrap(MonitoringSchedule.desired(for: state, at: expiry).first {
            $0.name.hasPrefix(MonitoringSchedule.subscriptionExpiryPrefix)
        })
        XCTAssertNotEqual(renewedSchedule.name, schedule.name)
        var stopped: [String] = []
        var started: [MonitoringSchedule] = []
        let update = MonitoringSchedule.synchronize(desired: [renewedSchedule], existing: [schedule],
            start: { started.append($0) }, stop: { stopped.append($0) })
        XCTAssertNil(update.failure)
        XCTAssertEqual(stopped, [schedule.name])
        XCTAssertEqual(started, [renewedSchedule])
    }

    private func configuredAllowance(limit: Int, at now: Date, target: LockTargetSelectionRef? = nil) -> DailyAllowanceState {
        DailyAllowanceState(currentPolicy: policy(limit: limit, target: target ?? LockTargetSelectionRef(displayName: "Social", tokenData: Data([1]))),
            usageDayStart: calendar.startOfDay(for: now), subscriptionExpiresAt: .distantFuture)
    }

    private func policy(limit: Int, target: LockTargetSelectionRef?) -> DailyAllowancePolicy {
        DailyAllowancePolicy(isEnabled: true, targetSelection: target, dailyLimitMinutes: limit)
    }

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
}
