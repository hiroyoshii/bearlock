import Foundation

public struct LockState: Codable, Equatable, Sendable {
    public var targetSelections: [LockTargetSelectionRef]
    public var recentLockTargets: [RecentLockTarget]
    public var rules: [LockRule]
    public var selectedTargetID: UUID?
    public var wakeState: WakeState
    public var dailyAllowance: DailyAllowanceState

    public init(
        targetSelections: [LockTargetSelectionRef] = [],
        recentLockTargets: [RecentLockTarget] = [],
        rules: [LockRule] = [],
        selectedTargetID: UUID? = nil,
        wakeState: WakeState = WakeState(),
        dailyAllowance: DailyAllowanceState = DailyAllowanceState()
    ) {
        self.targetSelections = targetSelections
        self.recentLockTargets = recentLockTargets
        self.rules = rules
        self.selectedTargetID = selectedTargetID
        self.wakeState = wakeState
        self.dailyAllowance = dailyAllowance
    }

    private enum CodingKeys: String, CodingKey {
        case targetSelections, recentLockTargets, rules, selectedTargetID, wakeState, dailyAllowance
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        targetSelections = try container.decode([LockTargetSelectionRef].self, forKey: .targetSelections)
        recentLockTargets = try container.decode([RecentLockTarget].self, forKey: .recentLockTargets)
        rules = try container.decode([LockRule].self, forKey: .rules)
        selectedTargetID = try container.decodeIfPresent(UUID.self, forKey: .selectedTargetID)
        wakeState = try container.decodeIfPresent(WakeState.self, forKey: .wakeState) ?? WakeState()
        dailyAllowance = try container.decodeIfPresent(DailyAllowanceState.self, forKey: .dailyAllowance) ?? DailyAllowanceState()
    }

    public var savedTargets: [LockTargetSelectionRef] {
        let daily = [dailyAllowance.currentPolicy.targetSelection, dailyAllowance.pendingPolicy?.policy.targetSelection]
        var seen = Set<UUID>()
        return (targetSelections + daily.compactMap { $0 }).filter { seen.insert($0.id).inserted }
    }

    fileprivate mutating func updateTargets(_ update: (inout LockTargetSelectionRef) -> Void) {
        for index in targetSelections.indices { update(&targetSelections[index]) }
        if var current = dailyAllowance.currentPolicy.targetSelection {
            update(&current)
            dailyAllowance.currentPolicy.targetSelection = current
        }
        if var pending = dailyAllowance.pendingPolicy?.policy.targetSelection {
            update(&pending)
            dailyAllowance.pendingPolicy?.policy.targetSelection = pending
        }
    }

    public var selectedTarget: LockTargetSelectionRef? {
        targetSelections.first { $0.id == selectedTargetID }
    }

    public func activeLockForDisplay(at date: Date) -> ActiveLock? {
        activeLocks(at: date).map { lock in
            var display = lock
            display.endsAt = wakeState.effectiveEnd(of: lock)
            return display
        }.max { $0.endsAt < $1.endsAt }
    }

    public func displayInterval(for rule: LockRule, at date: Date) -> DateInterval? {
        guard let interval = rule.nextInterval(after: date) ?? rule.single?.interval else { return nil }
        let occurrence = ActiveLock(id: rule.id, startedAt: interval.start, endsAt: interval.end,
                                    targetSelectionID: rule.targetSelectionID)
        return DateInterval(start: interval.start, end: wakeState.effectiveEnd(of: occurrence))
    }

    public func activeLocks(at date: Date) -> [ActiveLock] {
        rules.filter { $0.isScheduled(at: date) }
            .compactMap { $0.occurrence(containing: date) }
            .filter { date < wakeState.effectiveEnd(of: $0) }
            .sorted { $0.startedAt < $1.startedAt }
    }

    public func displayedRecentLockTargets(limit: Int = 3) -> [RecentLockTarget] {
        guard limit > 0 else { return [] }

        let pinned = recentLockTargets
            .filter(\.isPinned)
            .sorted { ($0.pinnedAt ?? .distantFuture) < ($1.pinnedAt ?? .distantFuture) }
        let unpinned = recentLockTargets
            .filter { !$0.isPinned }
            .sorted { $0.lastUsedAt > $1.lastUsedAt }

        return Array((pinned + unpinned).prefix(limit))
    }
}

public enum RecentLockTargetError: Error, Equatable, Sendable {
    case targetSelectionNotFound
    case recentTargetNotFound
    case pinnedTargetLimitReached
}

