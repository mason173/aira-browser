# Aira shared membership page

Official uses an Aira-specific layout for the Kitapp One offer. The fixed `kitapp-membership` module supplies the product, application artwork and purchase confirmation. Other hosts retain the shared page. Community keeps its existing local-only introduction and never exposes Huawei purchasing. The source default remains Community. Both distributions require HarmonyOS API 26 or newer (`compatibleSdkVersion` and `targetSdkVersion` are `26.0.0`); API 23/24 devices are outside the supported range.

The fixed modules are JuDesign 1.35.13 and KitappMembership 1.3.19. The seven-app catalog includes Weiguang Music at ¥28.80 and Toki Authenticator at ¥8.80. Individual prices total ¥192. The suite costs ¥68.80. The module was imported with the upstream vendor script. `AiraBrowser/judesign.lock.json` and `kitapp-membership.lock.json` protect every source and asset. Do not modify these copies; update upstream, publish a new version, then vendor it.

Kitapp One is the only lifetime offer. The membership page lists all seven apps with their full-color icons, names, uses and individual buyout prices. Tapping an app opens its detail sheet. The AppGallery button uses the package ID from Aira’s app recommendation catalog and falls back to the same app’s web listing. Dismissing the sheet leaves the price list in place. The separate total and savings appear above the single suite purchase button. A limited-time free app contributes zero to the total. The browser section lists the four Aira cloud benefits. Monthly and annual Aira-only subscriptions share one entry there. Tapping a period only selects it. Continue dismisses the sheet and rechecks the selection before requesting purchase consent. Active subscribers get a management link. Code redemption, complimentary claims, donation information, self-hosting help and legal documents remain accessible below the offers.

The public page does not expose the underlying catalog. After a pinned module upgrade, run `node scripts/generate-aira-kitapp-offer.cjs` to project the upstream name, logo, price, separate total, savings and ordered application IDs, icons and prices into `AiraKitappOffer.generated.ets`. The membership regression compares this file to the pinned product, checks the confirmation price and exercises every included application. Do not edit the projection by hand. The application uses only public component imports.

The existing purchase coordinator still owns login, privacy boundaries, Huawei purchase, server verification and delivery confirmation. It now requests explicit purchase consent before starting payment for every entry point, including feature-unlock and renewal actions. Each dialog starts unchecked and links to Aira's actual membership and privacy documents; monthly and yearly plans additionally require the auto-renewal agreement. Opening a document first dismisses the confirmation and never initiates payment. Cancellation, page disposal, privacy-boundary changes and account-session changes (including A→B→A) reject the pending purchase. Restore does not request new-purchase consent. The page shares one busy flag between purchase and restore, refreshes observable offer state after completion, and pauses the component when inactive or covered by a sheet. Component activation is reported through the API 26 `ComponentActive` and `ComponentInactive` lifecycle decorators; a nested component does not rely on router page-only callbacks.

The lifetime purchase button and the renewal sheet both use the `suite_lifetime` plan and the `aira_suite_lifetime` nonconsumable. Aira suppresses repeat lifetime checkout for existing permanent members. Cross-app ownership is shown only when the server confirms it. A legacy single-app grant alone never asserts cross-app ownership.

Explicit restore performs a best-effort account link, queries current and unfinished nonconsumables and subscriptions, tries suite receipts before legacy orders, then refreshes account rights even if the device returned no receipts. An already-owned suite checkout retry still filters to suite receipts only.

Suite checkout links the authenticated Aira account to its cross-app identity before forcing an authoritative suite-ownership refresh. This ordering prevents a newly linked owner from buying the same suite again. An unconfirmed server response cannot permit checkout. The shared confirmation uses `suite: true`, preserving its fixed name, icon and price. After account linking and after each native environment/product query, the account and page/confirmation generation must still be current before launching payment. Once the cashier opens, verification uses the exact account session rather than page activity, because the system cashier itself can make the page inactive.

