import BearLockCore
import DeviceActivity
import Foundation

final class BearLockMonitorExtension: DeviceActivityMonitor {
    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        handle(activity, callback: "intervalDidStart")
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        handle(activity, callback: "intervalDidEnd")
    }

    private func handle(_ activity: DeviceActivityName, callback: String) {
        let diagnostics = DiagnosticsLogger.shared
        diagnostics.record("DeviceActivity.\(callback)", detail: activity.rawValue)
        guard activity.rawValue.hasPrefix("bearlock.") else { return }
        let name = activity.rawValue
        let normal = !name.hasPrefix("bearlock.daily.") && !name.hasPrefix("bearlock.wake.")
        do {
            let (state, now) = try ManagedSettingsShieldController().reconcileLatest(storeName: normal ? name : nil)
            if name.hasPrefix("bearlock.daily.") {
                let allowance = state.dailyAllowance
                let decision = try allowance.shieldTarget(at: now) == nil ? "clear" : "apply"
                let reason = allowance.hasSubscription(at: now) ? "active" : "inactive"
                AppGroup.recordMonitor(name, callback: callback, result: "\(decision) / \(reason)")
            }
            if state.dailyAllowance.shouldHandleGrantExpiry(named: name, at: now) {
                DeviceActivityCenter().stopMonitoring([activity])
            }
            diagnostics.record("DeviceActivity.\(callback).finished")
        } catch {
            AppGroup.recordMonitor(name, callback: callback, result: "error \((error as NSError).code)")
            diagnostics.recordError("DeviceActivity.\(callback).failed", error: error)
        }
    }
}