public protocol LockRepository: Sendable {
    func load() throws -> LockState
    func save(_ state: LockState) throws
    func saveSubscriptionExpiry(_ expiry: Date?) throws
}

public extension LockRepository {
    func saveSubscriptionExpiry(_ expiry: Date?) throws {
        var state = try load()
        guard state.dailyAllowance.subscriptionExpiresAt != expiry else { return }
        state.dailyAllowance.subscriptionExpiresAt = expiry
        try save(state)
    }
}

public actor LockStore {
    private let repository: LockRepository
    private var revocationPending = false

    public init(repository: LockRepository) {
        self.repository = repository
    }

    private func load() throws -> LockState {
        var state = try repository.load()
        if revocationPending { state.dailyAllowance.subscriptionExpiresAt = nil }
        return state
    }

    public func snapshot(at now: Date = Date(), accessRevoked: Bool = false) throws -> LockState {
        if revocationPending { try? setDailyAllowanceSubscriptionExpiry(nil) }
        let original = try load()
        var state = original
        if accessRevoked { state.updateTargets { $0.tokenData = nil } }
        state.removeRulesDeleted(at: now)
        state.dailyAllowance.reconcileTime(at: now)
        // Housekeeping is retried on the next read. A failed write cannot block enforcement.
        if state != original { try? repository.save(state) }
        return state
    }

    public func repairTarget(_ original: LockTargetSelectionRef, with replacement: LockTargetSelectionRef) throws {
        try update { state in
            guard replacement.tokenData != nil, state.savedTargets.contains(original) else {
                throw RecentLockTargetError.targetSelectionNotFound
            }
            state.updateTargets { target in
                guard target == original else { return }
                target.tokenData = replacement.tokenData
                target.displayName = replacement.displayName
            }
        }
    }

    public func resetCorruptState() throws {
        do {
            _ = try repository.load()
        } catch LockRepositoryError.corruptState {
            // The repository only reports corruption once the original is backed up.
            try repository.save(LockState())
        }
    }

    /// Serialize the fresh read and OS registration with app mutations.
    public func synchronizeMonitoring<T: Sendable>(_ synchronize: @Sendable (LockState, Date) throws -> T) throws -> T {
        let state = try load()
        return try synchronize(state, Date())
    }

    // No suspension between registration and persistence. A concurrent subscription
    // sync must never see the new monitor without its corresponding grant.
    public func beginDailyAllowanceGrant(minutes: Int, at now: Date? = nil,
        calendar: Calendar = .current,
        register: @Sendable (LockState, Date, MonitoringSchedule) throws -> Void,
        rollback: @Sendable (String) -> Void
    ) throws {
        let original = try load()
        let start = now ?? Date()
        guard original.activeNormalLockBlockingDailyAllowance(at: start) == nil else {
            throw DailyAllowanceError.blockedByNormalLock
        }
        var state = original
        let grant = try state.dailyAllowance.beginGrant(minutes: minutes, at: start, calendar: calendar)
        try MonitoringSchedule.validateCapacity(for: state, at: start)
        try register(original, start, MonitoringSchedule.allowanceExpiry(for: grant))
        do {
            let commit = now ?? Date()
            guard state.dailyAllowance.hasSubscription(at: commit), grant.contains(commit),
                  state.activeNormalLockBlockingDailyAllowance(at: commit) == nil else {
                throw DailyAllowanceError.invalidGrant
            }
            try repository.save(state)
        } catch {
            rollback(grant.monitoringName)
            throw error
        }
    }

    public func setDailyAllowanceSubscriptionExpiry(_ expiry: Date?, calendar: Calendar = .current) throws {
        if expiry == nil { revocationPending = true }
        try repository.saveSubscriptionExpiry(expiry)
        revocationPending = false
        // Only legacy configured policies lack a time zone. Expiry is independent of this migration.
        if expiry != nil {
            try? update { state in
                if state.dailyAllowance.isConfigured { state.dailyAllowance.saveDayTimeZoneIfNeeded(from: calendar) }
            }
        }
    }

    public func configureDailyAllowance(_ policy: DailyAllowancePolicy, at now: Date = Date(), calendar: Calendar = .current) throws {
        try update { state in
            let hadEnabledPolicy = state.dailyAllowance.hasEnabledPolicy(at: now)
            try state.dailyAllowance.configure(policy, at: now, calendar: calendar)
            if !hadEnabledPolicy, policy.isEnabled {
                try MonitoringSchedule.validateCapacity(for: state, at: now)
            }
        }
    }

    public func endDailyAllowanceGrant(id: UUID, at now: Date = Date(), calendar: Calendar = .current) throws {
        try update { state in
            try state.dailyAllowance.endGrant(id: id, at: now, calendar: calendar)
        }
    }

    @discardableResult
    public func saveTargetSelection(_ selection: LockTargetSelectionRef, now: Date? = nil) throws -> LockTargetSelectionRef {
        try update { state in
            guard state.activeLocks(at: now ?? Date()).isEmpty else {
                throw LockValidationError.activeLockIsImmutable
            }
            var savedSelection = selection
            if let tokenData = selection.tokenData,
               let existing = state.targetSelections.last(where: { $0.tokenData == tokenData }) {
                savedSelection.id = existing.id
            }

            if let index = state.targetSelections.firstIndex(where: { $0.id == savedSelection.id }) {
                state.targetSelections[index] = savedSelection
            } else {
                state.targetSelections.append(savedSelection)
            }
            state.selectedTargetID = savedSelection.id
            return savedSelection
        }
    }

    public func selectTarget(id: UUID, now: Date? = nil) throws {
        try update { state in
            guard state.activeLocks(at: now ?? Date()).isEmpty else {
                throw LockValidationError.activeLockIsImmutable
            }
            guard state.targetSelections.contains(where: { $0.id == id }) else {
                throw RecentLockTargetError.targetSelectionNotFound
            }
            state.selectedTargetID = id
        }
    }

    public func targetSelection(id: UUID) throws -> LockTargetSelectionRef? {
        try repository.load().targetSelections.last { $0.id == id }
    }

    public func recordRecentLockTarget(targetSelectionID: UUID, usedAt: Date) throws {
        try update { state in
            guard let selectedTarget = state.targetSelections.last(where: { $0.id == targetSelectionID }) else {
                throw RecentLockTargetError.targetSelectionNotFound
            }

            let matchingTargetIDs = Set(
                state.targetSelections
                    .filter { target in
                        if target.id == targetSelectionID {
                            return true
                        }
                        guard let tokenData = selectedTarget.tokenData else {
                            return false
                        }
                        return target.tokenData == tokenData
                    }
                    .map(\.id)
            )

            if let index = state.recentLockTargets.firstIndex(where: { matchingTargetIDs.contains($0.targetSelectionID) }) {
                state.recentLockTargets[index].targetSelectionID = targetSelectionID
                state.recentLockTargets[index].lastUsedAt = usedAt
            } else {
                state.recentLockTargets.append(
                    RecentLockTarget(targetSelectionID: targetSelectionID, lastUsedAt: usedAt)
                )
            }

        }
    }

    public func setRecentLockTargetPinned(id: UUID, pinned: Bool, at date: Date? = nil) throws {
        try update { state in
            guard let index = state.recentLockTargets.firstIndex(where: { $0.id == id }) else {
                throw RecentLockTargetError.recentTargetNotFound
            }

            if pinned,
               !state.recentLockTargets[index].isPinned,
               state.recentLockTargets.filter(\.isPinned).count >= 3 {
                throw RecentLockTargetError.pinnedTargetLimitReached
            }

            state.recentLockTargets[index].pinnedAt = pinned ? (date ?? Date()) : nil
        }
    }

    public func deleteRecentLockTarget(id: UUID) throws {
        try update { state in
            guard state.recentLockTargets.contains(where: { $0.id == id }) else {
                throw RecentLockTargetError.recentTargetNotFound
            }

            state.recentLockTargets.removeAll { $0.id == id }
        }
    }

    public func createRule(_ request: LockCreationRequest, now: Date? = nil) throws -> LockRule {
        try update { state in
            let now = now ?? Date()
            let rule = try LockPlanner().makeRule(from: request, now: now, existingState: state)
            state.rules.append(rule)
            try MonitoringSchedule.validateCapacity(for: state, at: now)
            return rule
        }
    }

    public func replaceRule(_ replacement: LockRule, now: Date? = nil) throws {
        try update { state in
            guard let index = state.rules.firstIndex(where: { $0.id == replacement.id }) else {
                throw LockValidationError.ruleNotFound
            }
            let original = state.rules[index]
            let now = now ?? Date()
            let previousCount = MonitoringSchedule.requiredActivityCount(for: state, at: now)
            try state.validateEditable(original, at: now)
            let planner = LockPlanner()
            state.rules[index] = try original.kind == .recurring
                ? planner.validateRecurringReplacement(replacement, replacing: original, now: now,
                    existingState: state, enabled: replacement.status == .scheduled)
                : planner.validateScheduledReplacement(replacement, replacing: original, now: now,
                    existingState: state)
            try MonitoringSchedule.validateCapacity(for: state, at: now, previousCount: previousCount)
        }
    }

    public func deleteRule(id: UUID, now: Date? = nil) throws {
        try update { state in
            guard let index = state.rules.firstIndex(where: { $0.id == id }) else { return }
            let rule = state.rules[index]
            let now = now ?? Date()
            if rule.isOneShot {
                try state.validateEditable(rule, at: now)
            } else if let active = state.activeLocks(at: now).first(where: { $0.id == id }) {
                state.rules[index].scheduledDeletionAt = active.endsAt
                return
            }
            state.rules.removeAll { $0.id == id }
            state.wakeState.requests.removeAll { $0.ruleID == id }
        }
    }

    public func cancelScheduledDeletion(id: UUID, now: Date? = nil) throws {
        try update { state in
            guard let index = state.rules.firstIndex(where: { $0.id == id }),
                  state.rules[index].recurrence != nil,
                  let deletion = state.rules[index].scheduledDeletionAt
            else { throw LockValidationError.ruleNotFound }
            let now = now ?? Date()
            guard now < deletion else { throw LockValidationError.ruleNotFound }

            var restored = state.rules[index]
            restored.scheduledDeletionAt = nil
            // Keep the original identity so occurrence-specific wakes still shorten this rule.
            guard !LockPlanner().overlaps(rule: restored, existingState: state, now: now) else {
                throw LockValidationError.overlappingLock
            }
            state.rules[index] = restored
            try MonitoringSchedule.validateCapacity(for: state, at: now)
        }
    }

    @discardableResult
    public func scheduleFreeWake(for lock: ActiveLock, at now: Date? = nil) throws -> WakeRequest {
        try update { state in
            let now = now ?? Date()
            let active = try activeOccurrence(matching: lock, in: state, at: now)
            guard active.endsAt.timeIntervalSince(now) > WakePolicy.freeDelay else {
                throw WakeError.freeWakeUnavailable
            }
            if let existing = state.wakeState.request(for: active) {
                return existing
            }
            state.wakeState.requests.removeAll { $0.matches(active) }
            let request = WakeRequest(
                ruleID: active.id,
                occurrenceStartedAt: active.startedAt,
                requestedAt: now,
                wakesAt: now.addingTimeInterval(WakePolicy.freeDelay)
            )
            state.wakeState.requests.append(request)
            try MonitoringSchedule.validateCapacity(for: state, at: now)
            return request
        }
    }

    public func cancelFreeWake(for lock: ActiveLock, at now: Date? = nil) throws {
        try update { state in
            let now = now ?? Date()
            _ = try activeOccurrence(matching: lock, in: state, at: now)
            let originalCount = state.wakeState.requests.count
            state.wakeState.requests.removeAll { $0.matches(lock) && $0.wakesAt > now }
            guard state.wakeState.requests.count != originalCount else { throw WakeError.noWakeRequest }
            guard let rule = state.rules.first(where: { $0.id == lock.id }),
                  !LockPlanner().overlaps(rule: rule, existingState: state, now: now)
            else { throw LockValidationError.overlappingLock }
        }
    }

    private func activeOccurrence(matching lock: ActiveLock, in state: LockState, at now: Date) throws -> ActiveLock {
        guard let rule = state.rules.first(where: { $0.id == lock.id }),
              rule.isScheduled(at: now),
              let active = rule.occurrence(containing: now),
              active.startedAt == lock.startedAt,
              now < state.wakeState.effectiveEnd(of: active)
        else { throw WakeError.activeLockNotFound }
        return active
    }

    private func update<T>(_ body: (inout LockState) throws -> T) throws -> T {
        let original = try load()
        var state = original
        let result = try body(&state)
        if state != original { try repository.save(state) }
        return result
    }
}

private extension LockState {
    mutating func removeRulesDeleted(at date: Date) {
        let deletedIDs = Set(rules.filter { $0.isDeleted(at: date) }.map(\.id))
        guard !deletedIDs.isEmpty else { return }
        rules.removeAll { deletedIDs.contains($0.id) }
        wakeState.requests.removeAll { deletedIDs.contains($0.ruleID) }
    }
}
