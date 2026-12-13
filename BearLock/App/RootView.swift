import SwiftUI
import BearLockCore

struct RootView: View {
    @AppStorage("hasSeenIntroduction") private var hasSeenIntroduction = false
    @EnvironmentObject private var model: BearLockAppModel
    @EnvironmentObject private var usageLimitsSubscription: UsageLimitsSubscriptionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigationPath = NavigationPath()
    @State private var wakeTarget: ActiveLock?
    @State private var launchDestination: ShieldLaunchDestination?

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if model.readStatus == .failed {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Label("Saved data could not be read", systemImage: "exclamationmark.triangle")
                                .font(.headline)
                            Text("Your data has not been replaced. Retry to load your targets and schedules.")
                            Button("Retry") { Task { await model.refresh() } }
                                .disabled(model.isRefreshing)
                                .accessibilityIdentifier("storage-retry")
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
        .task(id: model.lockState.dailyAllowance.subscriptionExpiresAt) {
            guard usesStoreKit, let expiry = model.lockState.dailyAllowance.subscriptionExpiresAt,
                  expiry > Date() else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
            } catch { return }
            await usageLimitsSubscription.refreshEntitlement(save: model.updateUsageLimitsSubscription)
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
