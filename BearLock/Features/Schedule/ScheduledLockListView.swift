import BearLockCore
import SwiftUI

struct ScheduledLockListView: View {
    @EnvironmentObject private var model: BearLockAppModel
    @State private var pendingDeletion: LockRule?
    @State private var showsDeleteConfirmation = false
    @State private var editingSheet: ScheduledLockEditSheet?
    var onWake: (ActiveLock) -> Void = { _ in }

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 12) {
            Text("Configured Locks")
                .font(.headline)
                .foregroundStyle(AppTheme.navy)

            if let active = model.activeLock, active.isActive(at: now), model.authorizationStatus == .approved,
               !model.targetsNeedingRepair.contains(where: { $0.id == active.targetSelectionID }) {
                ActiveLockView(activeLock: active, onWake: { onWake(active) })
            }

            if model.lockState.dailyAllowance.isConfigured {
                DailyAllowanceLockRow(now: now)
            }

            if scheduledRules(at: now).isEmpty {
                if model.activeLock == nil && !model.lockState.dailyAllowance.isConfigured {
                    Text("No scheduled locks.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.navy.opacity(0.58))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(AppTheme.snow, in: RoundedRectangle(cornerRadius: 8))
                }
            } else {
                ForEach(scheduledRules(at: now)) { rule in
                    ScheduledLockRow(
                        rule: rule,
                        canEdit: canEdit(rule, at: now),
                        now: now,
                        onEdit: {
                            if rule.kind == .recurring {
                                editingSheet = .recurring(rule)
                            } else {
                                editingSheet = .oneShot(rule)
                            }
                        },
                        onDelete: {
                            pendingDeletion = rule
                            showsDeleteConfirmation = true
                        },
                        onCancelDeletion: {
                            Task { await model.cancelScheduledDeletion(rule) }
                        }
                    )
                }
            }
        }
        .confirmationDialog("Delete this schedule?", isPresented: $showsDeleteConfirmation, titleVisibility: .visible) {
            Button(role: .destructive) {
                guard let rule = pendingDeletion else { return }
                pendingDeletion = nil
                Task { await model.deleteScheduledRule(rule) }
            } label: {
                Text(LocalizedStringKey(pendingDeletionActiveLock == nil ? "Delete" : "Delete After This Lock"))
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: {
            if let active = pendingDeletionActiveLock {
                Text(L10n.format("This lock will continue until %@. The schedule and future repeating locks will then be deleted.",
                    active.endsAt.formatted(date: .abbreviated, time: .shortened)))
            } else if let interval = pendingDeletion?.displayInterval(at: Date()) {
                Text("\(interval.start.formatted()) → \(interval.end.formatted())")
            }
        }
        .sheet(item: $editingSheet) { sheet in
            switch sheet {
            case let .oneShot(rule):
                ScheduledLockEditorView(
                    rule: rule,
                    isSaving: model.isUpdatingLock,
                    onCancel: {
                        editingSheet = nil
                    },
                    onSave: { startsAt, duration in
                        Task {
                            let didUpdate = await model.updateScheduledRule(rule, startsAt: startsAt, duration: duration)
                            if didUpdate.isSaved {
                                editingSheet = nil
                            }
                        }
                    }
                )
            case let .recurring(rule):
                RecurringRuleEditorView(
                    rule: rule,
                    isSaving: model.isUpdatingLock,
                    onCancel: {
                        editingSheet = nil
                    },
                    onSave: { recurrence, enabled in
                        Task {
                            let didUpdate = await model.updateRecurringRule(rule, recurrence: recurrence, enabled: enabled)
                            if didUpdate.isSaved {
                                editingSheet = nil
                            }
                        }
                    }
                )
            }
        }
    }

    private func scheduledRules(at date: Date) -> [LockRule] {
        model.lockState.rules
            .filter { !$0.isDeleted(at: date) && $0.kind != .immediate && (!$0.isOneShot || $0.single!.endsAt > date) }
            .sorted { ($0.displayInterval(at: date)?.start ?? .distantFuture) < ($1.displayInterval(at: date)?.start ?? .distantFuture) }
    }

    private func canEdit(_ rule: LockRule, at date: Date) -> Bool {
        (try? model.lockState.validateEditable(rule, at: date)) != nil &&
            (rule.kind == .recurring || rule.single!.startsAt > date)
    }

    private var pendingDeletionActiveLock: ActiveLock? {
        guard let rule = pendingDeletion, rule.kind == .recurring else { return nil }
        return model.lockState.activeLocks(at: Date()).first { $0.id == rule.id }
    }
}

private struct DailyAllowanceLockRow: View {
    @EnvironmentObject private var model: BearLockAppModel
    @State private var isEditing = false
    @State private var isChoosingUnlockDuration = false
    let now: Date

    private var allowance: DailyAllowanceState { model.lockState.dailyAllowance }

    var body: some View {
        let state = model.lockState.dailyAllowanceAccessState(at: now)
        let policy = allowance.policy(at: now)
        VStack(alignment: .leading, spacing: 10) {
            if policy.isEnabled && (model.authorizationStatus != .approved ||
                model.targetsNeedingRepair.contains(where: { $0.id == policy.targetSelection?.id })) {
                Text("Some targets cannot be blocked. Select them again in Repair locks.")
            } else if state == .subscriptionRequired {
                Text("Always Lock").font(.headline.bold()).foregroundStyle(AppTheme.navy)
                    .accessibilityIdentifier("always-lock-row")
                Text("Usage limits are paused until your subscription is verified.")
                    .font(.caption)
                UsageLimitsSubscriptionView()
            } else if isEditing {
                DailyAllowanceEditorView(
                    policy: allowance.policyForEditing(at: now),
                    currentEnabled: policy.isEnabled,
                    effectiveDate: allowance.nextDayBoundary(at: now),
                    onCancel: { isEditing = false },
                    onSaved: { isEditing = false }
                )
            } else {
                HStack {
                    Text("Always Lock").font(.headline.bold()).foregroundStyle(AppTheme.navy)
                        .accessibilityIdentifier("always-lock-row")
                    Spacer()
                    Text(statusText(state))
                        .font(.caption.weight(.semibold)).foregroundStyle(AppTheme.steel)
                }
                HStack {
                    Spacer()
                    Button("Edit") { isEditing = true }
                        .accessibilityIdentifier("always-lock-edit-button")
                }
                if policy.isEnabled {
                    Text(L10n.format("Today's allowance: %d min remaining", allowance.remainingMinutes(at: now)))
                        .font(.title3.bold().monospacedDigit()).foregroundStyle(AppTheme.navy)
                        .accessibilityIdentifier("daily-allowance-balance")
                }
                Text(L10n.format("Daily limit: %d min", policy.dailyLimitMinutes))
                    .font(.caption).foregroundStyle(AppTheme.steel)
                stateActions(state)
                pendingChange
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(AppTheme.snow, in: RoundedRectangle(cornerRadius: 8))
        .sheet(isPresented: $isChoosingUnlockDuration) {
            DailyAllowanceDurationSheet(maximumMinutes: allowance.maximumGrantMinutes(at: Date()))
        }
    }

    @ViewBuilder
    private func stateActions(_ state: DailyAllowanceAccessState) -> some View {
        switch state {
            case let .temporarilyUnlocked(grant):
                if model.monitoringUpdateFailed {
                    Text("Shield update pending.")
                        .font(.caption).foregroundStyle(AppTheme.steel)
                } else {
                    Image("BearVisualForcedAwake")
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 220)
                        .accessibilityLabel("Bear eating honey")
                        .accessibilityIdentifier("temporary-unlock-honey-bear")
                }
                let deadline = model.monitoringUpdateFailed ? "Unlock ends at %@" : "Relocks at %@"
                Text(L10n.format(deadline, dailyAllowanceExpiryDisplay(grant.expiresAt)))
                    .font(.caption).foregroundStyle(AppTheme.steel)
                Button("End temporary unlock") { Task { _ = await model.endDailyAllowanceGrant(id: grant.id) } }
                    .buttonStyle(.borderedProminent).disabled(model.isUpdatingLock)
            case .available:
                HStack {
                    ForEach(allowance.availableDurations(at: now), id: \.self) { minutes in
                        Button(L10n.format("%d min unlock", minutes)) { Task { _ = await model.beginDailyAllowanceGrant(minutes: minutes) } }
                            .buttonStyle(.bordered).disabled(model.isUpdatingLock)
                            .accessibilityIdentifier("daily-allowance-grant-\(minutes)")
                    }
                }
                if allowance.maximumGrantMinutes(at: now) > DailyAllowanceState.minimumGrantMinutes {
                    Button("Choose unlock duration") { isChoosingUnlockDuration = true }
                        .buttonStyle(.bordered)
                        .disabled(model.isUpdatingLock)
                        .accessibilityIdentifier("daily-allowance-custom-unlock")
                }
                Text("End early to return each full unused minute.")
                    .font(.caption).foregroundStyle(AppTheme.steel)
            case .blockedByNormalLock:
                if let grant = allowance.activeGrant(at: now) {
                    Text("Regular lock prevents access to these targets.")
                        .font(.caption).foregroundStyle(AppTheme.steel)
                    Text(L10n.format("Relocks at %@", dailyAllowanceExpiryDisplay(grant.expiresAt)))
                        .font(.caption).foregroundStyle(AppTheme.steel)
                    Button("End temporary unlock") { Task { _ = await model.endDailyAllowanceGrant(id: grant.id) } }
                        .buttonStyle(.borderedProminent).disabled(model.isUpdatingLock)
                } else {
                    Text("Regular lock prevents access to these targets. No allowance was used.")
                        .font(.caption).foregroundStyle(AppTheme.steel)
                }
            case .exhausted:
                if allowance.remainingMinutes(at: now) > 0 {
                    Text(L10n.format("Unlocks require at least %d min.", DailyAllowanceState.minimumGrantMinutes))
                        .font(.caption).foregroundStyle(AppTheme.steel)
                }
                resetTime
            case .dayBoundaryTooClose:
                Text("Unlock requests are closed for today.").font(.caption).foregroundStyle(AppTheme.steel)
                resetTime
            case .disabled:
                Text("Stopped")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.steel)
            case .notConfigured, .subscriptionRequired:
                EmptyView()
        }
    }

    @ViewBuilder
    private var resetTime: some View {
        if let boundary = allowance.nextDayBoundary(at: now) {
            Text(L10n.format("Resets at %@", dailyAllowanceExpiryDisplay(boundary)))
                .font(.caption).foregroundStyle(AppTheme.steel)
        }
    }

    @ViewBuilder
    private var pendingChange: some View {
        if let pending = allowance.upcomingPolicy(at: now) {
            let date = pending.effectiveAt.formatted(date: .abbreviated, time: .shortened)
            Text(pending.policy.isEnabled
                ? L10n.format("From %@: daily limit %d min", date, pending.policy.dailyLimitMinutes)
                : L10n.format("Stops at %@", date))
                .font(.caption).foregroundStyle(AppTheme.steel)
                .accessibilityIdentifier("daily-allowance-pending-policy")
            Text(L10n.format("Scheduled target: %@", pending.policy.targetSelection?.displayName ?? L10n.string("No targets selected")))
                .font(.caption).foregroundStyle(AppTheme.steel)
        }
    }

    private func statusText(_ state: DailyAllowanceAccessState) -> String {
        switch state {
        case .temporarilyUnlocked:
            return model.monitoringUpdateFailed ? L10n.string("Unlock saved") : L10n.string("Temporarily unlocked")
        case .blockedByNormalLock: return L10n.string("Regular lock active")
        case .exhausted, .dayBoundaryTooClose, .available: return L10n.string("Locked")
        case .disabled: return L10n.string("Stopped")
        case .notConfigured: return L10n.string("Not configured")
        case .subscriptionRequired: return L10n.string("Subscription required")
        }
    }
}

private struct DailyAllowanceDurationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: BearLockAppModel
    @State private var minutes = DailyAllowanceState.minimumGrantMinutes
    @State private var rejected = false
    let maximumMinutes: Int

    var body: some View {
        let minimum = DailyAllowanceState.minimumGrantMinutes
        NavigationStack {
            Form {
                if maximumMinutes >= minimum {
                    Picker("Duration", selection: $minutes) {
                        ForEach(minimum...maximumMinutes, id: \.self) { duration in
                            Text(L10n.format("%d min", duration)).tag(duration)
                        }
                    }
                    .pickerStyle(.wheel)
                    Text(L10n.format("You can unlock for up to %d min today.", maximumMinutes))
                        .font(.footnote)
                }
                if maximumMinutes < minimum || rejected {
                    Text("Could not start a temporary unlock. Check the remaining allowance and try again.")
                        .font(.footnote)
                }
            }
            .navigationTitle("Choose unlock duration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Unlock") {
                        Task {
                            let outcome = await model.beginDailyAllowanceGrant(minutes: minutes)
                            if outcome.isSaved { dismiss() }
                            else { rejected = true }
                        }
                    }
                    .disabled(minutes > maximumMinutes || model.isUpdatingLock)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private func dailyAllowanceExpiryDisplay(_ date: Date) -> String {
    if Calendar.current.isDateInToday(date) {
        return date.formatted(date: .omitted, time: .shortened)
    }
    return date.formatted(date: .abbreviated, time: .shortened)
}

private enum ScheduledLockEditSheet: Identifiable {
    case oneShot(LockRule)
    case recurring(LockRule)

    var id: String {
        switch self {
        case let .oneShot(rule):
            return "one-shot-\(rule.id.uuidString)"
        case let .recurring(rule):
            return "recurring-\(rule.id.uuidString)"
        }
    }
}

private struct ScheduledLockRow: View {
    let rule: LockRule
    let canEdit: Bool
    let now: Date
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onCancelDeletion: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .foregroundStyle(AppTheme.steel)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedStringKey(title))
                    .font(.subheadline.bold())
                    .foregroundStyle(AppTheme.navy)
                if let interval = rule.displayInterval(at: now) {
                    Text("\(interval.start.formatted(date: .abbreviated, time: .shortened)) -> \(interval.end.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(AppTheme.navy.opacity(0.62))
                }
                if let deletion = rule.scheduledDeletionAt {
                    Text(L10n.format("Deletion scheduled for %@. This lock will continue until then.",
                        deletion.formatted(date: .abbreviated, time: .shortened)))
                        .font(.caption)
                        .foregroundStyle(AppTheme.steel)
                        .accessibilityIdentifier("scheduled-lock-deletion-summary")
                } else if !canEdit {
                    Text(LocalizedStringKey(rule.kind == .recurring ? "Active. Deleting this schedule takes effect when this lock ends." : "This lock is active. Changes are available after it ends."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.navy.opacity(0.72))
                }
                if rule.status == .disabled {
                    Text("Off")
                        .font(.caption2.bold())
                        .foregroundStyle(AppTheme.steel)
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Button {
                    onEdit()
                } label: {
                    Image(systemName: "pencil")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(!canEdit)
                .accessibilityLabel("Edit scheduled lock")
                .accessibilityIdentifier("scheduled-lock-edit-button")

                if rule.scheduledDeletionAt == nil {
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Image(systemName: "trash")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(rule.kind != .recurring && !canEdit)
                    .accessibilityLabel("Delete scheduled lock")
                    .accessibilityIdentifier("scheduled-lock-delete-button")
                } else {
                    Button {
                        onCancelDeletion()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Cancel scheduled deletion")
                    .accessibilityIdentifier("scheduled-lock-deletion-cancel-button")
                }
            }
        }
        .padding(14)
        .background(AppTheme.snow, in: RoundedRectangle(cornerRadius: 8))
    }

    private var title: String {
        switch rule.kind {
        case .immediate: return "Now"
        case .delayed: return "Starts later"
        case .fixedDateTime: return "Date & Time"
        case .recurring: return "Repeats"
        }
    }

    private var iconName: String {
        rule.kind == .recurring ? "repeat" : "calendar"
    }
}

private extension LockRule {
    func displayInterval(at date: Date) -> DateInterval? {
        nextInterval(after: date) ?? single?.interval
    }
}
