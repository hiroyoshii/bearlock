import XCTest
@testable import BearLockCore

final class WakePolicyTests: XCTestCase {
    func testProductionWakeClockIsSampledAfterFreshRepositoryRead() async throws {
        for cancel in [false, true] {
            let start = Date().addingTimeInterval(-60)
            let rule = LockRule(kind: .immediate, startsAt: start, duration: 7200, targetSelectionID: UUID())
            let lock = ActiveLock(id: rule.id, startedAt: start, endsAt: rule.single!.endsAt,
                                  targetSelectionID: rule.targetSelectionID)
            let repository = WakeMemoryRepository(state: LockState(rules: [rule]))
            repository.beforeLoad = {
                repository.beforeLoad = nil
                let boundary = Date().addingTimeInterval(0.05)
                if cancel {
                    repository.state.wakeState.requests = [WakeRequest(ruleID: rule.id,
                        occurrenceStartedAt: start, requestedAt: start, wakesAt: boundary)]
                } else {
                    repository.state.rules[0].schedule = .single(SingleLockSchedule(kind: .immediate,
                        startsAt: start, duration: boundary.addingTimeInterval(WakePolicy.freeDelay).timeIntervalSince(start)))
                }
                // Force a deadline crossing during load, independently of actor/task scheduling before load.
                Thread.sleep(forTimeInterval: 0.1)
            }
            let store = LockStore(repository: repository)
            do {
                if cancel { try await store.cancelFreeWake(for: lock) }
                else { _ = try await store.scheduleFreeWake(for: lock) }
                XCTFail("Must revalidate using time after the repository read")
            } catch {
                XCTAssertEqual(error as? WakeError, cancel ? .activeLockNotFound : .freeWakeUnavailable)
            }
            XCTAssertEqual(repository.state.wakeState.requests.isEmpty, !cancel)
        }
    }

    func testFreeWakeRevalidatesDisabledOrDeletedRuleWithoutTouchingOtherLocks() async throws {
        let now = date("2026-09-20T01:00:00Z")
        let rule = LockRule(kind: .immediate, startsAt: now, duration: 7200, targetSelectionID: UUID())
        let confirmed = ActiveLock(id: rule.id, startedAt: now, endsAt: now.addingTimeInterval(7200),
                                   targetSelectionID: rule.targetSelectionID)
        for deletion in [false, true] {
            var changed = rule
            if deletion { changed.scheduledDeletionAt = now } else { changed.status = .disabled }
            let request = WakeRequest(ruleID: rule.id, occurrenceStartedAt: now, requestedAt: now,
                                      wakesAt: now.addingTimeInterval(1800))
            let original = LockState(rules: [changed], wakeState: WakeState(requests: [request]))
            let repository = WakeMemoryRepository(state: original)
            let store = LockStore(repository: repository)
            do { _ = try await store.scheduleFreeWake(for: confirmed, at: now); XCTFail("Expected stale occurrence rejection") }
            catch { XCTAssertEqual(error as? WakeError, .activeLockNotFound) }
            do { try await store.cancelFreeWake(for: confirmed, at: now); XCTFail("Expected stale occurrence rejection") }
            catch { XCTAssertEqual(error as? WakeError, .activeLockNotFound) }
            XCTAssertEqual(repository.state, original)
        }
    }

    func testFreeWakeKeepsLockUntilThirtyMinuteDeadline() async throws {
        let now = date("2026-09-20T01:00:00Z")
        let rule = LockRule(kind: .immediate, startsAt: now.addingTimeInterval(-60), duration: 7200,
            targetSelectionID: UUID())
        let repository = WakeMemoryRepository(state: LockState(rules: [rule]))
        let store = LockStore(repository: repository)
        let active = try XCTUnwrap(repository.state.activeLockForDisplay(at: now))

        let request = try await store.scheduleFreeWake(for: active, at: now)

        XCTAssertEqual(request.wakesAt, now.addingTimeInterval(30 * 60))
        let display = try XCTUnwrap(repository.state.activeLockForDisplay(at: now))
        XCTAssertEqual(display.endsAt, request.wakesAt)
        XCTAssertEqual(display.remainingTime(at: now), 30 * 60)
        XCTAssertEqual(repository.state.displayInterval(for: rule, at: now)?.end, request.wakesAt)
        XCTAssertEqual(repository.state.rules.first?.single?.endsAt, rule.single?.endsAt)
        XCTAssertNotNil(repository.state.activeLockForDisplay(at: request.wakesAt.addingTimeInterval(-1)))
        XCTAssertNil(repository.state.activeLockForDisplay(at: request.wakesAt))
        XCTAssertTrue(try repository.state.shieldSlotDecisions(at: request.wakesAt).isEmpty)
        XCTAssertEqual(MonitoringSchedule.desired(for: repository.state, at: now).filter {
            $0.name.hasPrefix("bearlock.wake.")
        }.count, 1)
    }

