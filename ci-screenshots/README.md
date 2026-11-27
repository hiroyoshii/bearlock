# Current iOS screenshots

The current Japanese and English screenshot galleries are in `app-store-ja` and `app-store-en`: 26 screen states per locale, captured on 2026-11-28 from the current 1.4 source using an iPhone 17 Simulator. All prior gallery images in these folders were replaced, so old UI captures are not mixed into the current gallery. Dimensions, selected App Store slots, source commit, and per-file hashes are recorded in [app-store-source.json](app-store-source.json).

The 10 App Store version screenshots are the first five numbered files in each locale folder: `01-setup.png`, `02-home.png`, `03-always-lock-setup.png`, `04-confirmation.png`, and `05-active-lock.png`. The iOS Screenshots workflow is configured to use these same names in its next artifact, so the upload order will be visible without making duplicate image copies. The other captured states cover regular scheduling, recurring schedules, and daily allowance states. The Honey IAP review attachment is [paidUnlockReview.png](app-store-ja/paidUnlockReview.png); [allowancePaidTemporary.png](app-store-ja/allowancePaidTemporary.png) shows the purchased Honey experience. Both are captured in each locale and are separate from the five numbered App Store slots.

These images use screenshot-app fixtures. They show the UI, not evidence of actual Screen Time blocking. The local captures have not been uploaded to App Store Connect; compare them with the final TestFlight build and existing Connect gallery before replacing listing images.

Interactive E2E evidence and the before/after review are recorded in [the selection-controls review](../docs/qa/ios-selection-controls-2026-10-11.md). Historical captures remain available through Git history.

| Screen | Japanese | English |
|---|---|---|
| Home | ![Home JA](app-store-ja/02-home.png) | ![Home EN](app-store-en/02-home.png) |
| Always Lock setup | ![Always JA](app-store-ja/03-always-lock-setup.png) | ![Always EN](app-store-en/03-always-lock-setup.png) |
| Allowance available | ![Allowance JA](app-store-ja/allowanceLocked.png) | ![Allowance EN](app-store-en/allowanceLocked.png) |
| Temporary unlock | ![Temporary JA](app-store-ja/allowanceTemporary.png) | ![Temporary EN](app-store-en/allowanceTemporary.png) |
| Recurring schedule | ![Repeat JA](app-store-ja/composeRepeat.png) | ![Repeat EN](app-store-en/composeRepeat.png) |

The retired immediate-wake completion screen has been removed. Setup, confirmation, wake options, and Honey screens reflect the current review fixes.
