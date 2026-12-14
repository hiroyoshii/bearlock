import StoreKit
import SwiftUI

struct UsageLimitsSubscriptionView: View {
    @EnvironmentObject private var model: BearLockAppModel
    @EnvironmentObject private var subscription: UsageLimitsSubscriptionStore
    @Environment(\.purchase) private var purchase

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "Bear Lock Plus")
                .font(.title2.bold())
                .foregroundStyle(AppTheme.navy)
                .accessibilityAddTraits(.isHeader)
            Text("Set a daily unlock allowance and choose how long to temporarily unlock apps within it.")
                .font(.subheadline)
            if let product = subscription.product {
                Button {
                    Task {
                        await subscription.subscribe(purchase: { try await purchase($0) },
                                                     save: model.updateUsageLimitsSubscription)
                    }
                } label: {
                    Text(L10n.format("Subscribe for %@ per month", product.displayPrice))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("usage-limits-subscribe")
                Text("Renews automatically each month.").font(.caption)
            } else if subscription.isLoading {
                ProgressView()
            } else {
                Text("Subscription price is unavailable.")
                    .font(.caption)
                Button("Retry") { Task { await subscription.loadProduct() } }
            }
            Button("Restore purchases") {
                Task { await subscription.restore(save: model.updateUsageLimitsSubscription) }
            }
            if let message = subscription.message {
                Text(message).font(.caption)
            }
            HStack(spacing: 16) {
                Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                Link("Privacy Policy", destination: AppLinks.privacyPolicy)
            }
            .font(.caption)
        }
        .disabled(subscription.isWorking)
        .task { await subscription.loadProduct() }
    }
}
