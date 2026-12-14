import BearLockCore
import FamilyControls
import Foundation
import ManagedSettings

protocol ShieldControlling: Sendable {
    func reconcile(state: LockState, at date: Date) throws
}

struct ManagedSettingsShieldController: ShieldControlling {
    private let decode: @Sendable (LockTargetSelectionRef) throws -> FamilyActivitySelection

    init(decode: @escaping @Sendable (LockTargetSelectionRef) throws -> FamilyActivitySelection = { try $0.decodedSelection() }) {
        self.decode = decode
    }

    func reconcile(state: LockState, at date: Date = Date()) throws {
        // A private-directory fallback must never be mistaken for empty shared state.
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier) != nil else {
            throw CocoaError(.fileReadNoPermission)
        }

        let existingNames: Set<ManagedSettingsStore.Name>?
        if #available(iOS 26.5, *) {
            existingNames = ManagedSettingsStore.stores.filter { $0.rawValue.hasPrefix("bearlock.") }
        } else {
            existingNames = nil
        }
        defer {
            if #available(iOS 26.5, *), let existingNames {
                let desiredNames = state.shieldStoreNames(at: date)
                ManagedSettingsStore.deleteStores(existingNames.filter { !desiredNames.contains($0.rawValue) })
            }
        }
        try reconcile(state: state, at: date, existingStoreNames: existingNames.map { Set($0.map(\.rawValue)) },
            write: write)
    }

    func reconcile(state: LockState, at date: Date, existingStoreNames: Set<String>?,
                   write: (String, FamilyActivitySelection?) -> Void) throws {
        // Older systems cannot enumerate stores. Saved rules still identify stores
        // that may need clearing after a missed end callback.
        let knownNames = existingStoreNames ?? Set(state.rules.flatMap(\.shieldStoreNames))
        let desired = state.shieldStoreNames(at: date)
        // Historical stores can only be cleared. Avoid searching all rules again for each one.
        defer {
            for name in knownNames.subtracting(desired) { write(name, nil) }
        }
        try reconcile(state: state, at: date, storeNames: desired, write: write)
    }

    private func reconcile(state: LockState, at date: Date, storeNames: Set<String>,
                   write: (String, FamilyActivitySelection?) -> Void) throws {
        var failure: Error?
        var clears: [String] = []
        for name in storeNames.sorted() {
            do {
                if let decision = try state.shieldSlotDecision(named: name, at: date) {
                    try write(name, decode(decision.selection))
                } else {
                    clears.append(name)
                }
            } catch {
                failure = failure ?? error
            }
        }
        // Apply the incoming shield before clearing the outgoing one at a handoff.
        for name in clears { write(name, nil) }
        if let failure { throw failure }
    }

    private func write(_ name: String, _ selection: FamilyActivitySelection?) {
        let store = ManagedSettingsStore(named: .init(name))
        if let selection {
            apply(selection, to: store)
        } else if store.shield.applications != nil || store.shield.applicationCategories != nil || store.shield.webDomains != nil {
            store.clearAllSettings()
        }
    }

    /// A monitor callback only reconciles its own named store. Its start/end label is irrelevant.
    func reconcile(storeName: String, state: LockState, at date: Date = Date()) throws {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier) != nil else {
            throw CocoaError(.fileReadNoPermission)
        }
        try reconcile(state: state, at: date, storeNames: [storeName], write: write)
    }

    private func apply(_ selection: FamilyActivitySelection, to store: ManagedSettingsStore) {
        let apps = selection.applicationTokens.isEmpty ? nil : selection.applicationTokens
        let categories: ShieldSettings.ActivityCategoryPolicy<Application>? = selection.categoryTokens.isEmpty ? nil : .specific(selection.categoryTokens)
        let domains = selection.webDomainTokens.isEmpty ? nil : selection.webDomainTokens
        if store.shield.applications != apps { store.shield.applications = apps }
        if store.shield.applicationCategories != categories { store.shield.applicationCategories = categories }
        if store.shield.webDomains != domains { store.shield.webDomains = domains }
    }
}
