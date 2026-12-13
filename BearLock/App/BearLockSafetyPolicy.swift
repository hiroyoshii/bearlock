import BearLockCore
import Foundation

enum BearLockSafetyPolicy {
    static var maximumDuration: TimeInterval? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing") || arguments.contains("--screenshot") {
            return nil
        }
        return 5 * 60
        #else
        return nil
        #endif
    }

    static var diagnosticsText: String {
        if let maximumDuration {
            return L10n.format("Debug safety: max %d min", Int(maximumDuration / 60))
        }
        return L10n.string("Uses selected schedule")
    }

    static func validate(_ request: LockCreationRequest) throws {
        switch request {
        case let .now(duration, _), let .delayed(_, duration, _), let .fixed(_, duration, _):
            try validateDuration(duration)
        case let .recurring(recurrence, _):
            try validateRecurring(recurrence, enabled: true)
        }
    }

    static func validateRecurring(_ recurrence: RecurrenceRule, enabled: Bool) throws {
        guard enabled else { return }
        let minimum = MonitoringSchedule.minimumIntervalMinutes
        guard recurrence.duration >= TimeInterval(minimum * 60) else {
            throw BearLockSafetyError.repeatTooShort(minimumMinutes: minimum)
        }
        try validateDuration(recurrence.duration)
    }

    static func validateDuration(_ duration: TimeInterval) throws {
        guard let maximumDuration else {
            return
        }

        if duration > maximumDuration {
            throw BearLockSafetyError.durationTooLong(maximumMinutes: Int(maximumDuration / 60))
        }
    }
}

enum BearLockSafetyError: LocalizedError {
    case durationTooLong(maximumMinutes: Int)
    case repeatTooShort(minimumMinutes: Int)

    var errorDescription: String? {
        switch self {
        case let .repeatTooShort(minimumMinutes):
            return L10n.format("Repeating locks must last at least %d min.", minimumMinutes)
        case let .durationTooLong(maximumMinutes):
            return L10n.format("Debug safety limit: lock duration is max %d min.", maximumMinutes)
        }
    }
}
