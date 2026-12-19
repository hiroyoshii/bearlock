import StoreKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: BearLockAppModel
    @EnvironmentObject private var subscription: UsageLimitsSubscriptionStore
    @State private var showsSubscriptionManagement = false
    @State private var monitorRecords: [String] = []

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    BearStateVisual(state: .ready, compact: true)
                        .frame(height: 108)
                    Text("Set app locks that end automatically at the chosen time.")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(AppTheme.steel)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(AppTheme.background)
            }

            Section("Data handling") {
                Text("Selections and schedules stay on this device. No accounts, cloud sync, ads, analytics, or tracking.")
                    .font(.body)
            }

            Section("Bear Lock Plus") {
                Button {
                    showsSubscriptionManagement = true
                } label: {
                    Label("Manage subscription", systemImage: "creditcard")
                }
            }

            DisclosureGroup("Repair locks") {
                Text("Check the date and time on this device. Retry reapplies your saved rules without changing them.")
                Button("Retry") {
                    Task {
                        await model.refresh()
                        await subscription.refreshEntitlement(save: model.updateUsageLimitsSubscription)
                    }
                }
                .disabled(model.isRefreshing || model.isUpdatingLock)
                if model.authorizationStatus == .approved {
                    ForEach(model.targetsNeedingRepair, id: \.id) { target in
                        VStack {
                            Text(target.displayName)
                            TargetSelectionButton(prominent: false, repairing: target)
                        }
                    }
                } else {
                    Button("Review access") { Task { await model.requestAuthorization() } }
                }
                Text("Unlock your device after restarting, then retry. If blocking persists, turn off Bear Lock access in Settings > Screen Time. You will need to select targets again.")
                    .font(.caption)
            }

            if !monitorRecords.isEmpty {
                DisclosureGroup("Usage limit diagnostics") {
                    ForEach(monitorRecords, id: \.self) { entry in
                        Text(verbatim: entry).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }

            Section("Information") {
                Link(destination: AppLinks.privacyPolicy) {
                    Label("Privacy Policy", systemImage: "hand.raised")
                }

                Link(destination: AppLinks.support) {
                    Label("Support and FAQ", systemImage: "questionmark.circle")
                }

                LabeledContent("Version", value: appVersion)

                NavigationLink {
                    SupportView()
                } label: {
                    Label("Support Bear Lock", systemImage: "heart")
                }
                .accessibilityIdentifier("settings-support-link")
            }

            #if DEBUG
            Section("Diagnostics") {
                NavigationLink {
                    DebugDiagnosticsView()
                } label: {
                    Label("Diagnostics", systemImage: "stethoscope")
                }
                .accessibilityIdentifier("diagnostics-link")
            }
            #endif
        }
        .onAppear { monitorRecords = AppGroup.monitorRecords }
        .navigationTitle("Settings")
        .manageSubscriptionsSheet(isPresented: $showsSubscriptionManagement)
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }
}

#if DEBUG
struct DebugDiagnosticsView: View {
    @EnvironmentObject private var model: BearLockAppModel

    var body: some View {
        let summary = model.diagnosticsSummary

        List {
            Section("Status") {
                diagnosticRow("Authorization", summary.authorizationStatus)
                diagnosticRow("Target selections", "\(summary.targetSelectionCount)")
                diagnosticRow("Scheduled rules", "\(summary.scheduledRuleCount)")
                diagnosticRow("Recurring rules", "\(summary.recurringRuleCount)")
                diagnosticRow("Active lock", summary.activeLockStatus)
                diagnosticRow("Last error", summary.lastError)
                diagnosticRow("Last warning", summary.lastWarning)
                diagnosticRow("Safety policy", summary.safetyPolicy)
            }

            Section("Trace") {
                diagnosticRow("Selection", summary.lastSelectionEvent)
                diagnosticRow("Lock", summary.lastLockEvent)
                diagnosticRow("DeviceActivity", summary.lastDeviceActivityEvent)
                diagnosticRow("Shield", summary.lastShieldEvent)
                diagnosticRow("Shield UI", summary.lastShieldConfigurationEvent)
            }

            Section {
                ShareLink(item: "Bear Lock \(summary.appVersion)\nAuthorization: \(summary.authorizationStatus)\nActive: \(summary.activeLockStatus)\nError: \(summary.lastError)\n" + model.diagnosticsSnapshot.events.map { "\($0.date): \($0.name) \($0.detail ?? "")" }.joined(separator: "\n")) {
                    Label("Share diagnostics", systemImage: "square.and.arrow.up")
                }
                Text("Review diagnostics before sharing. They may include your selections and schedule times.")
            }
            Section("App") {
                diagnosticRow("Bundle ID", summary.bundleIdentifier)
                diagnosticRow("Version", summary.appVersion)
                diagnosticRow("Diagnostics writable", summary.diagnosticsWritable ? L10n.string("Yes") : L10n.string("No"))
                Text(summary.appGroupPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Section("Device Check") {
                checkRow("Authorize Screen Time")
                checkRow("Choose at least one target")
                checkRow("Create a short lock")
                checkRow("Open a blocked app")
                checkRow("Confirm shield appears")
                checkRow("Wait for wake time")
                checkRow("Confirm shield clears")
            }

            Section("Recent Events") {
                if model.diagnosticsSnapshot.events.isEmpty {
                    Text("No events yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.diagnosticsSnapshot.events) { event in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(event.name)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(event.level.rawValue.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(color(for: event.level))
                            }
                            Text(event.date.formatted(date: .abbreviated, time: .standard))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let detail = event.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    model.clearDiagnostics()
                } label: {
                    Label("Clear Diagnostics", systemImage: "trash")
                }
            }
        }
        .navigationTitle("Diagnostics")
        .task {
            model.refreshDiagnostics()
        }
        .refreshable {
            model.refreshDiagnostics()
        }
    }

    private func diagnosticRow(_ title: String, _ value: String) -> some View {
        LabeledContent(LocalizedStringKey(title)) {
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private func checkRow(_ title: String) -> some View {
        Label(LocalizedStringKey(title), systemImage: "checkmark.circle")
            .foregroundStyle(AppTheme.navy)
    }

    private func color(for level: DiagnosticLevel) -> Color {
        switch level {
        case .info:
            return AppTheme.steel
        case .warning:
            return .orange
        case .error:
            return .red
        }
    }
}
#endif
