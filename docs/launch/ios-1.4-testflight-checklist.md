# iOS 1.4 Usage Limits subscription

## App Store Connect

| Field | Value |
| --- | --- |
| App | Bear Lock (`com.hiyozoo.bearlock`, App Store ID `6806725013`) |
| Product type | Auto-renewable subscription, 1 month |
| Subscription group | Usage Limits / 使用制限 |
| Product ID | `com.hiyozoo.bearlock.usage-limits.monthly` |
| Japanese display name | 使用制限 |
| Japanese description | 毎日の使用制限と、解除枠内での一時解除 |
| English display name | Usage Limits |
| English description | Daily app limits with temporary unlocks within your allowance |
| Japan price | Target ¥100 per month |

- [ ] Create the subscription group and monthly product. Verify that the Japanese storefront offers the ¥100 price point, then set it in App Store Connect. The app displays the localized price from StoreKit.
- [ ] Verify the Paid Apps Agreement, tax and banking setup, product availability, and subscription Terms of Use and Privacy Policy links in the listing.
- [ ] Check whether the retired consumable `com.hiyozoo.bearlock.honey` was offered in production. If it was, stop offering it and resolve any pending paid transactions before rolling out the build. Keep the optional Coffee, Lunch and Dinner support products available.
- [ ] Capture the current subscription screen for App Review. In review notes, explain how to select **Usage Limits**, subscribe, then start it and choose a temporary unlock using the daily allowance.
- [ ] Review the Japanese and English listing materials and submit the subscription with the intended app build.

The local StoreKit configuration is for simulator purchase tests. App Store Connect registration, price, and availability still need verification.

## TestFlight on a physical iPhone

- [ ] Upload the intended build with the iOS TestFlight Upload workflow, wait for processing, and install from an internal group.
- [ ] Check the Japanese storefront price, subscribed and unsubscribed setup, purchase cancellation, pending approval, and restore after reinstall.
- [ ] Verify that the 5/10/15-minute temporary unlocks consume the daily allowance with no separate purchase. Check that the honey bear appears during the unlock and that ending early relocks the apps and returns each unused full minute.
- [ ] Verify that a matching normal lock continues to block access during a usage-limit unlock, and that an exhausted allowance resets at midnight.
- [ ] Verify renewal, the expiry callback with the app closed, and recovery on reopening after renewal. Expiry pauses the usage-limit shield and keeps its settings and normal locks. The extension uses the last expiration date verified by the app.
- [ ] Replace the App Store screenshots and Japanese release notes with the final TestFlight content.
