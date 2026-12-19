import Foundation

enum AppGroup {
    static let identifier = "group.com.hiyozoo.bearlock"

    // One local record per daily monitor. Never persist activity IDs, tokens or receipts.
    private static let monitorKinds = ["boundary", "grant", "subscription"]

    static func recordMonitor(_ name: String, callback: String, result: String) {
        guard let kind = monitorKinds.first(where: { name.hasPrefix("bearlock.daily.\($0)") }),
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
        else { return }
        let entry = "\(Date().ISO8601Format()) \(kind) \(callback) \(result)"
        try? Data(entry.utf8).write(to: directory.appending(path: "last-\(kind).txt"),
                                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static var monitorRecords: [String] {
        guard let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
        else { return [] }
        return monitorKinds.compactMap { kind in
            try? String(contentsOf: directory.appending(path: "last-\(kind).txt"), encoding: .utf8)
        }.sorted(by: >)
    }

    static var lockStateURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)?.appending(path: "lock-state.json")
    }
}
