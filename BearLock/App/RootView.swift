import SwiftUI
import Combine
import BearLockCore

struct RootView: View {
    @AppStorage("hasSeenIntroduction") private var hasSeenIntroduction = false
    @EnvironmentObject private var model: BearLockAppModel
    @EnvironmentObject private var usageLimitsSubscription: UsageLimitsSubscriptionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmsReset = false
    @State private var lastClockChange = Date()
    @State private var navigationPath = NavigationPath()
    @State private var wakeTarget: ActiveLock?
    @State private var launchDestination: ShieldLaunchDestination?

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if model.readStatus == .failed || model.readStatus == .corrupt {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Label("Saved data could not be read", systemImage: "exclamationmark.triangle")
                                .font(.headline)
                            Text("Your data has not been replaced. Retry to load your targets and schedules.")
                            Button("Retry") { Task { await model.refresh() } }
                                .disabled(model.isRefreshing)
                                .accessibilityIdentifier("storage-retry")
                            Text("Unlock your device after restarting, then retry. If blocking persists, turn off Bear Lock access in Settings > Screen Time. You will need to select targets again.")
                            if model.readStatus == .corrupt {
                                Button("Reset damaged lock data", role: .destructive) { confirmsReset = true }
                                    .accessibilityIdentifier("storage-reset")
                                    .confirmationDialog("Reset damaged lock data", isPresented: $confirmsReset) {
                                        Button("Reset damaged lock data", role: .destructive) {
                                            Task { await model.resetCorruptState() }
                                        }
                                    } message: {
                                        Text("This removes all Bear Lock targets, schedules and usage limits. Your subscription will continue.")
                                    }
                            }
                            #if DEBUG
                            NavigationLink("Diagnostics") { DebugDiagnosticsView() }
                                .accessibilityIdentifier("storage-diagnostics")
                            #endif
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityIdentifier("storage-load-error")
                } else if model.hasLoadedInitialState {
                    if !hasSeenIntroduction && model.authorizationStatus == .unknown && model.lockState.targetSelections.isEmpty && model.lockState.rules.isEmpty {
                        SetupView()
                    } else {
                        HomeView(launchDestination: launchDestination) { wakeTarget = $0 }
                    }
                } else {
                    ProgressView()
                        .tint(AppTheme.navy)
                }
            }
            .background(AppTheme.background.ignoresSafeArea())
            .alert("Bear Lock", isPresented: errorBinding) {
                Button("OK", role: .cancel) {
                    model.lastErrorMessage = nil
                }
            } message: {
                Text(model.lastErrorMessage ?? "")
            }
        }
        .task {
            await activate()
        }
        .task {
            guard usesStoreKit else { return }
            await usageLimitsSubscription.observeTransactions(save: model.updateUsageLimitsSubscription)
        }
        .task(id: [model.lockState.dailyAllowance.subscriptionExpiresAt, lastClockChange]) {
            guard usesStoreKit, let expiry = model.lockState.dailyAllowance.subscriptionExpiresAt,
                  expiry > Date() else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
            } catch { return }
            await activate()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            lastClockChange = Date()
            Task { await activate() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await activate()
            }
        }
        .wakeOptionsDialog(target: $wakeTarget)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.lastErrorMessage != nil },
            set: { if !$0 { model.lastErrorMessage = nil } }
        )
    }

    private var usesStoreKit: Bool {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("--ui-testing")
        #else
        true
        #endif
    }

    @MainActor
    private func activate() async {
        let destination = ShieldLaunchRequest.consume()
        launchDestination = destination
        let opensWakeOptions = destination == .wake
        if opensWakeOptions { navigationPath = NavigationPath() }
        await model.refresh()
        if usesStoreKit {
            await usageLimitsSubscription.refreshEntitlement(save: model.updateUsageLimitsSubscription)
        }
        if opensWakeOptions {
            for _ in 0..<40 where model.isRefreshing {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        if opensWakeOptions, model.activeLock != nil {
            wakeTarget = model.activeLock
        }
    }
}
