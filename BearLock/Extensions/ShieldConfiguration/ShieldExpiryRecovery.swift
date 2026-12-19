import BearLockCore
import Foundation

struct ShieldExpiryRecovery {
    func reconcile() -> LockState? {
        do {
            let state = try ManagedSettingsShieldController().reconcileLatest().state
            DiagnosticsLogger.shared.record("ShieldRecovery.reconcile")
            return state
        } catch {
            DiagnosticsLogger.shared.record("ShieldRecovery.failed", level: .error, detail: String(describing: error))
            return nil
        }
    }
}
