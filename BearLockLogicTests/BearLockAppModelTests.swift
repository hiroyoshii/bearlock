import BearLockCore
import DeviceActivity
import FamilyControls
import XCTest

@MainActor
final class BearLockAppModelTests: XCTestCase {
    func testGrantMonitoringIntervalIsAlreadyActiveWhenUnlocking() throws {
        let now = Date()
        for minutes in [5, 15, 120] {
            let grant = DailyAllowanceGrant(id: UUID(), durationMinutes: minutes,
                                            expiresAt: now.addingTimeInterval(TimeInterval(minutes * 60)))
            let schedule = MonitoringSchedule.allowanceExpiry(for: grant)
            let activity = DeviceActivitySchedule(intervalStart: schedule.start, intervalEnd: schedule.end,
                                                  repeats: schedule.repeats)
            let interval = try XCTUnwrap(activity.nextInterval)
            XCTAssertTrue(interval.contains(now))
            XCTAssertGreaterThanOrEqual(interval.end, grant.expiresAt)
            XCTAssertLessThan(interval.end.timeIntervalSince(grant.expiresAt), 1)
        }
    }

    func testLateShieldCallbackReadsTheLatestReleaseAndDoesNotReplaceCorruptData() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let repository = JSONFileLockRepository(fileURL: url)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.appendingPathExtension("corrupt.json"))
        }
        let now = Date()
        let allowance = DailyAllowanceState(currentPolicy: .init(isEnabled: true,
            targetSelection: LockTargetSelectionRef(tokenData: Data([1]))),
            subscriptionExpiresAt: now.addingTimeInterval(60))
        try repository.save(LockState(dailyAllowance: allowance))
        let controller = ManagedSettingsShieldController.self
        XCTAssertNotNil(try controller.withLatestState(at: url) { try $0.dailyAllowance.shieldTarget(at: now) })
        try repository.save(LockState())
        XCTAssertNil(try controller.withLatestState(at: url) { try $0.dailyAllowance.shieldTarget(at: now) })
        try Data([0xff]).write(to: url)
        XCTAssertThrowsError(try controller.withLatestState(at: url) { _ in XCTFail("Unexpected shield write") })
        XCTAssertEqual(try Data(contentsOf: url), Data([0xff]))
    }

    func testBadTokenDoesNotPreventIndependentApplyAndClear() throws {
        let now = Date()
        let corrupt = LockTargetSelectionRef(displayName: "Corrupt", tokenData: Data([0xff]))
        let valid = LockTargetSelectionRef(displayName: "Valid", tokenData: Data([1]))
        let badRule = LockRule(kind: .immediate, startsAt: now, duration: 900, targetSelectionID: corrupt.id)
        let expired = LockRule(kind: .immediate, startsAt: now.addingTimeInterval(-900), duration: 900,
                               targetSelectionID: valid.id)
        let allowance = DailyAllowanceState(currentPolicy: DailyAllowancePolicy(isEnabled: true, targetSelection: valid),
                                            subscriptionExpiresAt: .distantFuture)
        let state = LockState(targetSelections: [corrupt, valid], rules: [badRule, expired], dailyAllowance: allowance)
        let expiredName = try XCTUnwrap(expired.shieldStoreNames.first)
        let controller = ManagedSettingsShieldController { reference in
            if reference == valid { return FamilyActivitySelection() }
            return try reference.decodedSelection()
        }

        for existingNames: Set<String>? in [nil, [expiredName]] {
            var writes: [String] = []
            XCTAssertThrowsError(try controller.reconcile(state: state, at: now, existingStoreNames: existingNames,
                write: { name, selection in
                    writes.append(selection == nil ? "Clear \(name)" : "Apply \(name)")
                }))
            XCTAssertEqual(writes, ["Apply \(DailyAllowanceState.shieldStoreName)", "Clear \(expiredName)"])
        }
    }

    func testStoppingDailyAllowanceKeepsTargetAndSchedulesStopForTomorrow() async throws {
        let h = try Harness()
        var target = h.target
        target.tokenData = Data([1])
        h.repository.state.targetSelections = [target]
        h.repository.state.dailyAllowance = DailyAllowanceState(currentPolicy: DailyAllowancePolicy(
            isEnabled: true, targetSelection: target, dailyLimitMinutes: 60
        ), subscriptionExpiresAt: .distantFuture)
        await h.model.refresh()
        var stoppedPolicy = h.repository.state.dailyAllowance.currentPolicy
        stoppedPolicy.isEnabled = false

        let result = await h.model.saveDailyAllowancePolicy(stoppedPolicy, selection: FamilyActivitySelection())

        XCTAssertTrue(result.isSaved)
        XCTAssertTrue(h.repository.state.dailyAllowance.policy(at: Date()).isEnabled)
        XCTAssertEqual(h.repository.state.dailyAllowance.pendingPolicy?.policy.targetSelection, target)
        XCTAssertFalse(h.repository.state.dailyAllowance.pendingPolicy?.policy.isEnabled ?? true)
        XCTAssertTrue(h.repository.state.dailyAllowance.isConfigured)
    }

    func testGrantReflectionRetryDoesNotDebitTwice() async throws {
        let h = try Harness()
        var target = h.target
        target.tokenData = Data([1])
        h.repository.state.targetSelections = [target]
        h.repository.state.dailyAllowance = DailyAllowanceState(currentPolicy: DailyAllowancePolicy(
            isEnabled: true, targetSelection: target, dailyLimitMinutes: 60
        ), subscriptionExpiresAt: .distantFuture)
        await h.model.refresh()
        let original = h.repository.state.dailyAllowance
        let shieldCalls = h.shield.calls

        for throwsRegistrationError in [false, true] {
            h.schedule.fail = throwsRegistrationError
            h.schedule.registerReturnsFalse = !throwsRegistrationError
            let rejected = await h.model.beginDailyAllowanceGrant(minutes: 5)
            XCTAssertEqual(rejected, .rejected)
            XCTAssertEqual(h.repository.state.dailyAllowance, original)
            XCTAssertEqual(h.model.lockState.dailyAllowance, original)
            XCTAssertEqual(h.shield.calls, shieldCalls)
            XCTAssertTrue(h.schedule.stoppedNames.isEmpty)
            XCTAssertFalse(h.model.isUpdatingLock)
        }

        h.schedule.fail = false
        h.schedule.registerReturnsFalse = false
        h.repository.failWrite = true
        let rejected = await h.model.beginDailyAllowanceGrant(minutes: 5)
        XCTAssertEqual(rejected, .rejected)
        XCTAssertEqual(h.repository.state.dailyAllowance, original)
        XCTAssertEqual(h.shield.calls, shieldCalls)
        XCTAssertEqual(h.schedule.stoppedNames, Array(h.schedule.registeredNames.suffix(1)))
        XCTAssertFalse(h.model.isUpdatingLock)

        h.repository.failWrite = false
        h.shield.fail = true
        let outcome = await h.model.beginDailyAllowanceGrant(minutes: 5)
        XCTAssertEqual(outcome, .savedNeedsReflection)
        XCTAssertTrue(h.model.monitoringUpdateFailed)
        let saved = h.repository.state.dailyAllowance
        let grant = try XCTUnwrap(saved.grant)
        XCTAssertEqual(saved.remainingMinutes(at: Date()), 55)
        XCTAssertEqual(h.schedule.registeredNames.last, grant.monitoringName)
        let registered = h.schedule.registeredNames
        let writes = h.repository.writes

        h.shield.fail = false
        await h.model.refresh()
        XCTAssertFalse(h.model.monitoringUpdateFailed)
        XCTAssertEqual(h.model.lockState.dailyAllowance.grant, grant)
        XCTAssertEqual(h.repository.state.dailyAllowance, saved)
        XCTAssertEqual(h.repository.writes, writes)
        XCTAssertEqual(h.schedule.registeredNames, registered)
        XCTAssertEqual(h.shield.selections, [], "The saved grant keeps the daily shield off")
    }

    func testEndingDailyAllowanceGrantSaveFailureDoesNotRefundOrEndGrant() async throws {
        let h = try Harness()
        var target = h.target
        target.tokenData = Data([1])
        let now = Date()
        let grant = DailyAllowanceGrant(id: UUID(), durationMinutes: 10, expiresAt: now.addingTimeInterval(600))
        var allowance = DailyAllowanceState(currentPolicy: DailyAllowancePolicy(
            isEnabled: true, targetSelection: target, dailyLimitMinutes: 60
        ), subscriptionExpiresAt: .distantFuture)
        allowance.usageDayStart = Calendar.current.startOfDay(for: now)
        allowance.consumedMinutes = 10
        allowance.grant = grant
        h.repository.state.targetSelections = [target]
        h.repository.state.dailyAllowance = allowance
        await h.model.refresh()
        h.repository.failWrite = true

        let result = await h.model.endDailyAllowanceGrant(id: grant.id)

        XCTAssertEqual(result, .rejected)
        XCTAssertEqual(h.repository.state.dailyAllowance, allowance)
        XCTAssertEqual(h.model.lockState.dailyAllowance, allowance)
        XCTAssertFalse(h.model.isUpdatingLock)
    }

    func testEarlyEndKeepsExpiryUntilRelockSucceeds() async throws {
        let h = try Harness()
        let target = LockTargetSelectionRef(tokenData: Data([1]))
        let now = Date()
        let grant = DailyAllowanceGrant(id: UUID(), durationMinutes: 10, expiresAt: now.addingTimeInterval(480))
        h.repository.state.dailyAllowance = DailyAllowanceState(
            currentPolicy: DailyAllowancePolicy(isEnabled: true, targetSelection: target),
            usageDayStart: Calendar.current.startOfDay(for: now), consumedMinutes: 10,
            grant: grant, subscriptionExpiresAt: .distantFuture)
        await h.model.refresh()
        XCTAssertTrue(h.schedule.monitors.contains { $0.name == grant.monitoringName })
        h.shield.fail = true
        let outcome = await h.model.endDailyAllowanceGrant(id: grant.id)
        XCTAssertEqual(outcome, .savedNeedsReflection)
        let saved = h.repository.state.dailyAllowance
        XCTAssertNil(saved.activeGrant(at: Date()))
        await h.model.refresh()
        XCTAssertTrue(h.schedule.monitors.contains { $0.name == grant.monitoringName })
        h.shield.fail = false
        await h.model.refresh()
        XCTAssertEqual(h.shield.selections, [target])
        XCTAssertFalse(h.schedule.monitors.contains { $0.name == grant.monitoringName })
        XCTAssertEqual(h.repository.state.dailyAllowance, saved)
    }

    func testExpiryClearsDailyEvenIfMonitoringFails() async throws {
        let h = try Harness()
        let target = LockTargetSelectionRef(tokenData: Data([1]))
        h.repository.state.dailyAllowance.currentPolicy = DailyAllowancePolicy(isEnabled: true, targetSelection: target)
        await h.model.refresh()
        h.schedule.fail = true
        _ = await h.model.updateUsageLimitsSubscription(expiresAt: Date().addingTimeInterval(-600))
        XCTAssertEqual(h.shield.selections, [])
        XCTAssertTrue(h.model.monitoringUpdateFailed)
    }

    func testExpiredGrantStillRelocksWithReadOnlySchedules() async throws {
        let h = try Harness()
        let target = LockTargetSelectionRef(tokenData: Data([1]))
        h.repository.state.dailyAllowance = DailyAllowanceState(
            currentPolicy: .init(isEnabled: true, targetSelection: target),
            grant: .init(id: UUID(), durationMinutes: 5, expiresAt: Date().addingTimeInterval(-60)),
            subscriptionExpiresAt: .distantFuture)
        h.repository.failWrite = true
        await h.model.refresh()
        XCTAssertEqual(h.model.readStatus, .loaded)
        XCTAssertEqual(h.shield.selections, [target])
        XCTAssertNil(h.model.lockState.dailyAllowance.grant)
        h.repository.failWrite = false
        await h.model.refresh()
        XCTAssertNil(h.repository.state.dailyAllowance.grant)
    }

    func testRevocationSurvivesReadOnlyScheduleAndExtensionReload() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "state.json")
        let repository = JSONFileLockRepository(fileURL: url)
        let target = LockTargetSelectionRef(tokenData: Data([1]))
        let normal = LockRule(kind: .immediate, startsAt: Date().addingTimeInterval(-5), duration: 900, targetSelectionID: target.id)
        let policy = DailyAllowancePolicy(isEnabled: true, targetSelection: target)
        try repository.save(LockState(targetSelections: [target], rules: [normal],
            dailyAllowance: .init(currentPolicy: policy, consumedMinutes: 7, subscriptionExpiresAt: .distantFuture)))
        let store = LockStore(repository: repository)
        let stale = try repository.load()
        let before = try Data(contentsOf: url)
        try await store.setDailyAllowanceSubscriptionExpiry(nil)
        XCTAssertEqual(try Data(contentsOf: url), before, "Revocation should not require rewriting schedules")
        let snapshot = try ManagedSettingsShieldController.withLatestState(at: url) { $0 }
        XCTAssertEqual(try snapshot.shieldSlotDecisions(at: Date()).map(\.storeName), normal.shieldStoreNames)
        XCTAssertEqual(snapshot.dailyAllowance.consumedMinutes, 7)
        try repository.save(stale)
        XCTAssertNil(try JSONFileLockRepository(fileURL: url).load().dailyAllowance.subscriptionExpiresAt)
        try await store.setDailyAllowanceSubscriptionExpiry(.distantFuture)
        XCTAssertEqual(try repository.load().shieldSlotDecisions(at: Date()).count, 2)
    }

    func testSuccessfulRenewalSupersedesUnsavedRevocation() async throws {
        let h = try Harness()
        h.repository.state.dailyAllowance = .init(currentPolicy: .init(isEnabled: true, targetSelection: h.target),
            subscriptionExpiresAt: Date().addingTimeInterval(3600))
        h.repository.failWrite = true
        _ = await h.model.updateUsageLimitsSubscription(expiresAt: nil)
        h.repository.failWrite = false
        _ = await h.model.updateUsageLimitsSubscription(expiresAt: .distantFuture)
        await h.model.refresh()
        XCTAssertEqual(h.repository.state.dailyAllowance.subscriptionExpiresAt, .distantFuture)
        XCTAssertEqual(h.shield.selections, [h.target])
    }

    func testRevocationWriteFailureCannotReapplyOnRefresh() async throws {
        let h = try Harness()
        let target = LockTargetSelectionRef(tokenData: Data([1]))
        h.repository.state.dailyAllowance = .init(currentPolicy: .init(isEnabled: true, targetSelection: target),
            subscriptionExpiresAt: .distantFuture)
        await h.model.refresh()
        h.repository.failWrite = true
        let saved = await h.model.updateUsageLimitsSubscription(expiresAt: nil)
        XCTAssertFalse(saved)
        XCTAssertEqual(h.shield.selections, [])
        await h.model.refresh()
        XCTAssertEqual(h.shield.selections, [])
        XCTAssertNil(h.model.lockState.dailyAllowance.subscriptionExpiresAt)
        h.repository.failWrite = false
        await h.model.refresh()
        XCTAssertNil(h.repository.state.dailyAllowance.subscriptionExpiresAt)
    }

    func testUnrelatedRegistrationFailureDoesNotLeakEndedMonitors() async throws {
        let h = try Harness()
        let grant = DailyAllowanceGrant(id: UUID(), durationMinutes: 5, expiresAt: Date().addingTimeInterval(-10))
        h.schedule.monitors = [.allowanceExpiry(for: grant)]
        h.repository.state.dailyAllowance = .init(currentPolicy: .init(isEnabled: true, targetSelection: h.target),
            subscriptionExpiresAt: .distantFuture)
        h.schedule.failStart = true
        h.shield.fail = true
        await h.model.refresh()
        XCTAssertTrue(h.schedule.stoppedNames.isEmpty)
        h.shield.fail = false
        await h.model.refresh()
        XCTAssertTrue(h.model.monitoringUpdateFailed)
        XCTAssertEqual(h.shield.selections, [h.target])
        XCTAssertEqual(h.schedule.stoppedNames, [grant.monitoringName])
    }

    func testSubscriptionActivationAndExpiryReconcileExistingUsageLimits() async throws {
        let h = try Harness()
        let target = LockTargetSelectionRef(displayName: "Tests", tokenData: Data([1]))
        let policy = DailyAllowancePolicy(isEnabled: true, targetSelection: target)
        h.repository.state.dailyAllowance = DailyAllowanceState(currentPolicy: policy)
        await h.model.refresh()

        let rejected = await h.model.configureDailyAllowance(policy)
        XCTAssertEqual(rejected, .rejected)
        let expiry = Date().addingTimeInterval(3600)
        let activated = await h.model.updateUsageLimitsSubscription(expiresAt: expiry)
        XCTAssertTrue(activated)
        XCTAssertNotNil(try h.model.lockState.dailyAllowance.shieldTarget(at: Date()))
        let ended = await h.model.updateUsageLimitsSubscription(expiresAt: nil)
        XCTAssertTrue(ended)
        XCTAssertNil(try h.model.lockState.dailyAllowance.shieldTarget(at: Date()))
        XCTAssertEqual(h.model.lockState.dailyAllowance.currentPolicy, policy)
    }

    func testHistoryChangesNeverReflectAndPreserveLocksSelectionAndMonitoringFailure() async throws {
        let h = try Harness()
        let recent = RecentLockTarget(targetSelectionID: h.target.id, lastUsedAt: Date())
        let now = Date(), start = now.addingTimeInterval(-60)
        let rule = LockRule(kind: .immediate, startsAt: start, duration: 7200, targetSelectionID: h.target.id)
        h.repository.state.recentLockTargets = [recent]
        h.repository.state.rules = [rule]
        h.repository.state.wakeState = WakeState(requests: [WakeRequest(ruleID: rule.id, occurrenceStartedAt: start,
            requestedAt: now, wakesAt: now.addingTimeInterval(1800))])
        h.schedule.fail = true
        await h.model.refresh()
        XCTAssertTrue(h.model.monitoringUpdateFailed)
        let original = h.repository.state, calls = h.schedule.calls, shieldCalls = h.shield.calls
        h.shield.fail = true
        let pinned = await h.model.setRecentLockTargetPinned(recent, pinned: true)
        XCTAssertEqual(pinned, .saved)
        XCTAssertTrue(try XCTUnwrap(h.model.lockState.recentLockTargets.first).isPinned)
        let unpinned = await h.model.setRecentLockTargetPinned(recent, pinned: false)
        XCTAssertEqual(unpinned, .saved)
        XCTAssertFalse(try XCTUnwrap(h.model.lockState.recentLockTargets.first).isPinned)
        let deleted = await h.model.deleteRecentLockTarget(recent)
        XCTAssertEqual(deleted, .saved)
        XCTAssertTrue(h.model.lockState.recentLockTargets.isEmpty)
        XCTAssertEqual(h.repository.state.rules, original.rules)
        XCTAssertEqual(h.repository.state.wakeState, original.wakeState)
        XCTAssertEqual(h.repository.state.targetSelections, original.targetSelections)
        XCTAssertEqual(h.repository.state.selectedTargetID, original.selectedTargetID)
        XCTAssertEqual(h.schedule.calls, calls)
        XCTAssertEqual(h.shield.calls, shieldCalls)
        XCTAssertTrue(h.model.monitoringUpdateFailed)
        XCTAssertNil(h.model.lastErrorMessage)
    }

    func testHistoryReadAndWriteFailuresRejectWithoutReflectionOrMutation() async throws {
        for readFailure in [false, true] {
            for action in ["pin", "unpin", "delete"] {
                let h = try Harness()
                let recent = RecentLockTarget(targetSelectionID: h.target.id, lastUsedAt: Date(),
                    pinnedAt: action == "unpin" ? Date() : nil)
                h.repository.state.recentLockTargets = [recent]
                await h.model.refresh()
                let original = h.repository.state, calls = h.schedule.calls, shieldCalls = h.shield.calls
                h.repository.failRead = readFailure
                h.repository.failWrite = !readFailure
                let outcome: OperationOutcome
                if action == "delete" { outcome = await h.model.deleteRecentLockTarget(recent) }
                else { outcome = await h.model.setRecentLockTargetPinned(recent, pinned: action == "pin") }
                XCTAssertEqual(outcome, .rejected)
                XCTAssertEqual(h.repository.state, original)
                XCTAssertEqual(h.model.lockState, original)
                XCTAssertEqual(h.schedule.calls, calls)
                XCTAssertEqual(h.shield.calls, shieldCalls)
                XCTAssertFalse(h.model.isUpdatingLock)
            }
        }
    }

    func testHistoryPostCommitReloadFailureIsSavedAndRecoveryDoesNotReplay() async throws {
        for action in ["pin", "unpin", "delete"] {
            let h = try Harness()
            let recent = RecentLockTarget(targetSelectionID: h.target.id, lastUsedAt: Date(),
                pinnedAt: action == "unpin" ? Date() : nil)
            h.repository.state.recentLockTargets = [recent]
            await h.model.refresh()
            let original = h.model.lockState, calls = h.schedule.calls, shieldCalls = h.shield.calls
            h.repository.failReadAfterWrite = true
            let outcome: OperationOutcome
            if action == "delete" { outcome = await h.model.deleteRecentLockTarget(recent) }
            else { outcome = await h.model.setRecentLockTargetPinned(recent, pinned: action == "pin") }
            XCTAssertEqual(outcome, .savedNeedsReload)
            XCTAssertTrue(outcome.isSaved)
            XCTAssertEqual(h.model.readStatus, .failed)
            XCTAssertEqual(h.model.lockState, original)
            XCTAssertNil(h.model.lastErrorMessage)
            XCTAssertEqual(h.schedule.calls, calls)
            XCTAssertEqual(h.shield.calls, shieldCalls)
            let committed = h.repository.state, writes = h.repository.writes
            XCTAssertNotEqual(committed, original)
            h.repository.failRead = false
            h.repository.failReadAfterWrite = false
            // Normal storage recovery reloads/reconciles all state, but never replays the history command.
            await h.model.refresh()
            XCTAssertEqual(h.model.readStatus, .loaded)
            XCTAssertEqual(h.model.lockState, committed)
            XCTAssertEqual(h.repository.writes, writes)
            XCTAssertFalse(h.model.isUpdatingLock)
        }
    }

    func testHistoryPinLimitIsRevalidatedAgainstLatestSavedHistory() async throws {
        let h = try Harness()
        let recent = RecentLockTarget(targetSelectionID: h.target.id, lastUsedAt: Date())
        h.repository.state.recentLockTargets = [recent]
        await h.model.refresh()
        for index in 1...3 {
            let target = LockTargetSelectionRef(displayName: "Pinned \(index)")
            h.repository.state.targetSelections.append(target)
            h.repository.state.recentLockTargets.append(RecentLockTarget(targetSelectionID: target.id,
                lastUsedAt: Date(), pinnedAt: Date()))
        }
        let original = h.repository.state, calls = h.schedule.calls, shieldCalls = h.shield.calls
        let outcome = await h.model.setRecentLockTargetPinned(recent, pinned: true)
        XCTAssertEqual(outcome, .rejected)
        XCTAssertEqual(h.repository.state, original)
        XCTAssertEqual(h.schedule.calls, calls)
        XCTAssertEqual(h.shield.calls, shieldCalls)
    }

    func testCreatedRuleSurvivesPostCommitReloadFailureWithoutReplay() async throws {
        let h = try Harness()
        await h.model.refresh()
        h.repository.failReadAfterWrite = true
        let outcome = await h.model.createLock(.delayed(delay: 3600, duration: 300, targetSelectionID: h.target.id))
        XCTAssertEqual(outcome, .savedNeedsReflection)
        XCTAssertEqual(h.model.readStatus, .failed)
        XCTAssertEqual(h.repository.state.rules.count, 1)
        XCTAssertFalse(h.model.isCreatingLock)
        XCTAssertFalse(h.model.isUpdatingLock)
        let saved = h.repository.state, writes = h.repository.writes
        h.repository.failRead = false
        h.repository.failReadAfterWrite = false
        await h.model.refresh()
        XCTAssertEqual(h.repository.state, saved)
        XCTAssertEqual(h.repository.writes, writes)
    }

    func testHistoryFailureDoesNotRejectCommittedRuleOrReplayCreation() async throws {
        let h = try Harness()
        await h.model.refresh()
        h.repository.failWriteAt = h.repository.writes + 2 // Keep existing separate history-save semantics.
        let outcome = await h.model.createLock(.delayed(delay: 3600, duration: 300, targetSelectionID: h.target.id))
        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(h.repository.state.rules.count, 1)
        XCTAssertTrue(h.repository.state.recentLockTargets.isEmpty)
        XCTAssertNil(h.model.lastErrorMessage)
        let saved = h.repository.state, writes = h.repository.writes
        h.repository.failWriteAt = nil
        await h.model.refresh()
        XCTAssertEqual(h.repository.state, saved)
        XCTAssertEqual(h.repository.writes, writes)
    }

    func testScheduledEditDistinguishesFailedSaveFromFailedReflection() async throws {
        let h = try Harness()
        let start = Date().addingTimeInterval(7200)
        let updatedStart = start.addingTimeInterval(600)
        let rule = LockRule(kind: .fixedDateTime, startsAt: start, duration: 300, targetSelectionID: h.target.id)
        h.repository.state.rules = [rule]
        await h.model.refresh()
        let original = h.repository.state, calls = h.schedule.calls
        h.repository.failWrite = true
        let failed = await h.model.updateScheduledRule(rule, startsAt: updatedStart, duration: 300)
        XCTAssertEqual(failed, .rejected)
        XCTAssertEqual(h.repository.state, original)
        XCTAssertEqual(h.schedule.calls, calls)
        h.repository.failWrite = false
        h.model.lastErrorMessage = nil
        h.schedule.fail = true
        let updated = await h.model.updateScheduledRule(rule, startsAt: updatedStart, duration: 300)
        XCTAssertEqual(updated, .savedNeedsReflection)
        XCTAssertEqual(h.repository.state.rules.first?.single?.startsAt, Date(timeIntervalSince1970: ceil(updatedStart.timeIntervalSince1970)))
        XCTAssertNil(h.model.lastErrorMessage)
        let saved = h.repository.state, writes = h.repository.writes
        h.schedule.fail = false
        await h.model.refresh()
        XCTAssertEqual(h.repository.state, saved)
        XCTAssertEqual(h.repository.writes, writes)
    }

    func testStaleEditorRevalidatesStartedAndDeletedRules() async throws {
        let h = try Harness()
        let start = Date().addingTimeInterval(3600)
        let displayed = LockRule(kind: .fixedDateTime, startsAt: start, duration: 300, targetSelectionID: h.target.id)
        h.repository.state.rules = [displayed]
        await h.model.refresh()
        let started = LockRule(id: displayed.id, kind: .fixedDateTime, startsAt: Date().addingTimeInterval(-60), duration: 300, targetSelectionID: h.target.id)
        h.repository.state.rules = [started]
        let original = h.repository.state, calls = h.schedule.calls
        let edit = await h.model.updateScheduledRule(displayed, startsAt: start, duration: 300)
        let delete = await h.model.deleteScheduledRule(displayed)
        XCTAssertEqual(edit, .rejected)
        XCTAssertEqual(delete, .rejected)
        XCTAssertEqual(h.repository.state, original)
        XCTAssertEqual(h.schedule.calls, calls)
        h.repository.state.rules = []
        let missing = await h.model.updateScheduledRule(displayed, startsAt: start, duration: 300)
        XCTAssertEqual(missing, .rejected)
        XCTAssertTrue(h.repository.state.rules.isEmpty)
    }

    func testDeletionSurvivesPostCommitReloadFailureAndRetryDoesNotResave() async throws {
        let h = try Harness()
        let rule = LockRule(kind: .fixedDateTime, startsAt: Date().addingTimeInterval(3600), duration: 300, targetSelectionID: h.target.id)
        h.repository.state.rules = [rule]
        await h.model.refresh()
        h.repository.failReadAfterWrite = true
        let outcome = await h.model.deleteScheduledRule(rule)
        XCTAssertEqual(outcome, .savedNeedsReflection)
        XCTAssertTrue(h.repository.state.rules.isEmpty)
        let writes = h.repository.writes
        h.repository.failRead = false
        h.repository.failReadAfterWrite = false
        await h.model.refresh()
        XCTAssertTrue(h.model.lockState.rules.isEmpty)
        XCTAssertEqual(h.repository.writes, writes)
    }

    func testRejectsShortEnabledRepeatBeforeSaving() async throws {
        let h = try Harness()
        let short = repeatTomorrow(from: TimeOfDay(hour: 11, minute: 0), to: TimeOfDay(hour: 11, minute: 5))
        let valid = repeatTomorrow(from: short.startsAt, to: TimeOfDay(hour: 11, minute: 15))
        let rule = LockRule(recurrence: valid, targetSelectionID: h.target.id)
        h.repository.state.rules = [rule]
        await h.model.refresh()
        let initial = h.repository.state
        let calls = h.schedule.calls

        let shortEdit = await h.model.updateRecurringRule(rule, recurrence: short, enabled: true)
        XCTAssertEqual(shortEdit, .rejected)
        XCTAssertEqual(h.repository.state, initial)
        XCTAssertEqual(h.schedule.calls, calls)

        let fourteen = repeatTomorrow(from: short.startsAt, to: TimeOfDay(hour: 11, minute: 14))
        let shortCreation = await h.model.createLock(.recurring(recurrence: fourteen, targetSelectionID: h.target.id))
        XCTAssertEqual(shortCreation, .rejected)
        XCTAssertEqual(h.repository.state, initial)
        XCTAssertEqual(h.schedule.calls, calls)
    }

    func testCanDisableLegacyShortRepeat() async throws {
        let h = try Harness()
        let short = repeatTomorrow(from: TimeOfDay(hour: 11, minute: 0), to: TimeOfDay(hour: 11, minute: 5))
        let rule = LockRule(recurrence: short, targetSelectionID: h.target.id)
        h.repository.state.rules = [rule]
        await h.model.refresh()

        let disabled = await h.model.updateRecurringRule(rule, recurrence: short, enabled: false)
        XCTAssertEqual(disabled, .saved)
        let saved = try XCTUnwrap(h.repository.state.rules.first)
        XCTAssertEqual(saved.status, .disabled)
        let reenabled = await h.model.updateRecurringRule(saved, recurrence: short, enabled: true)
        XCTAssertEqual(reenabled, .rejected)
        XCTAssertEqual(h.repository.state.rules, [saved])
        let deleted = await h.model.deleteScheduledRule(saved)
        XCTAssertEqual(deleted, .saved)
        XCTAssertTrue(h.repository.state.rules.isEmpty)
    }

    func testFifteenMinuteRepeatUsesWallTimeAcrossMidnight() async throws {
        let h = try Harness()
        let daytime = repeatTomorrow(from: TimeOfDay(hour: 11, minute: 0), to: TimeOfDay(hour: 11, minute: 15))
        let overnight = repeatTomorrow(from: TimeOfDay(hour: 23, minute: 55), to: TimeOfDay(hour: 0, minute: 10))
        let legacy = repeatTomorrow(from: daytime.startsAt, to: TimeOfDay(hour: 11, minute: 5))
        let rule = LockRule(recurrence: legacy, targetSelectionID: h.target.id)
        h.repository.state.rules = [rule]
        await h.model.refresh()

        let edit = await h.model.updateRecurringRule(rule, recurrence: daytime, enabled: true)
        let creation = await h.model.createLock(.recurring(recurrence: overnight, targetSelectionID: h.target.id))
        XCTAssertEqual(edit, .saved)
        XCTAssertEqual(creation, .saved)
        if BearLockSafetyPolicy.maximumDuration != nil {
            let longer = repeatTomorrow(from: daytime.startsAt, to: TimeOfDay(hour: 11, minute: 16))
            XCTAssertThrowsError(try BearLockSafetyPolicy.validateRecurring(longer, enabled: true))
            XCTAssertThrowsError(try BearLockSafetyPolicy.validateDuration(6 * 60))
        }
    }

    private func repeatTomorrow(from start: TimeOfDay, to end: TimeOfDay) -> RecurrenceRule {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date())!
        let weekday = Weekday(rawValue: calendar.component(.weekday, from: tomorrow))!
        return RecurrenceRule(weekdays: [weekday], startsAt: start, endsAt: end, timeZoneIdentifier: "UTC")
    }

    func testRecurringDeletionCancellationUsesCommitOutcome() async throws {
        let h = try Harness()
        let now = Date(), calendar = Calendar.current
        let start = now.addingTimeInterval(-60), end = now.addingTimeInterval(180)
        let recurrence = RecurrenceRule(weekdays: Set(Weekday.allCases),
            startsAt: TimeOfDay(hour: calendar.component(.hour, from: start), minute: calendar.component(.minute, from: start)),
            endsAt: TimeOfDay(hour: calendar.component(.hour, from: end), minute: calendar.component(.minute, from: end)))
        let rule = LockRule(recurrence: recurrence, targetSelectionID: h.target.id)
        h.repository.state.rules = [rule]
        await h.model.refresh()
        let deleted = await h.model.deleteScheduledRule(rule)
        XCTAssertEqual(deleted, .saved)
        XCTAssertNotNil(h.repository.state.rules.first?.scheduledDeletionAt)
        let pending = h.repository.state
        h.repository.failWrite = true
        let failedCancel = await h.model.cancelScheduledDeletion(rule)
        XCTAssertEqual(failedCancel, .rejected)
        XCTAssertEqual(h.repository.state, pending)
        h.repository.failWrite = false
        h.model.lastErrorMessage = nil
        h.schedule.fail = true
        let cancelled = await h.model.cancelScheduledDeletion(rule)
        XCTAssertEqual(cancelled, .savedNeedsReflection)
        XCTAssertNil(h.repository.state.rules.first?.scheduledDeletionAt)
        XCTAssertNotNil(h.model.activeLock)
        let saved = h.repository.state, writes = h.repository.writes
        h.schedule.fail = false
        await h.model.refresh()
        XCTAssertEqual(h.repository.state, saved)
        XCTAssertEqual(h.repository.writes, writes)
    }

    func testPostCommitReadFailureIsNotReportedAsARejectedSelection() async throws {
        let h = try Harness()
        await h.model.refresh()
        h.repository.failReadAfterWrite = true
        let outcome = await h.model.saveSelection(FamilyActivitySelection())
        XCTAssertEqual(outcome, .savedNeedsReflection)
        XCTAssertEqual(h.model.readStatus, .failed)
        XCTAssertEqual(h.repository.state.selectedTarget?.displayName, "UI test targets")
        let writes = h.repository.writes
        h.repository.failRead = false
        h.repository.failReadAfterWrite = false
        await h.model.refresh()
        XCTAssertEqual(h.model.lockState, h.repository.state)
        XCTAssertEqual(h.repository.writes, writes)
    }

    func testPostCommitShieldFailureKeepsSelectionAndOffersReflectionRetry() async throws {
        let h = try Harness()
        await h.model.refresh()
        h.shield.fail = true
        let outcome = await h.model.saveSelection(FamilyActivitySelection())
        XCTAssertEqual(outcome, .savedNeedsReflection)
        XCTAssertTrue(h.model.monitoringUpdateFailed)
        XCTAssertNil(h.model.lastErrorMessage)
        let saved = h.repository.state
        h.shield.fail = false
        await h.model.refresh()
        XCTAssertFalse(h.model.monitoringUpdateFailed)
        XCTAssertEqual(h.repository.state, saved)
    }

    func testSelectionReflectionFailureIsSavedAndRetryDoesNotSaveAgain() async throws {
        let h = try Harness()
        await h.model.refresh()
        h.schedule.fail = true
        let outcome = await h.model.saveSelection(FamilyActivitySelection())
        XCTAssertEqual(outcome, .savedNeedsReflection)
        XCTAssertTrue(outcome.isSaved)
        let saved = h.repository.state
        let writes = h.repository.writes
        XCTAssertEqual(h.model.lockState, saved)
        XCTAssertTrue(h.model.monitoringUpdateFailed)
        XCTAssertNil(h.model.lastErrorMessage)
        h.schedule.fail = false
        await h.model.refresh()
        XCTAssertFalse(h.model.monitoringUpdateFailed)
        XCTAssertEqual(h.repository.state, saved)
        XCTAssertEqual(h.repository.writes, writes)
    }

    func testFreeWakeFailureReflectionAndCancellationUseTheSameCommitBoundary() async throws {
        let h = try Harness()
        h.repository.state.rules = [LockRule(kind: .immediate, startsAt: Date().addingTimeInterval(-60),
            duration: 7200, targetSelectionID: h.target.id)]
        await h.model.refresh()
        let lock = try XCTUnwrap(h.model.activeLock)
        let original = h.repository.state
        let calls = h.schedule.calls
        h.repository.failWrite = true
        let rejected = await h.model.scheduleFreeWake(for: lock)
        XCTAssertEqual(rejected, .rejected)
        XCTAssertEqual(h.repository.state, original)
        XCTAssertEqual(h.schedule.calls, calls)
        h.repository.failWrite = false
        h.model.lastErrorMessage = nil
        h.schedule.fail = true
        let scheduled = await h.model.scheduleFreeWake(for: lock)
        XCTAssertEqual(scheduled, .savedNeedsReflection)
        let saved = h.repository.state
        let writes = h.repository.writes
        XCTAssertEqual(saved.wakeState.requests.count, 1)
        XCTAssertNil(h.model.lastErrorMessage)
        h.schedule.fail = false
        await h.model.refresh()
        XCTAssertEqual(h.repository.state, saved)
        XCTAssertEqual(h.repository.writes, writes)
        h.repository.failWrite = true
        let failedCancel = await h.model.cancelFreeWake(for: lock)
        XCTAssertEqual(failedCancel, .rejected)
        XCTAssertEqual(h.repository.state, saved)
        h.repository.failWrite = false
        h.schedule.fail = true
        let cancelled = await h.model.cancelFreeWake(for: lock)
        XCTAssertEqual(cancelled, .savedNeedsReflection)
        XCTAssertTrue(h.repository.state.wakeState.requests.isEmpty)
        XCTAssertEqual(h.repository.state.rules, original.rules)
    }

    func testConflictingWakeCancellationKeepsBookingAndDoesNotReflect() async throws {
        let h = try Harness()
        let now = Date()
        let first = LockRule(kind: .immediate, startsAt: now.addingTimeInterval(-60),
            duration: 7200, targetSelectionID: h.target.id)
        let wake = WakeRequest(ruleID: first.id, occurrenceStartedAt: first.single!.startsAt,
            requestedAt: now, wakesAt: now.addingTimeInterval(1800))
        let next = LockRule(kind: .fixedDateTime, startsAt: wake.wakesAt, duration: 900,
            targetSelectionID: h.target.id)
        h.repository.state.rules = [first, next]
        h.repository.state.wakeState.requests = [wake]
        await h.model.refresh()
        let lock = try XCTUnwrap(h.model.activeLock)
        let saved = h.repository.state
        let writes = h.repository.writes
        let monitoring = h.schedule.calls
        let shields = h.shield.calls
        let outcome = await h.model.cancelFreeWake(for: lock)
        XCTAssertEqual(outcome, .rejected)
        XCTAssertNotNil(h.model.lastErrorMessage)
        XCTAssertEqual(h.repository.state, saved)
        XCTAssertEqual(h.repository.writes, writes)
        XCTAssertEqual(h.schedule.calls, monitoring)
        XCTAssertEqual(h.shield.calls, shields)
    }

    func testConfirmedWakeOccurrenceCannotTransferToNewRepresentative() async throws {
        let h = try Harness()
        let old = LockRule(kind: .immediate, startsAt: Date().addingTimeInterval(-60),
            duration: 7200, targetSelectionID: h.target.id)
        h.repository.state.rules = [old]
        await h.model.refresh()
        let confirmed = try XCTUnwrap(h.model.activeLock)
        let next = LockRule(kind: .immediate, startsAt: Date().addingTimeInterval(-30),
            duration: 10800, targetSelectionID: h.target.id)
        h.repository.state.rules = [next]
        await h.model.refresh()
        XCTAssertEqual(h.model.activeLock?.id, next.id)
        let current = h.repository.state
        let result = await h.model.scheduleFreeWake(for: confirmed)
        XCTAssertEqual(result, .rejected)
        XCTAssertEqual(h.repository.state, current)
        let cancel = await h.model.cancelFreeWake(for: confirmed)
        XCTAssertEqual(cancel, .rejected)
        XCTAssertEqual(h.repository.state, current)
    }

    func testSelectionRevalidatesAfterDisplayedStateHasBecomeStale() async throws {
        let h = try Harness()
        await h.model.refresh()
        XCTAssertNil(h.model.activeLock)
        h.repository.state.rules = [LockRule(kind: .immediate, startsAt: Date().addingTimeInterval(-1),
            duration: 3600, targetSelectionID: h.target.id)]
        let current = h.repository.state
        let result = await h.model.saveSelection(FamilyActivitySelection())
        XCTAssertEqual(result, .rejected)
        XCTAssertEqual(h.repository.state, current)
    }

    func testReuseChangesSelectionAndSummaryWithoutChangingTargetCatalog() async throws {
        let first = LockTargetSelectionRef(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, displayName: "3 targets")
        let second = LockTargetSelectionRef(id: UUID(uuidString: "13131313-1313-1313-1313-131313131313")!, displayName: "2 targets")
        let recent = RecentLockTarget(targetSelectionID: second.id, lastUsedAt: Date())
        let repository = MemoryRepository()
        repository.state = LockState(targetSelections: [first, second], recentLockTargets: [recent])
        repository.state.selectedTargetID = first.id
        let codec = PreviewTargetSelectionCodec(usesSummaryFixtures: true)
        let model = BearLockAppModel(authorizationService: PreviewAuthorizationService(status: .approved),
            targetSelectionCodec: codec, shieldController: NoopShieldController(),
            scheduleController: NoopScheduleController(), lockStore: LockStore(repository: repository))
        await model.refresh()
        XCTAssertEqual(try codec.summary(from: model.lockState.selectedTarget).total, 3)
        await model.selectRecentLockTarget(recent)
        XCTAssertEqual(model.lockState.targetSelections, [first, second])
        XCTAssertEqual(model.lockState.selectedTarget, second)
        let summary = try codec.summary(from: model.lockState.selectedTarget)
        XCTAssertEqual(summary.total, 2)
        XCTAssertEqual(summary.previewApplicationNames, ["Books", "Music"])
        XCTAssertEqual(repository.state.selectedTargetID, second.id)
    }

    func testOnlyConfirmedDenialInvalidatesTokensAndReapprovalRequiresReselection() async throws {
        let repository = MemoryRepository()
        let target = LockTargetSelectionRef(tokenData: Data([1]))
        repository.state.targetSelections = [target]
        func makeModel(_ status: AuthorizationState) -> BearLockAppModel {
            BearLockAppModel(authorizationService: UITestingAuthorizationService(status: status, deny: false),
                targetSelectionCodec: FamilyActivityTargetSelectionCodec(), shieldController: NoopShieldController(),
                scheduleController: NoopScheduleController(), lockStore: LockStore(repository: repository))
        }
        await makeModel(.unknown).refresh()
        XCTAssertEqual(repository.state.targetSelections, [target])
        let model = makeModel(.denied)
        await model.refresh()
        XCTAssertNil(repository.state.targetSelections.first?.tokenData)
        await model.requestAuthorization()
        XCTAssertEqual(model.authorizationStatus, .approved)
        XCTAssertEqual(model.targetsNeedingRepair.map(\.id), [target.id])
    }

    func testCorruptionRequiresConfirmationBeforeRemovingOldMonitors() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let backup = url.appendingPathExtension("corrupt.json")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: backup)
        }
        let raw = Data([0xff])
        try raw.write(to: url)
        let schedule = TestScheduleController()
        let grant = DailyAllowanceGrant(id: UUID(), durationMinutes: 5, expiresAt: Date().addingTimeInterval(300))
        schedule.monitors = [MonitoringSchedule.allowanceExpiry(for: grant)]
        let repository = JSONFileLockRepository(fileURL: url)
        let model = BearLockAppModel(authorizationService: PreviewAuthorizationService(status: .approved),
            targetSelectionCodec: PreviewTargetSelectionCodec(), shieldController: NoopShieldController(),
            scheduleController: schedule, lockStore: LockStore(repository: repository))
        await model.refresh()
        XCTAssertEqual(model.readStatus, .corrupt)
        XCTAssertEqual(try Data(contentsOf: url), raw)
        XCTAssertEqual(schedule.monitors.count, 1)
        await model.resetCorruptState()
        XCTAssertEqual(model.readStatus, .loaded)
        XCTAssertEqual(try repository.load(), LockState())
        XCTAssertEqual(try Data(contentsOf: backup), raw)
        XCTAssertTrue(schedule.monitors.isEmpty)
    }

    func testHealthyActiveSelectionCannotBeReplacedThroughRepair() async throws {
        let h = try Harness()
        let target = h.target
        h.repository.state.rules = [LockRule(kind: .immediate, startsAt: Date(), duration: 900, targetSelectionID: target.id)]
        await h.model.refresh()
        XCTAssertTrue(h.model.targetsNeedingRepair.isEmpty)
        let outcome = await h.model.saveSelection(FamilyActivitySelection(), repairing: target)
        XCTAssertEqual(outcome, .rejected)
        XCTAssertEqual(h.repository.state.targetSelections, [target])
    }

    func testInitialReadFailureStaysFailedUntilRetryLoadsSavedData() async throws {
        let h = try Harness()
        let original = h.repository.state
        h.repository.failRead = true
        await h.model.refresh()
        XCTAssertEqual(h.model.readStatus, .failed)
        XCTAssertFalse(h.model.hasLoadedInitialState)
        XCTAssertNil(h.model.lastErrorMessage)
        XCTAssertEqual(h.schedule.calls, 0)
        await h.model.refresh()
        XCTAssertEqual(h.model.readStatus, .failed)
        XCTAssertEqual(h.repository.state, original)
        h.repository.failRead = false
        await h.model.refresh()
        XCTAssertEqual(h.model.readStatus, .loaded)
        XCTAssertTrue(h.model.hasLoadedInitialState)
        XCTAssertEqual(h.model.lockState, original)
    }

    func testLaterReadFailurePreservesLastSnapshotShieldAndMonitoringError() async throws {
        let h = try Harness()
        h.repository.state.rules = [LockRule(kind: .immediate, startsAt: Date().addingTimeInterval(-60),
            duration: 3600, targetSelectionID: h.target.id)]
        h.schedule.fail = true
        await h.model.refresh()
        let original = h.model.lockState
        let applied = h.shield.selections
        let calls = h.schedule.calls
        h.repository.failRead = true
        h.schedule.fail = false
        await h.model.refresh()
        XCTAssertEqual(h.model.readStatus, .failed)
        XCTAssertEqual(h.model.lockState, original)
        XCTAssertEqual(h.shield.selections, applied)
        XCTAssertEqual(h.schedule.calls, calls)
        XCTAssertTrue(h.model.monitoringUpdateFailed)
        h.repository.failRead = false
        await h.model.refresh()
        XCTAssertEqual(h.model.readStatus, .loaded)
        XCTAssertFalse(h.model.monitoringUpdateFailed)
        XCTAssertEqual(h.model.lockState, original)
    }

    func testTargetSaveFailureKeepsCurrentSelectionAndRetryCommitsIt() async throws {
        let h = try Harness()
        await h.model.refresh()
        h.repository.failWrite = true
        let failed = await h.model.saveSelection(FamilyActivitySelection())
        XCTAssertEqual(failed, .rejected)
        XCTAssertEqual(h.model.lockState.selectedTargetID, h.target.id)
        XCTAssertEqual(h.repository.state.targetSelections, [h.target])
        h.repository.failWrite = false
        let saved = await h.model.saveSelection(FamilyActivitySelection())
        XCTAssertEqual(saved, .saved)
        XCTAssertNotEqual(h.model.lockState.selectedTargetID, h.target.id)
        XCTAssertEqual(h.model.lockState, h.repository.state)
        XCTAssertEqual(h.repository.state.selectedTarget?.displayName, "UI test targets")
    }

    func testMonitoringFailureKeepsSavedRuleAndRefreshRetriesWithoutCreatingAnother() async throws {
        let h = try Harness()
        await h.model.refresh()
        h.schedule.fail = true
        let saved = await h.model.createLock(.now(duration: 300, targetSelectionID: h.target.id))
        XCTAssertEqual(saved, .savedNeedsReflection)
        XCTAssertEqual(h.model.lockState.rules.count, 1)
        XCTAssertTrue(h.model.monitoringUpdateFailed)
        XCTAssertNil(h.model.lastErrorMessage)
        XCTAssertNotNil(h.model.activeLock)
        let rule = try XCTUnwrap(h.model.lockState.rules.first)
        await h.model.refresh()
        XCTAssertTrue(h.model.monitoringUpdateFailed)
        XCTAssertEqual(h.model.lockState.rules, [rule])
        h.schedule.fail = false
        await h.model.refresh()
        XCTAssertFalse(h.model.monitoringUpdateFailed)
        XCTAssertEqual(h.schedule.rules, [rule])
        XCTAssertEqual(h.model.lockState.rules, [rule])
    }

    func testScheduleFailureCannotPreventClearingExpiredShield() async throws {
        let h = try Harness()
        h.repository.state.rules = [LockRule(kind: .immediate, startsAt: Date().addingTimeInterval(-3600),
            duration: 300, targetSelectionID: h.target.id)]
        h.schedule.fail = true
        await h.model.refresh()
        XCTAssertEqual(h.shield.selections, [])
        XCTAssertNil(h.model.activeLock)
    }

    func testSaveFailureLeavesEditorOpenAndDoesNotRegisterOrApplyNewLock() async throws {
        let h = try Harness()
        await h.model.refresh()
        let calls = h.schedule.calls
        h.repository.failWrite = true
        let saved = await h.model.createLock(.now(duration: 300, targetSelectionID: h.target.id))
        XCTAssertEqual(saved, .rejected)
        XCTAssertEqual(h.schedule.calls, calls)
        XCTAssertTrue(h.model.lockState.rules.isEmpty)
        XCTAssertEqual(h.shield.selections, [])
    }

    func testActiveRecurringDeletionFailureKeepsRuleAndRetrySchedulesDeletionDespiteMonitorFailure() async throws {
        let h = try Harness()
        let now = Date(), calendar = Calendar.current
        let start = now.addingTimeInterval(-60), end = now.addingTimeInterval(180)
        let recurrence = RecurrenceRule(weekdays: Set(Weekday.allCases),
            startsAt: TimeOfDay(hour: calendar.component(.hour, from: start), minute: calendar.component(.minute, from: start)),
            endsAt: TimeOfDay(hour: calendar.component(.hour, from: end), minute: calendar.component(.minute, from: end)))
        let rule = LockRule(
            recurrence: recurrence, targetSelectionID: h.target.id)
        h.repository.state.rules = [rule]
        await h.model.refresh()
        let calls = h.schedule.calls
        let saved = await h.model.updateRecurringRule(rule, recurrence: recurrence, enabled: false)
        XCTAssertEqual(saved, .rejected)
        h.repository.failWrite = true
        await h.model.deleteScheduledRule(rule)
        XCTAssertEqual(h.model.lockState.rules, [rule])
        XCTAssertEqual(h.schedule.calls, calls)
        XCTAssertEqual(h.shield.selections, [h.target])
        h.repository.failWrite = false
        h.schedule.fail = true
        await h.model.deleteScheduledRule(rule)
        XCTAssertEqual(h.model.lockState.rules.count, 1)
        XCTAssertNotNil(h.model.lockState.rules.first?.scheduledDeletionAt)
        XCTAssertEqual(h.shield.selections, [h.target])
        XCTAssertNotNil(h.model.activeLock)
        h.schedule.fail = false
        await h.model.refresh()
        XCTAssertEqual(h.schedule.rules, h.model.lockState.rules)
    }

    func testFailedMonitorRemovalRetriesFromDeletedDesiredRule() async throws {
        let h = try Harness()
        await h.model.refresh()
        let saved = await h.model.createLock(.delayed(delay: 3600, duration: 300, targetSelectionID: h.target.id))
        XCTAssertEqual(saved, .saved)
        let rule = try XCTUnwrap(h.model.lockState.rules.first)
        h.schedule.fail = true
        await h.model.deleteScheduledRule(rule)
        XCTAssertTrue(h.model.lockState.rules.isEmpty)
        h.schedule.fail = false
        await h.model.refresh()
        XCTAssertEqual(h.schedule.rules, [])
    }
}

