import BearLockCore
import DeviceActivity
import Foundation

protocol ScheduleControlling: Sendable {
    func synchronize(_ state: LockState, at now: Date) -> MonitoringSchedule.Update
    func register(_ schedule: MonitoringSchedule) throws -> Bool
    func stopMonitoring(_ name: String) throws
}

struct DeviceActivityScheduleController: ScheduleControlling, @unchecked Sendable {
    private let center = DeviceActivityCenter()

    func synchronize(_ state: LockState, at now: Date) -> MonitoringSchedule.Update {
        let existing = center.activities.compactMap { name -> MonitoringSchedule? in
            guard let schedule = center.schedule(for: name) else { return nil }
            return MonitoringSchedule(name: name.rawValue, start: schedule.intervalStart,
                end: schedule.intervalEnd, repeats: schedule.repeats)
        }
        return MonitoringSchedule.synchronize(desired: MonitoringSchedule.desired(for: state, at: now), existing: existing,
            start: startMonitoring, stop: stopAndClear)
    }

    func register(_ schedule: MonitoringSchedule) throws -> Bool {
        if center.activities.contains(DeviceActivityName(schedule.name)) { return false }
        try startMonitoring(schedule)
        return true
    }

    private func startMonitoring(_ schedule: MonitoringSchedule) throws {
        DiagnosticsLogger.shared.record("Schedule.register.begin", detail: schedule.name)
        try center.startMonitoring(DeviceActivityName(schedule.name), during: DeviceActivitySchedule(
            intervalStart: schedule.start, intervalEnd: schedule.end, repeats: schedule.repeats))
        DiagnosticsLogger.shared.record("Schedule.register.returned", detail: schedule.name)
    }

    func stopMonitoring(_ name: String) throws {
        center.stopMonitoring([DeviceActivityName(name)])
        DiagnosticsLogger.shared.record("Schedule.stop.returned", detail: name)
    }

    private func stopAndClear(_ name: String) throws {
        try stopMonitoring(name)
        // Only normal activities have a same-named shield. Recheck the latest
        // rule under the same coordination as the extensions before clearing it.
        if !name.hasPrefix("bearlock.daily."), !name.hasPrefix("bearlock.wake.") {
            _ = try ManagedSettingsShieldController().reconcileLatest(storeName: name)
        }
    }
}
