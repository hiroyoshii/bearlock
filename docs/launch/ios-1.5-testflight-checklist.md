# Bear Lock iOS 1.5 提出準備

2026-12-14 JST。Appleの公開情報で[日本](https://itunes.apple.com/lookup?id=6806725013&country=jp)・[米国](https://itunes.apple.com/lookup?id=6806725013&country=us)とも1.4を確認。公開中の更新説明には時間指定解除の購入があり、説明文には旧即時解除の記載が残る。1.5では説明文と更新説明の両方を差し替える。

- [x] project.yml の MARKETING_VERSION を1.5に更新。本体と3拡張をReleaseシミュレータ向けにビルド。配布ビルド番号は既存の iOS TestFlight Upload ワークフローを使用。
- [x] [日本語の更新説明](ios-1.5-whats-new-ja.txt)・[英語の更新説明](ios-1.5-whats-new-en.txt)、[日本語の説明と審査メモ](app-store-connect-ja-draft.md)・[英語の説明とアプリ／購読審査メモ](app-store-connect-draft.md) を用意。
- [x] 1.5用サポートとプライバシー原稿を日英で更新。下記URLの公開先は更新前にHTTP 200を確認。
- [ ] 公開反映後に日英のサポート・プライバシーと規約リンクを端末で開く。

| 言語 | サポートURL | プライバシーポリシーURL |
| --- | --- | --- |
| ja | https://bearlock.hiyozoo.com/support/ | https://bearlock.hiyozoo.com/privacy/ |
| en-US | https://bearlock.hiyozoo.com/en/support/ | https://bearlock.hiyozoo.com/en/privacy/ |

## 提出前の確認

- [ ] [審査ガイドライン4.10と3.1.2](https://developer.apple.com/app-store/review/guidelines/) に照らし、月額購読の対象を確認する。通常ロック・予定・30分後の解除は無料。日次枠、時間の返却、翌日変更は購読機能。Screen Time API自体の有料化と見なされる可能性と、旧版の機能・購入済みの権利の扱いを確認する。
- [ ] 1.4から上書き更新し、未購読で使用制限が停止すること、対象・設定・当日残高の保持、購読後の再開、通常ロック継続を確認する。既存利用者が意図せず遮断を失うリスクを判断し、必要ならアプリ内の移行案内を追加する。
- [ ] 旧商品の販売状況と未完了取引を確認。新しい購読処理は旧商品の未配信分を処理しない。既に支払った分の履行方法が確定するまで提出保留。
- [ ] [実機記録](../qa/ios-lock-expiry.md) を更新。長時間スリープ後の再ロック、通常起床、夏時間、部分重複、Sandboxの更新・失効を本体起動前に確認する。

## App Store Connect

| Field | Value |
| --- | --- |
| App | Bear Lock (`com.hiyozoo.bearlock`, App Store ID `6806725013`) |
| Product type | Auto-renewable subscription, 1 month |
| Subscription group | Bear Lock Plus |
| Product ID | `com.hiyozoo.bearlock.plus.monthly` |
| Japanese display name | Bear Lock Plus |
| Japanese description | 毎日の使用制限と、解除枠内での一時解除 |
| English display name | Bear Lock Plus |
| English description | Daily app limits with temporary unlocks within your allowance |
| Japan price | Target ¥200 per month |

- [ ] Create the subscription group and monthly product. Verify that the Japanese storefront offers the ¥200 price point, then set it in App Store Connect. The app displays the localized price from StoreKit.
- [ ] Verify the Paid Apps Agreement, tax and banking setup, product availability, and subscription Terms of Use and Privacy Policy links in the listing.
- [ ] Check the retirement plan for `com.hiyozoo.bearlock.honey` and `com.hiyozoo.bearlock.wake.now`, including pending transactions, before changing availability. Keep the optional Coffee, Lunch and Dinner support products available.
- [ ] Compare the [subscription review screenshots](screenshot-candidates.md) with the TestFlight purchase screen. Verify the localized price and replace any mismatched capture. Attach the subscription screenshot and subscription review notes to the product.
- [ ] Select the processed 1.5 build and attach the first monthly subscription to the same version before submission. [Apple submission instructions](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase)

The local StoreKit configuration is for simulator purchase tests. App Store Connect registration, price, and availability still need verification.

## TestFlight on a physical iPhone

- [ ] Upload the intended build with the iOS TestFlight Upload workflow, wait for processing, and install from an internal group.
- [ ] Check the Japanese storefront price, subscribed and unsubscribed setup, purchase cancellation, pending approval, and restore after reinstall.
- [ ] Verify that the 5/10/15-minute shortcuts and custom durations consume the daily allowance with no separate purchase. Check that custom durations cannot exceed the remaining allowance or extend past the daily reset. Check that the honey bear appears during the unlock and that ending early relocks the apps and returns each unused full minute.
- [ ] Verify that a matching normal lock continues to block access during a usage-limit unlock, and that an exhausted allowance resets at midnight.
- [ ] Verify renewal, the expiry callback with the app closed, and recovery on reopening after renewal. Check cancellation at the paid-through date, offline expiry without a renewal, and recovery through Repair locks. Confirm that regular locks and saved settings survive each case.
- [ ] Compare the listing screenshots with TestFlight. Upload the matching screenshots, both localized descriptions and release notes, confirm age rating, privacy answers and review contact details, then save the review draft. Submit only after the outstanding checks are resolved.