@MainActor
private final class Harness {
    let target = LockTargetSelectionRef(displayName: "Apps")
    let repository = MemoryRepository()
    let schedule = TestScheduleController()
    let shield: TestShieldController
    let model: BearLockAppModel
    init() throws {
        shield = TestShieldController(repository: repository)
        repository.state.targetSelections = [target]
        repository.state.selectedTargetID = target.id
        model = BearLockAppModel(authorizationService: PreviewAuthorizationService(status: .approved),
            targetSelectionCodec: PreviewTargetSelectionCodec(), shieldController: shield,
            scheduleController: schedule, lockStore: LockStore(repository: repository))
    }
}
private enum TestFailure: Error { case unavailable }
private final class TestScheduleController: ScheduleControlling, @unchecked Sendable {
    var fail = false
    var monitors: [MonitoringSchedule] = []
    var failStart = false
    var registerReturnsFalse = false
    var rules: [LockRule] = []
    var calls = 0
    var stoppedNames: [String] = []
    var registeredNames: [String] = []
    func register(_ schedule: MonitoringSchedule) throws -> Bool {
        registeredNames.append(schedule.name)
        if fail { throw TestFailure.unavailable }
        if registerReturnsFalse { return false }
        return true
    }
    func stopMonitoring(_ name: String) throws {
        stoppedNames.append(name)
        monitors.removeAll { $0.name == name }
    }
    func synchronize(_ state: LockState, at now: Date) -> MonitoringSchedule.Update {
        calls += 1
        if fail { return .init(failure: TestFailure.unavailable) }
        self.rules = state.rules
        return MonitoringSchedule.synchronize(desired: MonitoringSchedule.desired(for: state, at: now), existing: monitors,
            start: { schedule in
                if self.failStart { throw TestFailure.unavailable }
                self.monitors.removeAll { $0.name == schedule.name }
                self.monitors.append(schedule)
            }, stop: { name in self.monitors.removeAll { $0.name == name } })
    }
}
private final class TestShieldController: ShieldControlling, @unchecked Sendable {
    var dailyClears = 0
    func clearDailyAllowance() { dailyClears += 1 }
    var selections: [LockTargetSelectionRef]?
    var fail = false
    var calls = 0
    let repository: MemoryRepository
    init(repository: MemoryRepository) { self.repository = repository }
    func reconcile(allowDaily: Bool) throws {
        calls += 1
        if fail { throw TestFailure.unavailable }
        var state = try repository.load()
        if !allowDaily { state.dailyAllowance.subscriptionExpiresAt = nil }
        selections = try state.shieldSlotDecisions(at: Date()).map(\.selection)
    }
}
private final class MemoryRepository: LockRepository, @unchecked Sendable {
    var state = LockState()
    var failRead = false
    var failWrite = false
    var failWriteAt: Int?
    var failReadAfterWrite = false
    var writes = 0
    private let lock = NSRecursiveLock()
    private func synchronized<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }; return try body()
    }
    func load() throws -> LockState {
        try synchronized {
            if failRead { throw TestFailure.unavailable }
            return state
        }
    }
    func save(_ state: LockState) throws {
        try synchronized {
            if failWrite || failWriteAt == writes + 1 { throw TestFailure.unavailable }
            self.state = state
            writes += 1
            if failReadAfterWrite { failRead = true }
        }
    }
}