    func testRewindPreservesOneShotAndOccurrenceWake() async throws {
        let began = date("2026-09-20T01:00:00Z")
        let requestedAt = began.addingTimeInterval(1800)
        let target = LockTargetSelectionRef(displayName: "Apps")
        let single = LockRule(kind: .immediate, startsAt: began, duration: 7200, targetSelectionID: target.id)
        let recurrence = RecurrenceRule(weekdays: [.sunday], startsAt: TimeOfDay(hour: 1, minute: 0),
            endsAt: TimeOfDay(hour: 3, minute: 0), timeZoneIdentifier: "UTC")
        let recurring = LockRule(recurrence: recurrence, targetSelectionID: target.id)
        for rule in [single, recurring] {
            let repository = WakeMemoryRepository(state: LockState(targetSelections: [target], rules: [rule]))
            let store = LockStore(repository: repository)
            let active = try XCTUnwrap(repository.state.activeLockForDisplay(at: requestedAt))
            let wake = try await store.scheduleFreeWake(for: active, at: requestedAt)
            _ = try await store.snapshot(at: began.addingTimeInterval(10800))

            let beforeWake = wake.wakesAt.addingTimeInterval(-1)
            let rewound = try await store.snapshot(at: beforeWake)
            XCTAssertEqual(try rewound.shieldSlotDecisions(at: beforeWake).count, 1)
            XCTAssertTrue(try rewound.shieldSlotDecisions(at: wake.wakesAt).isEmpty)
            if rule.recurrence != nil {
                XCTAssertEqual(try rewound.shieldSlotDecisions(at: wake.wakesAt.addingTimeInterval(7 * 86400)).count, 1)
            }
        }
    }

    func testFreeWakeCanBeCancelledAndIsUnavailableInsideThirtyMinutes() async throws {
        let now = date("2026-09-20T01:00:00Z")
        let rule = LockRule(kind: .immediate, startsAt: now.addingTimeInterval(-60), duration: 7200,
            targetSelectionID: UUID())
        let target = LockTargetSelectionRef(id: rule.targetSelectionID, displayName: "Apps")
        let repository = WakeMemoryRepository(state: LockState(targetSelections: [target], rules: [rule]))
        let store = LockStore(repository: repository)
        let active = try XCTUnwrap(repository.state.activeLockForDisplay(at: now))
        let wake = try await store.scheduleFreeWake(for: active, at: now)
        try await store.cancelFreeWake(for: active, at: now.addingTimeInterval(10))
        XCTAssertTrue(repository.state.wakeState.requests.isEmpty)
        XCTAssertEqual(repository.state.activeLockForDisplay(at: now.addingTimeInterval(10))?.endsAt, rule.single?.endsAt)
        XCTAssertEqual(repository.state.displayInterval(for: rule, at: now.addingTimeInterval(10))?.end, rule.single?.endsAt)

        for _ in 0..<2 {
            XCTAssertEqual(try repository.state.shieldSlotDecisions(at: wake.wakesAt).count, 1)
        }
        XCTAssertTrue(try repository.state.shieldSlotDecisions(at: active.endsAt).isEmpty)

        let nearEnd = rule.single!.endsAt.addingTimeInterval(-WakePolicy.freeDelay)
        do {
            _ = try await store.scheduleFreeWake(for: active, at: nearEnd)
            XCTFail("Expected free wake to be unavailable")
        } catch {
            XCTAssertEqual(error as? WakeError, .freeWakeUnavailable)
        }
    }

    func testDisplaySelectsLatestEffectiveEndAndRetainsWokenScheduleInterval() throws {
        let now = date("2026-09-20T01:00:00Z")
        let target = UUID()
        let longer = LockRule(kind: .delayed, startsAt: now, duration: 7200, targetSelectionID: target)
        let shorter = LockRule(kind: .delayed, startsAt: now, duration: 3600, targetSelectionID: target)
        let request = WakeRequest(ruleID: longer.id, occurrenceStartedAt: now, requestedAt: now,
                                  wakesAt: now.addingTimeInterval(1800))
        let state = LockState(rules: [longer, shorter], wakeState: WakeState(requests: [request]))
        // Legacy overlapping rules are still evaluated; a display must use the latest actual deadline.
        XCTAssertEqual(state.activeLockForDisplay(at: now)?.id, shorter.id)
        XCTAssertEqual(state.activeLockForDisplay(at: now)?.endsAt, shorter.single?.endsAt)
        let afterWake = now.addingTimeInterval(1800)
        XCTAssertFalse(state.activeLocks(at: afterWake).contains { $0.id == longer.id })
        XCTAssertEqual(state.displayInterval(for: longer, at: afterWake)?.end, request.wakesAt)
        XCTAssertEqual(state.rules.first?.single?.endsAt, now.addingTimeInterval(7200))
    }