The server verifies the Huawei order and records the suite independently before delivery confirmation. New checkouts record an account-bound reference so a signed Huawei callback can complete delivery if the app closes after payment. Legacy Aira orders without that reference can be recovered through the authenticated receipt endpoint when the original Huawei-signed receipt matches the live paid order. The order ledger preserves the first account binding and excludes refunded purchases. Suite-only recovery reads current and unfinished nonconsumables, submits any suite receipts it found, and reports an incomplete lookup if a native query fails and returns no suite receipts. It refreshes server rights even if the native list is empty. A best-effort account re-link failure cannot block a previously linked server entitlement. The app displays the authoritative suite state for its current account and clears it on account changes.

The Official phone page uses Aira's existing `SettingsHdsScaffold` for the measured status-bar inset, navigation title and restore action. One `bindSheet` handles app details, subscriptions, account and help surfaces. Workspace uses the same content and a desktop overlay. Both wait for dismissal before presenting purchase consent. Aira owns the theme, appearance and color mode.

Both DevEco and command-line builds run `scripts/check-aira-shared-components.cjs`. Private signing profiles may predate the additional HAR modules, so the build script adds missing repository-declared modules to its temporary effective profile while retaining private signing/products; the tracked template is restored on exit.

Validation:

- `node scripts/check-aira-api-baseline.cjs`
- `node scripts/check-aira-shared-components.cjs`
- `node scripts/check-aira-shared-membership.cjs`
- `node scripts/check-aira-purchase-consent.cjs`
- `node scripts/check-aira-suite-iap.cjs`
- `node scripts/check-aira-shared-membership-native.cjs` (after the native build)
- `./scripts/check-aira-pro-renewal-contract.sh`
- `AIRA_DISTRIBUTION=official SKIP_INSTALL=1 ./scripts/build-aira-browser.sh`
- `AIRA_DISTRIBUTION=community AIRA_ALLOW_UNSIGNED_BUILD=1 SKIP_INSTALL=1 ./scripts/build-aira-browser.sh`

Build and JavaScript replay checks do not constitute device visual, gesture or real-payment acceptance. No device screen capture or UI automation is used.

Huawei references: [component lifecycle](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/arkts-custom-components-new-lifecycle/), [AppGallery listing links](https://developer.huawei.com/consumer/cn/doc/harmonyos-faqs/appgallery-kit-faq-0002/), [native dialog API](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-uicontext-promptaction/).

Verified on 2026-11-06: both Official signed and Community unsigned builds passed; the four existing-policy-to-shared-offer regressions, renewal contract, fixed-source checks, emitted host callback/flight replay and upstream emitted product tests passed. The final Community build used `SKIP_INSTALL=1`. The final Official signed build used `SKIP_INSTALL=0` and installed successfully to the one connected HDC device. No device UI was operated. The five new purchase-consent/session regressions also passed. The source Community identity and placeholder endpoint were restored after each build.


The 1.3.17 confirmation refinement groups the application icon, product and price into one neutral summary, keeps billing notes outside that summary, flows agreement links within the checkbox paragraph, and places Cancel and Confirm Purchase side by side. Aira passes its existing application icon; subscription prices use the existing amount and cadence fields while renewal information remains visible in the billing note and agreement. No purchase authorization or recovery semantics changed.


Suite integration follow-up, 2026-11-06: the existing shared modules remain JuDesign 1.35.13 / KitappMembership 1.3.17; no pinned copies were edited. The old store-only entry was reproduced by a failing emitted-host check before the change. All 19 purchase-consent/suite regressions, existing offer-policy and renewal contracts, fixed-source checks and final emitted-host purchase/restore/ownership checks passed. Community unsigned and Official signed builds passed and restored Community source defaults. The final build found no HDC targets, so this suite-integration package has not yet been installed. No purchase was initiated and no device UI was operated. Backend verification/deployment records are kept in the private backend repository.


Suite confirmation links its membership clause to the existing Kitapp One membership agreement through `suite_membership_service_agreement`; Aira Pro plans retain the Aira Pro agreement. The suite agreement URL returned HTTP 200 and its link-selection regression passed. This registers a document link, without editing or publishing legal text.
