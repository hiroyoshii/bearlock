# Screenshot Candidates

The 1.4 gallery is in `ci-screenshots/app-store-en` and `ci-screenshots/app-store-ja`. Source, device and hashes for the 25 retained states per locale at 1206 × 2622 are in [app-store-source.json](../../ci-screenshots/app-store-source.json).

The 1.5 Bear Lock Plus subscription review attachments are available in [Japanese](../../ci-screenshots/app-store-ja/subscriptionReview.png) and [English](../../ci-screenshots/app-store-en/subscriptionReview.png). These 1320 × 2868 captures show the ¥200 monthly price from the Japanese StoreKit test storefront. Compare the production price and screen against the signed TestFlight build before submission.

## iOS 1.4 App Store / LP Candidates

The previous App Store gallery used five screen types in Japanese and English. The 1.4 selection keeps the same five slots but uses the Always Lock setup instead of the recurring-schedule setup. These images replace the previous candidates in Git; they have not been uploaded to App Store Connect.

1. Setup: `01-setup.png`
2. Home: `02-home.png`
3. Always Lock setup: `03-always-lock-setup.png`
4. Lock confirmation: `04-confirmation.png`
5. Active lock: `05-active-lock.png`

Files: `ci-screenshots/app-store-en/` and `ci-screenshots/app-store-ja/`. The CI workflow emits these numbered filenames.

- Additional diagnostics captures (not part of the 10 App Store screenshots): `ci-screenshots/app-store-en/diagnostics.png` and `ci-screenshots/app-store-ja/diagnostics.png`.

## E2E Evidence Screenshots

Source: `bearlock-ios-ci-artifacts`.

- `e2e-immediate-confirmation.png`
- `e2e-immediate-active-lock.png`
- `e2e-delayed-confirmation.png`
- `e2e-delayed-scheduled.png`
- `e2e-delayed-editor.png`
- `e2e-delayed-deleted.png`
- `e2e-recurring-confirmation.png`
- `e2e-recurring-scheduled.png`
- `e2e-recurring-disabled-editor.png`
- `e2e-recurring-disabled-list.png`
- `e2e-active-lock-constraints.png`

These are better for internal QA and review evidence than polished App Store screenshots.

## Final App Store Screenshot Direction

- Use iPhone screenshots for the first submission.
- Do not submit iPad screenshots for the first release.
- Capture final screenshots from a signed build after entitlement approval.
- Confirm final Japanese/English localization direction.
- Confirm final brand image rights and production assets.
