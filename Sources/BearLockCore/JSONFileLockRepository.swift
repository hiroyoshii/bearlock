import Foundation

public enum LockRepositoryError: Error {
    case corruptState(URL)
}

/// The app is the sole writer. Extensions only read the atomically replaced snapshot, so
/// readers always observe either the previous complete state or the next complete state.
public final class JSONFileLockRepository: LockRepository, @unchecked Sendable {
    private let fileURL: URL?

    private var subscriptionURL: URL? { fileURL?.appendingPathExtension("subscription") }

    public init(fileURL: URL?) { self.fileURL = fileURL }

    // Subscription changes must not depend on rewriting the (potentially large) schedules.
    // An empty file records revocation, including for snapshots with a legacy inline expiry.
    public func saveSubscriptionExpiry(_ expiry: Date?) throws {
        guard let url = subscriptionURL else { throw CocoaError(.fileWriteNoPermission) }
        let data = try expiry.map { try JSONEncoder().encode($0) } ?? Data()
        if (try? Data(contentsOf: url)) == data { return }
        // Truncating an existing expiry needs no replacement file when storage is full.
        try write(data, to: url, options: expiry == nil ? [] : .atomic)
    }

    public func load() throws -> LockState {
        guard let fileURL, let subscriptionURL else { throw CocoaError(.fileReadNoPermission) }
        var state = try loadSchedules(at: fileURL)
        do {
            let data = try Data(contentsOf: subscriptionURL)
            state.dailyAllowance.subscriptionExpiresAt = try? JSONDecoder().decode(Date.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Before the first StoreKit sync, retain the verified expiry in older snapshots.
        } catch {
            // An unreadable entitlement cannot authorize daily blocking or disable regular locks.
            state.dailyAllowance.subscriptionExpiresAt = nil
        }
        return state
    }

    private func loadSchedules(at fileURL: URL) throws -> LockState {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return LockState()
        }
        // I/O errors propagate unchanged. Never turn inaccessible data into an empty state.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date")
            }
            return date
        }
        do {
            return try decoder.decode(LockState.self, from: data)
        } catch is DecodingError {
            // Keep the original in place: subsequent reads must not silently unlock or
            // overwrite it. Preserve one diagnostic copy until the original is repaired.
            let backup = fileURL.deletingPathExtension().appendingPathExtension("corrupt.json")
            if (try? Data(contentsOf: backup)) != data {
                try data.write(to: backup, options: .atomic)
            }
            throw LockRepositoryError.corruptState(fileURL)
        }
    }

    public func save(_ state: LockState) throws {
        guard let fileURL else { throw CocoaError(.fileWriteNoPermission) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: date))
        }
        var schedules = state
        if let subscriptionURL, FileManager.default.fileExists(atPath: subscriptionURL.path) {
            schedules.dailyAllowance.subscriptionExpiresAt = nil
        }
        try write(encoder.encode(schedules), to: fileURL, options: .atomic)
    }

    private func write(_ data: Data, to fileURL: URL, options: Data.WritingOptions) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: fileURL, options: options.union(.completeFileProtectionUntilFirstUserAuthentication))
        #else
        try data.write(to: fileURL, options: options)
        #endif
    }
}
