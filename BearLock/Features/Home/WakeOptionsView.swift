import BearLockCore
import SwiftUI

struct WakeOptionsDialog: ViewModifier {
    @EnvironmentObject private var model: BearLockAppModel
    @Binding var target: ActiveLock?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Wake the bear",
            isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
            titleVisibility: .visible,
            presenting: target
        ) { activeLock in
            wakeActions(for: activeLock)
            Button("Cancel", role: .cancel) {
                target = nil
            }
        } message: { activeLock in
            Text(dialogMessage(for: activeLock))
        }
    }

    @ViewBuilder
    private func wakeActions(for activeLock: ActiveLock) -> some View {
        if model.freeWakeRequest(for: activeLock) != nil {
            Button("Cancel wake-up", role: .destructive) {
                Task { await model.cancelFreeWake(for: activeLock) }
            }
            .accessibilityIdentifier("cancel-free-wake")
        } else {
            if activeLock.remainingTime(at: Date()) > WakePolicy.freeDelay {
                Button("Wake in 30 minutes for free") {
                    Task { _ = await model.scheduleFreeWake(for: activeLock) }
                }
                .disabled(model.isHandlingWake)
                .accessibilityIdentifier("schedule-free-wake")
            }
        }
    }

    private func dialogMessage(for activeLock: ActiveLock) -> String {
        guard model.lockState.activeLocks(at: Date()).contains(where: {
            $0.id == activeLock.id && $0.startedAt == activeLock.startedAt
        }) else {
            return L10n.string("This lock has already ended.")
        }
        if let request = model.freeWakeRequest(for: activeLock) {
            return L10n.format("Wakes at %@", request.wakesAt.formatted(date: .omitted, time: .shortened))
        }
        return L10n.string("A wake-up ends only the current lock. Future repeating locks stay scheduled.")
    }
}

extension View {
    func wakeOptionsDialog(target: Binding<ActiveLock?>) -> some View {
        modifier(WakeOptionsDialog(target: target))
    }
}