    func testFreeWakeAllowsRelockingAfterWakeWithoutRemovingRecurringRule() async throws {
        let now = date("2026-09-20T01:00:00Z")
        let recurrence = RecurrenceRule(
            weekdays: Set(Weekday.allCases),
            startsAt: TimeOfDay(hour: 1, minute: 0),
            endsAt: TimeOfDay(hour: 3, minute: 0),
            timeZoneIdentifier: "UTC"
        )
        let recurring = LockRule(recurrence: recurrence, targetSelectionID: UUID())
        let repository = WakeMemoryRepository(state: LockState(rules: [recurring]))
        let store = LockStore(repository: repository)
        let active = try XCTUnwrap(repository.state.activeLockForDisplay(at: now))

        let wake = try await store.scheduleFreeWake(for: active, at: now)
        do {
            _ = try await store.createRule(
                .now(duration: 10 * 60, targetSelectionID: UUID()),
                now: wake.wakesAt.addingTimeInterval(-1)
            )
            XCTFail("Relock must remain unavailable before the wake deadline")
        } catch {
            XCTAssertEqual(error as? LockValidationError, .overlappingLock)
        }
        let relock = try await store.createRule(
            .now(duration: 10 * 60, targetSelectionID: UUID()),
            now: wake.wakesAt
        )

        XCTAssertNoThrow(try repository.state.validateEditable(recurring, at: wake.wakesAt))
        XCTAssertEqual(repository.state.rules.first, recurring)
        XCTAssertEqual(repository.state.activeLockForDisplay(at: wake.wakesAt)?.id, relock.id)
        XCTAssertEqual(repository.state.activeLockForDisplay(at: now.addingTimeInterval(24 * 60 * 60))?.id, recurring.id)
    }

    func testRecurringEditingUsesWakeDeadlineAndCancellationRestoresOriginalEnd() async throws {
        let now = date("2026-09-20T01:00:00Z")
        let recurring = LockRule(recurrence: RecurrenceRule(
            weekdays: Set(Weekday.allCases),
            startsAt: TimeOfDay(hour: 1, minute: 0),
            endsAt: TimeOfDay(hour: 3, minute: 0),
            timeZoneIdentifier: "UTC"
        ), targetSelectionID: UUID())
        let repository = WakeMemoryRepository(state: LockState(rules: [recurring]))
        let store = LockStore(repository: repository)
        let active = try XCTUnwrap(repository.state.activeLockForDisplay(at: now))
        let wake = try await store.scheduleFreeWake(for: active, at: now)

        XCTAssertThrowsError(try repository.state.validateEditable(recurring, at: wake.wakesAt.addingTimeInterval(-1))) {
            XCTAssertEqual($0 as? LockValidationError, .activeLockIsImmutable)
        }
        // The original occurrence still exists, but must not disable the editor after wake.
        XCTAssertNotNil(recurring.occurrence(containing: wake.wakesAt))
        XCTAssertNoThrow(try repository.state.validateEditable(recurring, at: wake.wakesAt))
        XCTAssertNoThrow(try repository.state.validateEditable(recurring, at: active.endsAt.addingTimeInterval(-1)))
        XCTAssertThrowsError(try repository.state.validateEditable(recurring, at: now.addingTimeInterval(24 * 60 * 60)))

        try await store.cancelFreeWake(for: active, at: wake.wakesAt.addingTimeInterval(-1))
        XCTAssertThrowsError(try repository.state.validateEditable(recurring, at: wake.wakesAt))
        XCTAssertNoThrow(try repository.state.validateEditable(recurring, at: active.endsAt))
    }

    func testWakeDoesNotCancelScheduledRecurringDeletion() async throws {
        let now = date("2026-09-20T01:00:00Z")
        let recurrence = RecurrenceRule(
            weekdays: Set(Weekday.allCases),
            startsAt: TimeOfDay(hour: 1, minute: 0),
            endsAt: TimeOfDay(hour: 3, minute: 0),
            timeZoneIdentifier: "UTC"
        )
        let recurring = LockRule(recurrence: recurrence, targetSelectionID: UUID())
        let repository = WakeMemoryRepository(state: LockState(rules: [recurring]))
        let store = LockStore(repository: repository)
        let active = try XCTUnwrap(repository.state.activeLockForDisplay(at: now))

        try await store.deleteRule(id: recurring.id, now: now)
        let wake = try await store.scheduleFreeWake(for: active, at: now)

        XCTAssertEqual(repository.state.rules.first?.scheduledDeletionAt, active.endsAt)
        XCTAssertNil(repository.state.activeLockForDisplay(at: wake.wakesAt))
        XCTAssertNil(repository.state.activeLockForDisplay(at: now.addingTimeInterval(24 * 60 * 60)))
    }

    private func date(_ string: String) -> Date {
        ISO8601DateFormatter().date(from: string)!
    }
}

final class WakeMemoryRepository: LockRepository, @unchecked Sendable {
    var state: LockState
    var beforeLoad: (() -> Void)?
    init(state: LockState) { self.state = state }
    func load() throws -> LockState { beforeLoad?(); return state }
    func save(_ state: LockState) throws { self.state = state }
}
