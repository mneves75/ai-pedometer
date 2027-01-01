# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- Test policy: a dedicated test is not added for code with `cccc` cognitive complexity ≤ 5 unless it contains regular expressions ([testing docs](docs/agents/testing.md)).
- Removed 27 unit tests that duplicated another test, repeated a source string or exercised only Foundation or SwiftData, and rewrote one (519 → 492 unit tests; the 13 UI tests are unchanged). For each duplicate, the test that stays was seen failing on the same planted regression ([journal](memory/2026-12-31.md)). `PersistenceController.storeURL(createDirectory:)` went with them: only its test used the directory-creating path. No user-visible behavior changed.

## [1.2.2] - 2026-12-29

Build 79. Goal and training plan editors offer inline retry after a failed save. Workout confirmations open from their controls, and button feedback respects Reduce Motion.

## [1.2.1] - 2026-12-29

Build 78. Engineering overhaul across formal state verification, runtime latency hillclimbing, SwiftUI polish, CI sharding, and marketing site optimization.

### Fixed

- Two open tabs of the site could end up with different themes when one was clicked twice before it heard from the other.
- Concurrent `HealthKitSyncService` runs (`performColdStartSync`, `performIncrementalSync`, `performPullToRefresh`, `reconcilePendingWorkoutExports`) are now serialized in FIFO order via `syncChain` and retire pre-toggle reads via `syncGeneration` / `invalidatePendingSyncs()`. Cancelled queued callers wait for their predecessor before aborting with `CancellationError` so newer runs never overlap.
- `TrainingPlanService` now clamps `daysPerWeek` to `1...7` and blocks invalid transitions from completed, abandoned, or deleted plans.
- Completing onboarding now calls `reconcileReminders()` immediately alongside startup completion.
- `ActiveWorkoutView` elapsed timer now ticks live every second via an isolated `TimelineView(.periodic(from: .now, by: 1))` only while active, and stays centered (`maxWidth: 560`) on wide iPad layouts.
- `AboutView` and `ActiveWorkoutView` now queue sequential alerts via `ReplacingAlertQueue<Item>` instead of dropping replacement errors arriving while an alert is visible.
- `WorkoutsView` relaxes line limits at Accessibility Dynamic Type sizes; `AboutView.LinkRow` enforces `44pt` minimum touch height.

### Changed

- Hot-path runtime hillclimb (median of 3 direct `HillclimbRuntimeBenchmarks` runs vs `80b3ece` baseline, 15 samples per workload):
  - `formatters_ms`: `17.847 → 1.268 ms` (`-92.9%`, `14.07×`) via cached `LengthFormatters` and 5-digit-grouping-probed `Int64` `FastTemplate` with Foundation fallback near half-way ties and dynamic precision ranges (`es_ES` verified).
  - `plan_decode_ms`: `8.610 → 2.282 ms` (`-73.5%`, `3.77×`) via single `weeklyTargetsJSON` decode in `TrainingPlanRecord.currentWeekTarget`.
  - `markdown_plain_ms`: `7.206 → 2.461 ms` (`-65.8%`, `2.93×`) via linear UTF-8 `isPlainProse(_:)` fast path preserving paragraph `PresentationIntent` and rejecting `www.<digits>` / `www.<non-ASCII>` (`markdown_ptbr_ms`: `1.886 ms`, `markdown_emoji_ms`: `1.812 ms`, no `80b3ece` baseline).
  - `summary_dates_ms`: `5.356 → 1.670 ms` (`-68.8%`, `3.21×`) via bounded 64-entry `OSAllocatedUnfairLock` cache in `DailyStepSummary` (floored reference seconds via `.rounded(.down)`).
  - `healthkit_tool_ms`: `23.123 → 10.187 ms` (`-55.9%`, `2.27×`) by hoisting the localized day template outside `summaries.map`.
  - `GPXRouteParser` computes distance and elevation gain/loss streaming with per-segment subtotal flushing inside `GPXParserDelegate` (`gpx_50k_ms`: `141.588 ms` median of 3×15 samples for 50,000 points; no `80b3ece` baseline).
- Expanded [formal verification](formal/README.md) from 12 models / 28 negative controls to **15 finite EveryState TLA+ specs / 36 rejected mutants** (adding `AppStartupLifecycle`, `HealthKitSyncSerialization` matching post-read MainActor ordering + `syncGeneration`, and `TrainingPlanLifecycle` with `abandoned` and `AtMostOneCreate`).
- Decomposed `CoachService.respond` (`cccc` cognitive `30 → 4`; `consumeStream` uses `inout String` so thrown stream errors retain partial responses), `MetricKitService.processDiagnosticPayload`, and `Scripts/validate-release-artifact.py` (`44 → 21`, Python 3.9 compatible via `from __future__ import annotations`).
- Sharded `.github/workflows/ci.yml` `ios` job into 4 parallel jobs (`ios-unit`, `ios-ui-1`, `ios-ui-2`, `ipad-sidebar`) verified by `Scripts/tests/verify-ci-ui-shards.sh` (ignores YAML comments; commented-selector negative control), and added `COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf` to simulator/watchOS builds.
- Added differential and property tests (`FormattersTests`, `AIChatMarkdownTests`, `ReplacingAlertQueueTests`, `GPXAndRoutePropertyTests`, `TrainingPlanRecordTests`, `HealthKitSyncServiceTests`).
- Refreshed `docs/` screenshots for `1.2.1 (build 78)` (`300×652` AVIFs `20,133 → 19,248 B`, `-4.4%`), compressed `og-image.png` (`163,375 → 71,843 B`, `-56.0%`), and applied `modern-web-guidance` updates (`aria-controls`, discrete popover transition, `loading="lazy" fetchpriority="low" decoding="async"`, `tabular-nums`). Verified 8/8 width×theme combos with 0 shifts/errors (phone rx `9,489 → 9,463 B`, desktop rx `18,620 → 17,502 B`, walkthrough rx `32,318 → 31,407 B`).
- Bumped `pnpm` `12.30.1 → 12.31.0` (`0` audit vulnerabilities).

## [1.2.0] - 2026-12-24

Build 77. Build 76 stayed in internal TestFlight. The app now works out every number, trend, target and headline itself. The on-device model may only reword one sentence of advice, a plan or a reminder.

### Added

- Daily suggestions, weekly trends, workout ideas, training plans and smart reminders work without Apple Intelligence. Only the AI Coach needs it.
- Pull down on Today to refresh. Coach replies can be selected and copied. Starting, pausing and ending a workout give a haptic.

### Fixed

- Settings froze for minutes when a smart reminder was on and Apple Intelligence was not available. The reminder also stayed on with nothing scheduled.
- Switching from wheelchair pushes back to steps could leave live counting off. Switching either way no longer shows the other mode's week or advice.
- On iPad, a screen opened under one sidebar item, such as a training plan, stayed on top after choosing another item. 1.0.1 listed this as fixed, but it was not.
- The weekly trend counted today as a finished day, so mornings looked like a drop.
- The tip button stayed disabled for good after a purchase that could not be verified, or after an Ask to Buy request nobody answered.
- A cancelled HealthKit export no longer counts as a failure, which moved that workout behind the others.
- A second Coach message sent right after the first replaced it. Turns the model never saw no longer stay on screen as context.
- An imported route name made of combining marks passed the 200-character limit at up to 1 MB. The limit now counts Unicode scalars, also for a route saved by an older version.
- A skipped Watch update was recorded as sent, which could delay the next one.
- The mark at the end of the Today ring cut across the ring as it filled.
- Large numbers, large text and single-item lists no longer cut off counts, badges and buttons. Loading states, streamed replies and selections no longer move the content around them.

### Changed

- Reminders, live counting, startup, workouts, the Coach and the Tip Jar each keep their state in one place. [Twelve bounded models](formal/README.md) check them, and 28 deliberate faults are all caught.
- Settings and onboarding share one goal picker, and the three onboarding pages share one layout.
- Code that only the app uses is no longer compiled into the widgets and the watch app.
- CI builds and tests in one step and reads the sources directly for CodeQL. UI tests cover the same checks in 11 journeys instead of 34 tests, and a new one checks pushed screens.
- CI also runs one UI test on an iPad, in a job of its own.
- 54 unit tests that checked nothing, or copied another test, are gone.
- pnpm 12.30.1, codeql-action 4.39.7 and upload-pages-artifact 5.0.1.

### Store

- The listing, the review notes and the first onboarding page say that only the AI Coach needs Apple Intelligence.
- The site and SECURITY.md name the Apple map behind an imported route instead of saying that the app sends nothing.

## [1.1.3] - 2026-12-12

Build 75.

### Fixed

- Retire pending Today, Motion, week and streak reads when sync or activity mode changes. Stale results can no longer update badges after an off/on toggle.
- Preserve saved reminder preferences when restoring authorization. Retry suspended smart reminders when AI returns and ignore obsolete permission responses.
- Keep mobile navigation above the page, reserve the theme control width and return focus on Escape. Failed and superseded preview requests leave the selected image and text together.

### Changed

- Reuse each measurement style and its last rendered value. Resolve historical goals in one place and format each day of a Coach response with one localized template.
- Use compact Watch snapshots only after capability negotiation. The three-update fixture measured 859 → 418 bytes including binary property-list envelopes and one capability message. Older peers continue using JSON.
- Reuse decoded previews and serve smaller images. The cold local HTTP walkthrough measured 119,806 → 58,859 bytes including headers. Smaller previews trade some high-density detail for transfer size. The privacy redirect no longer downloads the home stylesheet.
- Refresh pinned Actions, XcodeGen, ast-grep, ripgrep, ShellCheck and pnpm. Share the tool setup, cache installed files only and run shell fixtures from one worker queue.
- Expand the [bounded state checks](formal/README.md) and [historical regression properties](docs/agents/regression-properties.md).

## [1.1.2] - 2026-12-07

Build 74. Seven-PR engineering overhaul across CI toolchain parity, formal state-machine & property verification, launch/runtime/wire performance optimization, iOS 26 & watchOS Liquid Glass UI/HIG polish, GitHub Pages modernization (`0` CLS, `-54.7%` Slow 3G initial payload), 6-phase security audit/hardening, dead-code pruning, and TestFlight staging preparation.

### Changed

- Upgraded History charts to native Swift Charts (`Chart`/`BarMark`/`RuleMark`) with interactive selection and skeleton loading; refined Light/Dark Liquid Glass contrast, static `AmbientZenithBackground`, Watch summary cards, widgets, Live Activity layout, and English localization catalog key names (`Localizable.xcstrings`).
- Added formal TLA+ models (`InsightGeneration`, `SmartReminderRecovery`, `StepTrackingRefresh`, `TipJarPurchase`, `WatchDeliveryOrder`, `WorkoutLifecycle`) with intentional-bug mutant checks, `everystate` conformance trace tests, and concurrency race reproducers (`StateMachineRaceReproducerTests`) plus property tests (`PropertyTests/`).
- Reduced launch work and Apple Watch sync traffic: eliminated duplicate cold-start `fetchSteps`/`requestAuthorization`/`streak` calls, throttled and coalesced duplicate Watch context/transfer sends (`session_wire_bytes` `4,618 B -> 685 B`, `-85.2%`) while preserving complete `WatchPayload` JSON wire compatibility and enqueueing a 10-minute-throttled, generation-guarded `transferUserInfo` fallback on failed `sendMessage`, optimized `Formatters`, training plan decoding, `HealthKitTool`, `AICoachView` streaming bubbles, and replaced idle breathing animations with static shadows.
- Rebuilt `docs/` marketing & privacy site with Light + Dark mode (`prefers-color-scheme` + persisted toggle), strict CSP without `'unsafe-inline'`, explicit WebP/PNG geometry (`480x1043`, `loading="lazy"`, `loader.decode()`), `0` Slow 3G CLS (`shiftCount=0`), and `-54.7%` initial transfer size (`95,856 B` vs `211,404 B`).
- Removed verified dead code (`TrainingPlanService.generateWeeklyRecommendation()` + helpers, unused `ParseOptions`/`MarkdownStyle` fields) and pruned 15 zero-value unit tests while preserving `TipJarStore.handleAppBecameActive()` and SwiftData `SchemaV1`/`SchemaV2` compatibility.

### Fixed

- Unified simulator toolchain detection in CI and preflight scripts for Xcode 26/27 parity (`Scripts/preflight.sh`, `.github/workflows/ci.yml`).
- Hardened boundary checks: `GPXRouteParser` explicit `maxElementDepth = 32` + 6 DTD/entity rejection delegate callbacks (`.invalidDocument`); `AIChatLinkPolicy` 2,048-byte URL cap, control/whitespace/backslash/percent-encoded BiDi checks (failing closed on undecodable URLs), `url.host(percentEncoded: true) == url.host(percentEncoded: false)`, and multi-label domain structure; `WatchPayload` `SharedStepData`-equivalent numeric clamping + 64 KiB decode cap; `StepTrackingService` midnight/post-midnight foreground & Motion live-stream restarts, pre-await rollover total reset, weekly-summary date shift and post-await midnight/mode-switch invalidation (preserving valid post-midnight refreshes), and mid-refresh mode-switch abort; `AppLifecycleCoordinator` foreground refresh preservation when startup completes in background/inactive; `InsightService` no longer caches failed workout-recommendation fallbacks so subsequent requests retry cleanly (plus task-cancellation-safe waiter queues); `HistoryView` VoiceOver chart column selection; `LocalMarkdownSupport` $O(N)$ linear HTML sanitizer; and `brag-output/work/static-handler.mjs` method (`GET`/`HEAD`), URL cap, `nosniff`, `no-store`, and MIME type hardening.
- Added `SEC-21` Incident Response & Credential Revocation runbook to `SECURITY.md` and `2026-12-07` re-audit notes to `xcode-security-settings.md`.

### Store

- Listing folder renamed to `store/app-store/version/1.1.2/` with updated What's New text in `en-US` and `pt-BR`.

## [1.1.1] - 2026-11-28

Build 73. AI Coach streaming performance hillclimb and full six-phase security hardening preserving existing app layout, colors, and copy (polar-latitude GPX previews clamp to Web Mercator bounds for map safety).

### Performance

- Cut AI Coach live Markdown streaming accumulator CPU time by 96.7% on ASCII, 86.7% on pt-BR, and 88.6% on emoji workloads (`AIStreamMarkdownAccumulator`: O(1) UTF-8 byte-length and Unicode-scalar fast paths before grapheme counting, `memcmp` strict-append UTF-8 prefix verification, and skipping redundant O(n) canonical equality on strict appends while preserving Kelvin `\u{212A}` safety).
- Eliminated unnecessary segment array copies in `GPXRouteParser` distance/elevation calculations via `ArraySlice` while keeping `Foundation.XMLParser` as the single authoritative XML validator.
- Added deterministic launch/resume/reappearance performance budgets (`HillclimbPerformanceTests` and `HillclimbBudgetTests`).

### Security & Hardening

- Clamped GPX route preview coordinates to Web Mercator bounds (`±85.05112878°`) and added finite `MKMapRect` guards with `.automatic` fallback in `RoutePreview` so polar-latitude GPX files remain safe while retaining `-90...90` import support.
- Prevented `UInt64.max` overflow trapping in `WatchSyncService` by rotating `senderID` before emitting recovery revision `1` (`nextDeliveryIdentity()`), verified end-to-end through `WatchPayloadAcceptanceState`.
- Pinned `SWIFT_ACTIVE_COMPILATION_CONDITIONS: ""` for Release in `project.yml` so local configuration cannot leak `DEBUG` launch overrides into Release archives.
- Clamped `ActivitySettings.manualStepLength` to the UI slider range (`0.4...1.2 m`), revalidated `ImportedRouteStorage.load` coordinates/metrics and bounded `sourceFilename`, bounded `GPXRouteParser` text accumulation by UTF-8 bytes, and clamped `SharedStepData` decoded counts and 7-day `weeklySteps` length against integer overflow.
- Scoped `HealthKitService.existingWorkoutID` to `HKSource.default()`, clamped HealthKit distance sums to finite non-negative values, discarded failed `HKWorkoutBuilder` collections on `beginCollection` errors, and skipped already-exported sessions in `HealthKitSyncService.syncWorkouts`.
- Hardened repository tooling, CI, and local server boundaries: exact typed entitlement validation in `Scripts/verify-entitlements.sh`, empty bundle-ID guard in `Scripts/install-on-device.sh`, safe path stripping in `Scripts/appstore-materials-prepare.sh`, manifest containment checks in `Scripts/e2e-simulator.sh`, `--proto-redir '=https'` in `Scripts/install-ci-tools.sh`, loopback `Host` header validation and `.png` MIME type in `brag-output/work/static-handler.mjs`, job-scoped permissions in `codeql.yml`, symlink/Markdown guards and `cancel-in-progress: false` in `pages.yml`, Dependabot 7-day cooldown, `.gitignore` secret patterns (`.argent/secrets.env`, `*.pem`, `*.key`, etc.), and redaction of non-secret ASC identifiers from `memory/2026-07-27.md`.

### Store

- Listing folder renamed to `store/app-store/version/1.1.1/` with updated What's New text in en-US and pt-BR.

## [1.1.0] - 2026-11-24

Build 72. Complete iOS 26+ Liquid Glass UI/UX redesign across all screens alongside repository-wide reliability, AI safety, HealthKit, watch/widget state, and supply-chain hardening.

### Changed

- Redesigned Today (Dashboard), Workouts, History, AI Coach, Settings, About, Training Plans, GPX Import, and Onboarding with iOS 26+ Liquid Glass hierarchy, calmer visual density, clearer focal points, and high-contrast Light and Dark Mode support.
- Unified user-visible distance, step, push, and goal formatting through `Formatters` and localized strings via `L10n` across iPhone, watchOS, and widgets.
- Added automated `ast-grep` static rules for raw `String(localized:)` and numeric `.formatted()` calls, widened AI view `openURL` guards, hardened local tooling scripts, and removed the unused `wrangler` developer dependency (resolving 9 transitive npm advisories).

### Fixed

- Preserved HealthKit DST-safe calendar day boundaries, single-flight workout startup/termination metrics ordering, and watch payload weekly step rendering across state normalizations.
- Hardened AI context snapshot formatting under Swift 6.2 strict concurrency (`Sendable` background task completion gate) and fixed Light Mode Liquid Glass contrast and `BarChartColumn` frame sizing.
- Agent instructions checked against the maintainer's machine (instruction audit, 2026-11-09):
  `AGENTS.md` no longer cites a workspace `AGENTS.md` that does not exist, and the Swift skills
  live in `~/dev/Skills`; the Argent rule copies in `.claude/rules/` and `.cursor/rules/` match
  the current upstream wording.

### Store

- Listing folder renamed to `store/app-store/version/1.1.0/` with updated What's New text in en-US and pt-BR.

## [1.0.11] - 2026-10-31

Build 71. Ships the never-uploaded 1.0.10 (70) fixes below together with a review of the Swift and
SwiftUI sources against the Xcode 27.2 SDK (soft-deprecated APIs, Swift 6.2 concurrency, accessibility).

### Changed

- History's empty, error, sync-off and Health-access screens use the system `ContentUnavailableView`, so
  they follow the user's text size and the platform layout. UI-test markers are unchanged.

### Fixed

- `TipJarStore` and `MetricKitService` release on the main actor through `isolated deinit`. The previous
  `MainActor.assumeIsolated` in `deinit` would trap if the last reference were dropped off the main actor.
- The log timestamp formatter is the Sendable `Date.ISO8601FormatStyle` instead of a shared
  `ISO8601DateFormatter` marked `nonisolated(unsafe)`. The rendered format is unchanged (a test pins
  `1970-01-01T00:00:00.000Z`); sub-millisecond values now truncate instead of rounding.
- GPX parsing runs in a `@concurrent` function instead of `Task.detached`; HealthKit's authorization request
  status uses the SDK's async API instead of a hand-written continuation; the Tip Jar retry backoff is a
  `Duration` (`Task.sleep(for:)`).
- Smaller modernizations: builder-closure `overlay`, `scrollIndicators`, `ForEach` over `enumerated()`
  without an `Array` copy (iOS 26), `count(where:)`, `replacing(_:with:)`, `Date.now`, `bold()` on watchOS.

### Store

- Listing folder renamed to `store/app-store/version/1.0.11/` with What's New text in en-US and pt-BR.
- App Store Connect for 1.0.8: the Tip Jar consumable `com.mneves.aipedometer.coffee` exists at R$ 9,90
  (en-US and pt-BR names matching the app's button, review screenshot), the never-submitted Premium
  subscriptions are deleted, age rating, content rights and App Review notes are filled, and Apple Watch
  screenshots (416×496, en-US and pt-BR) are uploaded. Build 67 is attached to the version.

### Repository

- The watch app accepts a UI-test-only `-watch-demo-payload` launch argument that shows a fixed demo
  payload, for App Store screenshots: on its own the watch only shows what the paired iPhone sends, and a
  simulator iPhone counts no steps. Release builds reject it like every other test override.

- The owner's name no longer appears in the public repository: the license notice names
  conhecendotudo.com.br as copyright holder, and the docs and journals call the owner's test device
  `owner-iPhone` instead of its personal name. Git history keeps earlier text (published history is
  not rewritten). No change to the app binary, so no version bump.

## [1.0.10] - 2026-10-01

Candidate build 70 was never uploaded; these changes ship in 1.0.11 (71).

### Fixed

- Workout pause and finish capture the latest motion totals, including retries after a failed save. Live distance updates respect a manually selected stride length.
- AI Coach retries retain recent completed conversation excerpts within a bounded replay budget. Repeated context-window failures reduce replay while preserving visible messages. Suggested questions use the same width when measured and placed.
- Imported GPX tracks, track segments and routes keep their boundaries: gaps no longer add distance, elevation gain or connecting map lines. Replacing a route updates its preview camera. Previously imported files need reimporting to recover boundaries.
- GPX extensions, including namespace-prefixed containers, cannot replace core route points or introduce false segment boundaries.
- Swiping away a badge celebration releases its presentation state. Active workouts provide navigation for the Discard action.
- Simulator evidence fails when launch or screenshot capture fails and installs the selected watch app before capture.

### Security and verification

- The local screenshot renderer confines requests to its document root, including symlinks, and rejects malformed URL encoding without terminating the server.
- Added regressions for workout and distance boundaries, coach retry context, segmented GPX persistence, badge dismissal, workout discard and simulator/HTTP failure controls.
- UI-test launches clear previous fixture arguments and explicitly reset onboarding completion, so repeated launches can return to the welcome flow.
- The onboarding skip E2E waits for hit-test readiness and saves screen/hierarchy evidence on timeout. Swift build-setting validation consumes its full definition list, avoiding false unknown-setting failures from `SIGPIPE` under `pipefail`.

## [1.0.9] - 2026-09-30

Internal TestFlight beta `v1.0.9-beta1` is processed and assigned to the existing Internal Testers group. A separate local installation of the development-signed Release archive reports `installed=true` without uninstalling; installed-version, foreground UI and upgrade-preservation observations remain blocked on access to the unlocked owner-iPhone. Physical acceptance and App Store production delivery remain pending.

### Fixed

- Pause, resume, refresh and delayed authorization cannot mutate a workout after finish or discard has started.
- HealthKit reads completing while synchronization is disabled no longer admit new results, advance sync markers or begin later exports; saved history and pending exports remain intact.
- Replacement AI requests wait for an older request to finish; cancelled or superseded screens cannot publish its result. Initial workout recommendation errors remain visible for retry.
- Wheelchair streaks query push counts instead of steps, and watch snapshots promptly deliver goal, streak, weekly history and day changes even when the activity count barely changes.
- AI workout output is checked against its declared ranges. Deterministic fallback workout and training targets remain bounded when recorded health totals are extreme; progress percentages remain representable on 32-bit watch architectures.
- Settings accessibility and HealthKit debug counts follow the device's number-format preference.
- Simulator verification rejects zero or malformed retry/iteration counts. Screenshot packaging rejects overlapping or escaping paths and stages required captures and conversions before replacing derived output. Archive export uses the system tool PATH required by Xcode.

### Security and verification

- Updated the development-only Wrangler toolchain to 4.144.0, resolving the reported vulnerable transitive dependency versions.
- Added tests-first regressions for terminal workout interleavings, HealthKit sync transitions, AI request replacement, watch metadata, wheelchair history, numeric bounds and release-script failure paths.

## [1.0.8] - 2026-09-23

AIPedometer becomes a one-time R$ 1,99 purchase with no subscription (owner decision, following
LUME and CaptureVault). Everything Premium used to unlock is included.

### Changed

- AI insights, AI Coach, training plans, smart reminders, badge celebrations, GPX route import and
  Expedition Mode need no purchase inside the app. AI features are still gated only by Apple
  Intelligence availability on the device.
- Smart reminders suspended without the user asking (a lapsed subscription through 1.0.7, or on-device
  AI unavailable) come back when the model can generate them: at launch, on foreground, or in Settings.
  The saved preference is untouched, and Settings no longer regenerates an already scheduled reminder
  on every visit.
- About: the Premium card is gone; the optional Tip Jar stays, unlocks nothing, and its copy no longer
  mentions recurring support.
- App Store listing (`store/app-store/`): the description and promotional text say "One-time purchase,
  no subscription" and drop the subscription terms and the Terms of Use link a subscription needed; the
  App Privacy label becomes "Data Not Collected" (`store/app-store/privacy.json`).

### Onboarding

- Redesigned to Apple's current onboarding and privacy guidance, still three short screens. Welcome
  states the value: AI on the device, private by design, iPhone + Apple Watch + widgets, everything
  included with no subscription. The goal screen adds one-tap presets (5.000 to 12.500 steps, on the
  slider's grid) above the slider. The last screen, "Connect Apple Health", is a proper pre-permission
  screen: it says what Health and Motion & Fitness are used for and that the data stays on your
  devices, and offers a single "Continue" button that opens the system alerts. The separate "Grant
  Access" button (a second button that did the same thing, with "Allow"-like wording) and the status
  rows are gone; Skip stays on the first two screens only. Notifications are still asked for in context.

### Fixed (build 68)

- Distances, elevation and step length keep a space before the unit in English ("5.98 km", "3.11 mi",
  "98 ft", "29.5 in"), on the iPhone, the Apple Watch and the widgets. The short unit style glued the unit on
  ("5.98km") and wrote feet and inches as primes. Brazilian Portuguese keeps "5,98 km". Regions whose standard
  medium form differs follow it: Spanish and Japanese regions also gain the space, Arabic writes the unit as a
  word, Portuguese with US units abbreviates ("mi", "pol."), and Korean keeps its standard "km" without a space.

### Fixed (build 67)

- AI Coach: asked to look at Apple Health, the coach answered that it could not access HealthKit and asked
  how many active days you had. The on-device model decides on its own whether to call the app's data
  tools and in practice almost never did (0 calls in 16 replayed turns). The first message of a conversation
  now carries your last 7 days of Apple Health data, your goal and your streak, refreshed after 30 minutes,
  on a new day, or whenever you ask about Apple Health; the tools still fetch longer periods, and their period now defaults to 7 days instead of
  requiring one. The data opens with the app's own total, daily average and goal-met count, and every
  heading the coach may quote is localized. Replaying the owner's conversation against the real model: before,
  13 of 20 replies asked for data and 1 quoted it; after, 20 of 20 quote the real numbers with the correct
  average and none switch to English (`Scripts/coach-grounding-eval.swift`).
- Settings turned the daily goal reminder and smart reminders off whenever notification permission was
  missing, including on a fresh install or a restore to a new device, and that also dropped a smart reminder
  suspended for AI availability. It now only reads the permission: your reminders stay on, a notice explains
  why nothing is delivered, and Allow Notifications (or Open Settings, which now opens the app's
  notification settings) fixes it. Allowing notifications from the notice keeps a smart reminder suspended
  while Apple Intelligence is unavailable instead of switching it off.
- Resuming a smart reminder suspended without the user asking no longer shows a "Notifications are
  disabled" alert or a permission prompt every time Settings opens, no longer runs the on-device model while
  notifications cannot be delivered, and runs once even when launch, foreground and Settings overlap (one
  owner, `SmartNotificationService`).
- AI tool output formats step counts and goals through `Formatters`, following the device's number format.
- Onboarding on iPad and in landscape: the content and the Next/Continue button keep a readable width
  (560 pt, centered) instead of stretching edge to edge.

### Documentation

- `SECURITY.md` states the data-at-rest choice (iOS default protection, needed by background refresh and
  Lock Screen widgets); `xcode-security-settings.md` no longer lists RevenueCat.

### Fixed (build 66)

- VoiceOver read the symbol name ("iphone.slash", "sparkles.slash") on the Apple Intelligence
  unavailable banner and state view; the decorative icons are now hidden, since the text explains
  it. The banner became visible on Dashboard and Workouts once the Premium gates were removed, and
  the iOS 26 accessibility audit on CI (build 65, `d04313e`) caught it.
- The Routes & GPX card header is an accessibility container, so its texts keep their own
  identifiers instead of inheriting the card's.

### Removed

- The RevenueCat and RevenueCatUI SDKs, `PremiumAccessStore`, the paywall and every Premium gate, the
  `-force-premium-on/off` and `PREMIUM_ENABLED` launch overrides, the subscription products in
  `StoreKit/TipJar.storekit`, the RevenueCat keys in `Info.plist` and `Local.xcconfig.example`, the
  `verify-revenuecat-lock.sh` and `check-revenuecat-staleness.sh` gates with their tests and CI
  workflow, and `docs/revenuecat/`. The app now sends no data to the developer or to third parties.

### Store and site

- The AIPedometer privacy page on conhecendotudo.com.br describes the new app: nothing collected, Apple as
  the only recipient (the app purchase and the tip), the Notifications permission, and the paired Apple
  Watch receiving steps, goal, streak and weekly steps through WatchConnectivity.

## [1.0.7] - 2026-09-23

App Store listing at R$ 1,99, following the studio's other apps.

### Changed

- About > Privacy Policy, About > Send Feedback and the paywall's Privacy Policy link open
  AIPedometer's own pages on conhecendotudo.com.br, in Portuguese for pt-BR and in English for
  every other language, instead of `mneves75.github.io`. They are the same URLs as the App Store
  listing, which App Review compares (Guideline 5.1.1(i)); `StoreListingTests` pins them.

### Store

- `store/app-store/` holds the App Store listing in `asc metadata` format (en-US and pt-BR), like
  LUME and CaptureVault, and the Brazil price point: a paid download at R$ 1,99 (proceeds R$ 1,48),
  on top of the existing Premium subscription and Tip Jar. The description is organized in
  sections, keeps the subscription terms and the Terms of Use link, and the privacy and support
  links point at AIPedometer's pages on conhecendotudo.com.br. `StoreListingTests` pins the field
  limits, the Terms of Use link and the price; the listing folder must match `MARKETING_VERSION`.
  `docs/appstore/metadata/` keeps only what the listing files do not hold (categories, App
  Privacy answers, review notes).
- Nothing was written to App Store Connect: the app still has no price schedule or availability
  there, its draft version is 1.0.4, and the site's privacy page must first disclose what
  RevenueCat receives (the IDFV, IP address and request details, and aggregate statistics).

## [1.0.6] - 2026-09-23

Findings of a Standards/Spec code review of the 1.0.5 cycle, a whole-app senior review and a
full source-only security audit (15 coverage units, no confirmed vulnerability).

### Added

- The Premium paywall states the auto-renewal terms (charged to the Apple Account, renews at the
  shown price unless cancelled 24 hours before the period ends, managed in Apple Account settings)
  and links to the Terms of Use (Apple's standard EULA) and the Privacy Policy, as App Review
  Guideline 3.1.2 requires next to a subscription purchase.
- The paywall lists GPX route import and Expedition Mode, which Premium already unlocked, and says
  the AI features need an iPhone or iPad with Apple Intelligence turned on.
- Restore Purchases reports its result: restored, no active subscription for this Apple Account, or
  failure. It is disabled while running. It used to do nothing visible when there was nothing to
  restore.

### Fixed

- About > Privacy Policy and Send Feedback opened `aipedometer.app`, a domain that does not resolve.
  Privacy Policy now opens a full policy page (`docs/privacy.html`, English and pt-BR: what stays on
  the device, what RevenueCat receives, retention, deletion and withdrawing consent), and Send
  Feedback opens the support section. App Store metadata uses the same URLs.
- A declined or unanswered Ask to Buy request left the plan buttons disabled on every launch,
  because only a newer verified purchase cleared the pending marker. A pending approval older than
  48 hours (Apple expires the request after 24) is now discarded at launch.
- A failed purchase (for example a declined card) said "Subscriptions are unavailable" and marked
  the whole store unavailable. It now says the purchase could not be completed and leaves the
  paywall usable.
- HealthKit sums and the latest heart rate are clamped before becoming integers. Any app with
  HealthKit write access contributes to them, and `Int(_: Double)` traps on non-finite values or
  anything at or beyond 2^63, which would crash the app on every read of that day.
- A huge but finite HealthKit distance (at or beyond 2^63 meters) still trapped in the distance-badge
  check, which only guarded against non-finite values.
- The expired Ask to Buy marker is also discarded on every paywall refresh, so a process that keeps
  running past the window is released without a relaunch.
- A CoreMotion update queued before pausing a workout could land after resuming and add the
  previous segment's steps a second time.
- The Open Settings button on the AI Coach "Apple Intelligence is off" screen did nothing: the
  coach's link policy, which admits only https links, intercepted the Settings URL.
- The Weekly widget read "Streak 1 days" / "Sequência de 1 dias"; its label and accessibility value
  now come from tested `Localization.widgetStreakLabel`/`widgetWeeklySummary`, which pluralize.
- DEBUG launches can force the "Apple Intelligence is off" state (`-force-ai-disabled`) to check the
  Open Settings button, and an ast-grep rule (`swift-ai-views-no-environment-openurl`) rejects the
  environment `openURL` in the AI availability views. A UI test that waited for the Settings app was
  dropped: the hosted iOS 26.2 runtime starts the transition but never finishes launching Settings.
- The watch no longer logs step, goal and streak values, even redacted.

### Changed

- Labels on prominent accent buttons use the `DesignTokens.Colors.onAccent` token instead of a raw
  `.black`; DESIGN_SYSTEM.md now matches the current text-opacity tokens.
- The GPX parser tracks buffered text length instead of recounting the buffer on every callback,
  removing quadratic work on files with many small text chunks.
- ModelContainer failure messages no longer embed the underlying error, which could carry store
  paths into crash reports; the error is still logged with redacted metadata.
- The Pages deploy job runs only for `refs/heads/master`, including manual dispatches.
- App Store metadata links the standard EULA and states the Apple Intelligence requirement.
- Local agent tool configurations (`.claude/settings.json`, `.codex/`, `.gemini/`, `.kiro/`,
  `.zed/`) are ignored by Git.

## [1.0.5] - 2026-09-22

### Added

- The Premium paywall's unavailable card has a "Try Again" button that re-queries RevenueCat and
  StoreKit without closing the sheet. Debug builds also show the failure class and the SDK message
  under it.
- `AIPedometer-Sandbox` scheme: a Debug run without the local StoreKit file, so the paywall can be
  diagnosed against the real App Store sandbox from Xcode on a physical device.
- `StoreKit/TipJar.storekit` now carries the `AI Pedometer Premium` subscription group with both
  production product IDs, so an Xcode run renders the paywall's plans instead of an empty card.

### Fixed

- Premium store failures now log a non-redacted failure class (`code`, for example
  `CONFIGURATION_ERROR` or `NSURLErrorDomain:-1009`) next to the existing event names, and an
  offering that resolves without packages logs `premium.offering_empty` instead of nothing.
- The paywall no longer shows the unavailable sentence twice when no packages are available.
- The app, watch app and widget Info.plists declare `CFBundlePackageType`
  (`$(PRODUCT_BUNDLE_PACKAGE_TYPE)`). Without it App Store Connect rejected the upload with
  ITMS-90183, so no build of this app had ever reached TestFlight; `validate-release-artifact.py`
  now rejects an artifact that lacks it. Build 61 was rejected and 62 replaces it.

### Changed

- The app declares `ITSAppUsesNonExemptEncryption = false`: its only cryptography is SHA-256 hashing
  and RevenueCat's signature verification over OS-provided HTTPS, so builds after 1.0.5 (62) reach
  TestFlight without a manual export-compliance answer.

### Security

- Log event names are now `StaticString`, so the newly public event field cannot carry a value
  built from runtime data; free-form error text and metadata remain redacted.

## [1.0.4] - 2026-09-19

### Fixed

- Smart reminders omit unavailable wheelchair distance instead of estimating it from a walking stride. Generated titles and bodies are trimmed and checked before scheduling; rejected output does not consume the daily allowance.
- HealthKit workout exports distinguish indoor and outdoor locations.
- Streak start dates remain correct when today's goal is not yet met. Widgets and the watch retain yesterday's completed streak, but clear it after a missed day; the watch also refreshes stale daily totals while visible.
- Live Activities localize workout names without changing stored payloads. Weekly fallback summaries include their missing pt-BR translations.
- Onboarding stays open and shows a save error if the goal cannot be persisted. Foreground refresh retries after startup, deduplicates overlapping requests and ignores stale background work.
- The onboarding Skip button has a 44-point touch target, fixing taps intercepted by the iPad page view's scroll indicator.
- Clearing and restarting a Coach conversation no longer lets an older response cancel the newer Markdown rendering or lose its cancellation handle.
- Streak refresh respects the HealthKit Sync preference and discards pending results after the preference changes, without deleting saved history.
- Training-plan generation checks premium access when requested and before saving. Revoked access cannot add a plan; temporarily unknown access does not cancel work already authorized or erase saved plans.
- Accessibility fixes improve button contrast, let onboarding and dashboard values scale with Dynamic Type, stack constrained actions vertically and switch dashboard statistics to one column at accessibility text sizes. Automated audits now cover onboarding, the dashboard and unfinished-workout recovery.

Publication, real payments and production-device certification are separate from this source update.

## [1.0.3] - 2026-09-15

Corrects 1.0.2, whose fix did not reach the setup it was meant for. Reproduced on an iOS 27
simulator configured through the Settings app as Region United States, Measurement System Metric
and Number Format `1.234.567,89`: 1.0.2 (58) showed **3,788mi** and **8.000 of 10,000 steps**.
Also includes the findings of a pre-release security review and a Standards/Spec code review.

### Fixed

- **Distances follow Settings > Measurement System, not just the region.** iOS keeps that choice as
  a preference outside the locale identifier, so a US-region iPhone set to Metric still reports
  `en_US`, and `MeasurementFormatter`'s natural scale picked yards and miles from the identifier.
  Units now come from `UnitLength(forLocale:usage:)`, which reads the preference: meters, then
  kilometers once the value rounds to 1 km, or miles for distance; meters or feet for elevation gain;
  centimeters or inches for step length. Imperial distances no longer print as `546.807yd`. Applies to
  the dashboard, workouts, routes, the watch, the Live Activity, badge descriptions and the distance
  given to the on-device AI, whose prompts previously hardcoded kilometers.
- **Counts use one number format.** Settings > Number Format is honored by `NumberFormatter` but
  ignored by `.formatted()`, and `%lld` never groups digits, so screens mixed "8.000", "10,000" and
  "10000". Goals (dashboard, onboarding, Settings, widgets), training-plan targets, the AI workout
  card, badge descriptions, the weekly fallback insight and progress accessibility values now share
  the step-count formatter. Three catalog keys moved from `%lld` to `%@` with their translations.
- **VoiceOver skipped the dashboard progress ring.** Its label and value were attached to a stack of
  shapes and hidden text that exposed no accessibility element; the ring is now one element.
- The distance formatter test accepted any string containing "m", which "mi" satisfies. It is
  replaced by exact-locale unit tests, a test that fails when the distance unit disagrees with the
  device's preference, and two UI tests that pin the US-region, Metric, comma-decimal state with
  Apple's test-only preference launch arguments (both observed failing against the 1.0.2 formatting).

### Security

- Pre-release review of GPX import, watch and App Group payloads, URL handling, the on-device AI and
  its tools, premium and tip-jar verification, logging, entitlements and workflows: no confirmed
  vulnerabilities; the 1.0.1 fixes (management-URL allowlist, Release launch overrides, Test Store key
  rejection) still hold.
- Links in AI responses must use HTTPS; plain-HTTP links are no longer tappable.
- A GPX test now feeds a real nested-entity ("billion laughs") document in element text and in an
  attribute. The platform XML parser rejects it; the old test built one large literal and would not
  have noticed a change in that behavior.

## [1.0.2] - 2026-09-15

Superseded by 1.0.3: the fix below did not cover a US region with a metric Measurement System.
Build 58 was installed on a device but never uploaded to TestFlight.

### Fixed

- **Distances follow the device's regional settings.** Number, distance and duration
  formatters now use `Locale.autoupdatingCurrent`, and the app no longer overrides the
  SwiftUI `.locale` environment with a fixed `en-US`/`pt-BR` value. On metric-region
  devices distances render in m/km instead of yards/miles; language selection (English,
  pt-BR only) is unchanged and still resolved through `L10n`/`AppLanguage`.

## [1.0.1] - 2026-09-15

Full review pass: Standards and Spec code review of everything since `v0.96-beta1`, a source-only
security review, module best-practice reviews against the Xcode-bundled Apple documentation, Codex
autoreview, and web research on current expert practice. Every finding and its disposition (fixed,
refuted, declined with reason, deferred with its external blocker) is recorded in
`memory/2026-09-15.md`. Versioning moves to three components, the format
`CFBundleShortVersionString` documents. **Still not shippable to the App Store**: the Release RevenueCat
key blocker from 1.0 is unchanged.

### Fixed

- **Live Activities never appeared.** `Info.plist` lacked `NSSupportsLiveActivities`, so
  `ActivityAuthorizationInfo().areActivitiesEnabled` was false and every workout silently skipped its
  Lock Screen / Dynamic Island activity in every build ever shipped. With the key added, the activity
  lifecycle was reviewed for the first time under real conditions: a finished workout now ends on its last
  metrics instead of zeros, a discarded workout and any activity left by a previous process are dismissed
  immediately, and the launch-time orphan sweep can no longer end the activity a new workout just started.
- **The AI coach forgot the conversation after the app returned to the foreground.** Every activation
  rebuilt the `LanguageModelSession`, which holds the transcript, while the chat still showed the earlier
  exchange. The live session is now kept; when a new one is unavoidable (the model just became available
  again) the visible conversation is cleared so it matches what the model can see.
- **A goal changed during the day was judged by the old goal** in history, streaks, synced daily records,
  AI prompts and training plans, while the dashboard used the new one. Daily consumers now use the goal in
  effect at the end of each day (`goal(forDayContaining:)`).
- **Wheelchair pushes were shown as steps on the Apple Watch and widgets**, with a walking distance
  estimated from them. Snapshots now carry the activity mode (older payloads decode as steps), the watch and
  every widget (including the weekly chart) show the right unit, icon and accessibility text and hide the
  step-based distance, and a mode change bypasses the watch-send and widget-reload throttles. AI recommendations and insights are cached per activity mode.
- The watch app shows the last snapshot the phone sent after a relaunch instead of a placeholder, and the
  first snapshot after the phone app launches is no longer dropped while `WCSession` activates.
- Widget snapshots (for example while adding a widget) no longer show yesterday's total as today's, or the
  gallery's sample numbers as the user's own.
- Settings could cancel a premium smart reminder that a concurrent, newer recovery had just scheduled; the
  toggle stayed on with nothing pending. Premium suspension and preference rules are unchanged.
- Leaving a screen while an AI recommendation was generating cached the generic fallback for the rest of the
  day. AI generation abandoned by its caller is now neither cached nor reported as an error, HealthKit reads
  propagate cancellation instead of reporting a failed query or returning partial daily summaries, and
  HealthKit queries are stopped when their task is cancelled (for example when a background refresh expires).
- On iOS 27, Foundation Models reports failures through new error types (`LanguageModelError` and
  siblings); a context overflow showed a generic error instead of the conversation-limit message. Both SDK
  generations are mapped.
- A failed database read no longer opens a second active goal or re-awards (and re-celebrates) a badge,
  including when storage recovers between the caller's read and the unlock.
- History could hide its loading state or start the weekly analysis while a newer reload was still running.
- On iPad, choosing another sidebar item could leave a pushed detail screen from the previous item on top.
  (Correction: this fix did not work. See 1.2.0.)
- "1 days" / "1 waypoints": streak counts on the dashboard, watch and widgets and waypoint counts use plural
  forms in English and Portuguese.
- GPX imports: finite but impossible elevations no longer overflow route totals (which made the import fail),
  and the 200-character route-name bound now also covers names taken from the filename and routes saved by
  older builds.

### Security

- Release builds no longer honor the `APP_STORE_ID` launch environment variable, which let anyone launching
  the app through `devicectl` redirect the review link to another App Store listing. This was the only
  confirmed finding of the security review (low severity); no medium, high or critical issue was found.
- The subscription-management fallback opens only Apple's `https` subscription page (explicit host
  allowlist), and the AI health-data tool clamps the
  model-supplied day range to 1...90 in code rather than relying on the generation guide.
- CI: `persist-credentials: false` on every checkout, 14-day artifact retention, pushes to the default
  branch are never cancelled mid-run, beta/RC Xcode images are skipped, and the ast-grep rule tests run.
- The device-identifier scan is case-insensitive; the entitlements gate rejects HealthKit in the widget and
  ungated hardened-process keys; the watch privacy manifest declares `CA92.1` (it has no App Group).

### Changed (tooling)

- Script tests and preflight gates run under `/bin/bash` (3.2), matching CI.
- `verify-swift-build-settings.sh` accepts only settings Xcode actually defines (a name that merely appears
  inside another, like `SWIFT_FLAGS` in `OTHER_SWIFT_FLAGS`, now fails) and validates against the project's
  selected toolchain.
- Fixed toolchain selection dying silently under `set -e` when `xcode-select` points at Command Line Tools,
  preflight validating against a different Xcode than the one it reported, the RevenueCat staleness check
  reporting "current" after a malformed upstream SHA, and the TestFlight script exiting silently when a tester
  could not be added.
- Seven localization assertions that could never fail now check catalog membership.

## [1.0] - 2026-09-11

First version numbered for App Store delivery. **It is not shippable yet**: a Release build
resolves no RevenueCat key, because `Config/Local.xcconfig` carries a Test Store (`test_`) key and
`AppConstants.RevenueCat.resolveConfiguration` correctly nils it outside DEBUG. Premium, purchase
and restore are dead in Release until an Apple (`appl_`) key is configured and a new archive is
built — the key is baked into `Info.plist` at archive time, so a later config change is not enough.

### Added

- `Scripts/verify-swift-build-settings.sh` fails when `project.yml` declares a `SWIFT_*` setting the
  selected Xcode does not define, checked against `Swift.xcspec`. The 16 invented
  `SWIFT_UPCOMING_FEATURE_*` names removed in 0.99 survived months of review because nothing
  executed that file; Xcode ignores an unknown setting silently. Scoped deliberately to the `SWIFT_*`
  family, which has a single authoritative source. Its test plants a fabricated name to prove the
  gate fires, and a real-but-unused setting to prove it does not false-positive.
- `Scripts/preflight.sh` now runs as an early CI step, and `package.json` exposes `pnpm check` and
  `pnpm check:full`. Published research on agent instruction files reports roughly 25–40% compliance
  for guidance written as prose against about 95% for the same rule enforced as a gate, so the
  constraints that matter are being moved out of documentation and into checks.
- An "Apple platform references" section in AGENTS.md that derives the bundled-documentation path
  from `xcode-select -p` instead of hardcoding an Xcode location. `/Applications/Xcode-beta.app`
  does not exist on the development host, and a hardcoded pin is precisely what previously pointed
  agents at a toolchain that was not installed.

### Fixed

- `preflight.sh` no longer hard-fails on a fresh clone or a CI runner. A missing generated
  `project.pbxproj` is an expected state rather than a broken host, and the gates that read it are
  skipped with a notice; `core.hooksPath` stays a hard failure locally, where commits would
  otherwise bypass the guard, but is satisfied under CI, which invokes the hook by path.

### Verified

- Full simulator E2E on Xcode 27.0 (27A266a): unit 607/607, UI 20/20, zero failures, zero skips,
  both result bundles validated. This is the first successful run of `Scripts/e2e-simulator.sh`
  since the toolchain selector was repaired; it previously exited at its first line.
- The `LaunchConfiguration`, `AppLanguage` and `WorkoutsView` changes from 0.99 were re-reviewed
  against Apple's bundled Swift 6.2 concurrency documentation and the iOS 27 SDK headers. `Bundle`
  carries `NS_SWIFT_SENDABLE`, so caching it in a `static let` is legal rather than an unchecked
  escape; `.task` for a one-time load matches current SwiftUI guidance; and no removed build setting
  was security-relevant.

### Known gaps

- `ENABLE_ENHANCED_SECURITY: YES` is set while the matching hardened-process entitlements remain
  staged behind `ENHANCED_SECURITY_ENTITLEMENTS=1`, so the compile-time cascade is active but the
  runtime protection is not. Pre-existing and deliberate; revisit when provisioning supports it.
- `SWIFT_APPROACHABLE_CONCURRENCY` and `SWIFT_DEFAULT_ACTOR_ISOLATION` are the Swift 6.2 opt-ins
  Apple recommends for app targets and are not set. Enabling them flips `NonisolatedNonsendingByDefault`
  and `InferIsolatedConformances`, which under warnings-as-errors is a scoped migration, not a
  release-commit edit.
- 14 `#expect(!x.isEmpty)` assertions in `LocalizationTests`/`PluralTests` still cannot fail for
  English-source keys, where `localized != key` is not a valid fix because the catalog key is the
  English string. Needs a design decision about what "localized" means for the source language.

## [0.99] - 2026-09-10

### Security

- Imported GPX route names are bounded at 200 characters. A `.gpx` file is an exchange format and its `<name>` is attacker-controlled; it was previously limited only by the 1,000,000-character element cap, and the whole string was persisted to `UserDefaults` and laid out by Core Text on every visit to the Workouts tab, including the view holding the button that removes it.
- The watch privacy manifest now declares its `UserDefaults` access. `Shared/` compiles into the watch target and reads `UserDefaults`, while the manifest declared no accessed API types — a plausible `ITMS-91053` rejection on upload.
- Dropped the `health-updates` background mode. Nothing in the app registers an `HKObserverQuery`, an `HKAnchoredObjectQuery` or background delivery; the only background work is `BGAppRefreshTask`, which `fetch` alone covers.

### Fixed

- The toolchain selector accepts any supported Xcode (26.x or 27.x) instead of hard-pinning 26. The hard pin failed closed once the host moved to 27, which silently bricked `e2e-simulator.sh`, `install-on-device.sh` and `test-payments-device.sh` while every fast gate stayed green. It now reports each rejected candidate and the version actually found, and exports the resolved version and build so release evidence names the toolchain that produced the artifact.
- CI and CodeQL select a supported Xcode from the same range rather than requiring `Xcode_26*`, so local and hosted runs cannot silently diverge on a major version.
- The RevenueCat staleness workflow no longer fails on exit 10. A known-stale pin is a human retention decision, and failing on it kept the job permanently red, making a real network or provenance error indistinguishable from the routine signal.

### Performance

- `LaunchConfiguration` snapshots the process arguments and environment once. Swift evaluates default arguments at the call site, so the `allowsOverrides` guard never prevented `ProcessInfo.processInfo.environment` from rebuilding a dictionary — measured at 23.7 µs for 87 variables — on every call, and these readers run inside SwiftUI modifier bodies that re-evaluate at live-pedometer cadence.
- `L10n.localized` resolves the app language once per process instead of three times per localized string, across 612 call sites. Callers passing an explicit locale are unaffected.
- `WorkoutsView` loads an imported GPX route in `.task` rather than in a `@State` default. The default expression ran on every view initialization, and `MainTabView` rebuilds all five tabs on each body pass, so every tab switch paid a `UserDefaults` read and a JSON decode on the main thread.

### Changed

- Added `Scripts/preflight.sh`: one command that verifies this host can build and test at all — resolved Xcode version and build, free disk, required tools, `core.hooksPath`, `Config/Local.xcconfig`, generated project — then runs the fast gate tier. The existing script suites run against fixtures and stayed green while the toolchain was unusable.
- Removed 16 invented `SWIFT_UPCOMING_FEATURE_*` build settings. Xcode 27 defines 19 such settings in total and only four of the declared names existed; a build log confirms the compiler received exactly one, `ExistentialAny`. The three real but redundant entries are already implied by `SWIFT_VERSION: 6.2`, and the unrecognized `ENABLE_STRICT_CONCURRENCY` is dropped in favour of `SWIFT_STRICT_CONCURRENCY`.
- Documented the runtime observability that already existed but was unwritten: launch flags usable outside XCUITest, the `log stream` predicate and its `[private]` metadata ceiling, `simctl io screenshot`, and the Debug settings section.
- Rewrote the AGENTS.md startup ritual as an outcome-framed working agreement, per current Fable 5 and GPT-6 Astra guidance that prescriptive step-by-step scaffolding degrades output while contradictory instructions become more harmful.
- Removed `PRAGMATIC-RULES.md`, whose content was already stated in AGENTS.md and which existed to satisfy a reference check.

### Removed

- Deleted dead code with no call sites: `Date+Extensions.swift`, three unused signpost loggers and the `measure`/`measureSync` helpers, `HapticService.warning`/`impact` and its unreachable non-iOS branch, `LiveActivityManager.endActivity(id:state:)`, `WeeklyTarget.targetDescription`, `WorkoutError.notAuthorized`, `SyncPolicy.pullToRefreshWindow`, and the `BadgeType.displayName`/`badgeDescription` aliases.
- Deleted 22 tests that could not fail: assertions with no expectations, a check that a `static let` is identical to itself, tests restating a constant's own arithmetic, round-trips of compiler-synthesized `Codable` conformances, duplicate-raw-value checks the compiler already rejects, and two byte-identical duplicates. The suite is 607 tests in 83 suites, down from 628 in 86, with the arithmetic reconciled test by test.

## [0.98] - 2026-09-08

### Fixed

- Direct App Store screenshot uploads now validate image dimensions before resolving the destination or uploading.
- Local E2E runs require explicit simulator IDs and use those same devices for preparation, testing and recovery. Hosted CI retains automatic selection; requested watch coverage cannot disappear silently.

### Security

- Removed obsolete device-identifier scanner exemptions that allowed identifiers in newly created files to bypass the commit guard.
- Updated the development image-processing dependency affected by GHSA-rgj7-g3m4-5g8c; dependency checks now explicitly include development tooling.
- Dependency freshness requests keep the GitHub token out of process arguments.

### Changed

- CodeQL targets one simulator architecture to avoid compiling the same Swift sources twice; the separate watch 32-bit build remains required.
- Reduced mandatory startup notes while preserving concurrency, persistence, premium and verification lessons.
- Removed completed plan and supergoal artifacts and corrected documentation that no longer matched the source, including the serialization test location, GPX read mechanics, premium reminder enforcement, build-setting ownership, design tokens, the More tab and version references.
- Updated agent guidance for Fable 5.1 and GPT-6 Astra, with concrete completion, retained task context and targeted edits.
- Documented release prerequisites, physical-device acceptance, simulator ownership and promotion of the same verified build from TestFlight to the App Store.

## [0.97] - 2026-09-07

### Changed

- AI streaming snapshot processing avoids repeated Unicode character-count traversals while preserving incremental Markdown behavior.
- Removed unused AI response models, an empty widget source, and redundant workout-list projections and mirror tests.
- Consolidated agent instructions in AGENTS.md with a CLAUDE.md import, conditional task references and a portable staged-content validator.
- Documented isolated build output, simulator ownership, nonzero test-result validation, 32-bit watch builds and beta artifact verification.
- Updated the existing Wrangler development tooling and retained pnpm as its single package manager.

### Fixed

- Test-result validation now rejects skipped runs and inconsistent totals instead of treating partial execution as complete proof.
- Payment release automation now follows ASC 5 command names and JSON response envelopes, and validates the resolved archive configuration before export.

### Security

- Payment release output paths are validated after resolving traversal and symlinks, before directory creation or artifact removal.
- Payment-script regression fixtures now prove sensitive-output redaction and preserve failed command exit codes.
- The commit hook now checks staged device identifiers even when the working tree contains different content.

## [0.96] - 2026-07-27

### Fixed

- Brazilian Portuguese now covers the subscription paywall and the AI insight fallback messages. Eleven strings had no catalog entry and rendered in English on Portuguese devices.
- A workout Live Activity left behind when the app is force-quit or crashes is now cleared on the next launch, and finishing or discarding the recovered workout removes it. Previously it stayed pinned to the Lock Screen with frozen metrics, and starting a new workout added a second one.
- Home Screen widgets no longer present a previous day's totals as today's progress when the app has not refreshed overnight; day-scoped values reset at the day boundary while the goal is kept.
- Losing a subscription now stops premium smart reminders as soon as the store confirms it, instead of waiting for the next app launch.

### Security

- Xcode Preview environment overrides can no longer influence persistence behavior in Release builds.
- GPX import enforces its size limit while reading the file rather than only checking beforehand.
- App Store Connect private keys, provisioning profiles, and signing material are ignored by Git so they cannot be committed accidentally.

### Changed

- Continuous integration runs again: a guardrail that required a maintainer-only local checkout was failing every run and blocking all build and test steps.
- Localization coverage is now verified from the source side, so a user-facing string without a catalog entry fails the test suite instead of shipping untranslated.

## [0.95] - 2026-07-25

### Fixed

- Premium smart reminders now stop when a subscription actually ends, instead of continuing until Settings is next opened. Delivery is paused rather than switched off, so reminders resume on their own after resubscribing.
- Smart reminders are no longer disabled when subscription status simply cannot be checked, such as on an offline launch or while access is still loading. Those states were previously indistinguishable from a cancelled subscription and could switch a paying subscriber's reminders off.
- A temporarily unavailable on-device AI model, for example while it is still downloading, no longer clears the smart reminders setting.

### Changed

- Removed unused AI availability view variants, the unused design-system shadow tokens, and a dead history-window constant; renamed a test suite that covered only the HealthKit test double so its name no longer implies production coverage.

## [0.94] - 2026-07-18

### Added

- Durable recovery UI for unfinished workouts and deferred HealthKit exports, including explicit retry, finish, and discard paths that remain usable after relaunch.
- Deterministic coverage for RevenueCat purchase/sync states, Tip Jar outcomes, HealthKit adapters, background expiration, AI streaming, workout recovery, privacy manifests, and cross-target Watch payload compatibility.

### Changed

- Daily step tracking now owns midnight rollover, live-stream generations, serialized refreshes, and cancellation boundaries explicitly so older HealthKit, Core Motion, Watch, or background work cannot replace newer state.
- iPhone and iPad navigation preserve the logical destination across compact/regular transitions; workout recovery actions, onboarding metrics, charts, and status feedback adapt better to Dynamic Type and VoiceOver.
- RevenueCat is pinned immutably to `5.81.1`; package provenance and staleness are checked without automatic dependency mutation.
- New SwiftData stores live in private Application Support while existing app-group stores remain in place and byte-for-byte untouched to avoid upgrade-time data loss.
- Release metadata advanced to `0.94 (50)`, with App Store notes and operational version references synchronized.

### Security

- Premium access remains fail-closed for missing configuration, failed Trusted Entitlements verification, unrelated entitlements, or Release builds using Test Store configuration.
- Purchase actions are single-flight, startup no longer waits on RevenueCat before local services begin, and cancellation cannot publish late premium state.
- Model-generated links require explicit confirmation and reject credentials, literal IP addresses, loopback, local, and private-network destinations.
- App, watch, and widget privacy manifests now declare no developer collection of Health/Fitness data because those values remain on-device; RevenueCat subscription data remains documented separately for App Store privacy labels.
- Release launch overrides are disabled, security-sensitive logs remain private/redacted, CI actions and tool installers are checksum-pinned, and the exact staged structural-lint hook runs in CI.

### Fixed

- Weekly insights and badge celebrations use generation-owned single-flight tasks so cache invalidation, rollover, cancellation, or a replacement request cannot publish stale state or leave the celebration gate stuck.
- Workout start/resume/finish/discard mutations roll back on persistence failure; terminal operations and export reconciliation are single-flight and idempotent.
- Delayed Watch payloads, expired background work, stale smart-notification authorization, and overlapping AI/HealthKit refreshes can no longer commit obsolete state.
- Premium and Tip Jar errors shown to users are localized and generic while diagnostic detail stays in private logs.
- Tip Jar verification failures remain retryable, payment diagnostics redact local paths and account identifiers, and UI-test markers no longer leave faint automation text in screenshots.

### Tests

- CI now validates script regressions, the staged pre-commit snapshot, `actionlint`, `shellcheck`, RevenueCat freshness, non-zero XCTest execution, CodeQL analysis, and generated-project integrity with stable Xcode 26.
- Simulator lifecycle and command logging are centralized so transient CoreSimulator failures are classified from complete stdout/stderr and retried only when recoverable.

## [0.93] - 2026-07-14

### Fixed

- Pending HealthKit workout exports now retry during app startup and foreground activation even when the heavier daily sync is inside its six-hour throttle window. The lightweight preflight stays local and does not request HealthKit authorization when nothing is pending. A physical forced-failure smoke proved durable pending state, successful relaunch recovery, and no duplicate after a second relaunch.

### Changed

- Release metadata advanced to `0.93 (49)`, with App Store notes and operational version references synchronized.

## [0.92] - 2026-07-13

### Changed

- HealthKit workout export is now durable and idempotent: completed sessions retain a stable export identifier, failed exports remain pending, and bounded foreground/background reconciliation avoids duplicate HealthKit workouts.
- HealthKit daily-record synchronization now performs one range fetch per batch while preserving historical goals, DST boundaries, and soft-delete semantics.
- Shared app/widget/watch step payloads use a latest-value coalescer with a five-second maximum staleness in production, immediate structural/milestone/background flushes, and privacy-safe signposts for persistence and transport operations.

### Security

- Completed a pre-production review of secrets, release overrides, entitlements, privacy manifests, network behavior, dependency provenance, workflow pinning, injection surfaces, unsafe casts, and sensitive logging; no actionable security finding remained after the release-hardening changes below.

### Fixed

- Workout start, resume, finish, and discard now keep their in-memory state transactional when a SwiftData save fails, so retries cannot create phantom, prematurely resumed, or soft-deleted completed sessions.
- Concurrent finish/discard requests are single-flight, preventing duplicate HealthKit exports, Live Activity endings, saves, or a completed workout being soft-deleted by a racing discard.
- Failed goal, badge, and generated-training-plan saves now remove pending inserts and restore mutated fields before a later save can persist phantom state.
- Overlapping weekly-summary and streak refreshes use latest-request-wins semantics, preventing a slower stale request from replacing newer published state or unlocking a stale streak badge.
- Training plans and the HealthKit AI tool now evaluate historical summaries against the goal that was effective on each date, with the current goal used only as fallback.
- The app and widgets now share one canonical `SharedStepData` persistence codec; corrupt app-group payloads are removed instead of being retried indefinitely.
- The physical-device installer now parses large `xcodebuild -showBuildSettings` output from temporary files, avoiding a pipe-buffer deadlock in Bash here-strings.
- Device-identifier scanning now drains large allowlisted match sets through a pipeline instead of a here-string, and the pre-commit fixture no longer relies on deadlock-prone heredocs.
- Release builds ignore test/reset/demo launch overrides and RevenueCat environment overrides; the watch companion no longer requests unused HealthKit or app-group capabilities.
- Workout export retries are single-flight, cancellation-aware, and fair to newly pending sessions; legacy 0.91 rows are not blindly re-exported, and background expiration cannot start new reconciliation work.
- Shared-data persistence invalidates obsolete timers, bounds delay across wall-clock rollback, and flushes durably at background and widget reload boundaries.

### Tests

- Smart notification tests use isolated standard and app-group defaults, eliminating host-state pollution and order-dependent failures.
- Added save-failure retry coverage for workout sessions, app-to-widget payload contract coverage, and overlapping health-refresh regressions.
- Added a large-build-settings regression fixture for the iPhone/Apple Watch installation script.
- Added large-output device-identifier and malformed-entitlements regression gates; invalid plist input can no longer pass a negative capability check.
- CI/CodeQL now select an available Xcode 26.3 image, build the generated project explicitly, run script tests, and reject `.xcresult` bundles with zero tests, failures, or a non-success result.
- CI installs its declared script dependencies, classifies simulator background-assertion timeouts as retryable infrastructure failures, and reserves enough job time for the bounded retry.
- Portuguese localization assertions now load the compiled `pt-BR` resource bundle explicitly, and the Workouts UI driver scrolls until controls are both hittable and geometrically clear of the tab bar.

## [0.91] - 2026-07-13

### Fixed

- **Distance badges are now earnable.** `distance5km`, `distance10km`, and `distanceMarathon` were rendered in the Badges grid but absent from `BadgeDefinitions.all`, so no award path could ever unlock them. They now carry meter thresholds (5 000 / 10 000 / 42 195 m — all within 32-bit `Int` for the watchOS arm64_32 slice) and `StepTrackingService.evaluateBadges` gained a `distance` branch, fed the day's walking/running distance at every refresh site (HealthKit, wheelchair, and motion-fallback paths), mirroring the existing steps/streak award logic. New reproducer suite `BadgeDefinitionsTests` locks in the award-path invariant (every steps/streak/distance badge type must have a definition).
- **Monthly Challenge badge no longer advertised as earnable.** The `.challenge` badge has no challenge system to complete, so `BadgesView` now hides it (unless a historical record somehow holds it) instead of showing a badge that can never be earned.
- **`MARKETING_VERSION` YAML float-trap.** `project.yml` carried `MARKETING_VERSION: 0.90` unquoted, which XcodeGen/YAML parsed as the float `0.9`, shipping `MARKETING_VERSION = 0.9` into the generated project — App Store compares versions segment-by-segment, so `0.9` sorts *below* the prior `0.89`. The value is now quoted (`"0.91"`), and the app version is bumped to `0.91 (47)`.

### Docs

- README no longer claims "bidirectional" watch sync; the companion mirrors the phone's daily step snapshot (sync is phone→watch only).
- Re-synced the `## GUIDELINES-REF` section of `AGENTS.md` with the upstream `~/dev/GUIDELINES-REF/AGENTS.md` (the `check-agents-sync.sh` gate was failing).

## [0.90] - 2026-06-13

### Added

- **Living motion design system (`Shared/DesignSystem/MotionEffects.swift`).** New reduce-motion-aware view modifiers shared across the app: `breathingGlow` (a slow `phaseAnimator` pulse), `goalCelebration` (a one-shot scale pop on goal completion), `scrollFadeIn` (a `scrollTransition` fade/scale for cards in scroll views), and `staggeredReveal` (a per-index rise-and-fade entrance). Every effect collapses to a static, identity-stable state under `accessibilityReduceMotion` and under UI testing, so toggling the setting never resets descendant state.
- **Confetti burst (`Shared/DesignSystem/ConfettiView.swift`).** A self-contained celebration layer drawn with `Canvas` + `TimelineView`. Particle parameters are derived deterministically from the index (no `Math.random`), so there is no retained simulation state. Renders nothing under Reduce Motion / UI testing.
- **Hidden easter egg.** Tapping the Dashboard progress-ring center several times in a row throws a confetti burst with a success haptic. No UI affordance hints at it; it is fully local and disabled under Reduce Motion.

### Changed

- **Dashboard hero redesign.** The progress ring now uses a living mint→cyan→accent angular gradient with a breathing glow and a luminous tip that rides the leading edge of the arc. Step and stat numbers roll with `contentTransition(.numericText)`; the stats grid reveals with a staggered entrance and a scroll-edge fade. Added milestone haptics (`sensoryFeedback`) at each quarter of the goal and a success haptic when the goal is met. New pure `DashboardView.milestoneBucket(progress:)` covered by unit tests (`DashboardMilestoneTests`).
- **History chart redesign.** Goal-met bars use a mint→cyan gradient with a glowing peak cap; history rows fade in on scroll and roll their step counts with numeric transitions.
- **Badges celebration.** The celebration sheet now shows confetti and a breathing glow on the badge icon.
- **Onboarding / AI Coach motion polish.** Onboarding welcome icon breathes and bounces; the goal number rolls as the slider moves. Chat messages slide-and-fade in as they arrive.

### Notes

- All new motion honors `accessibilityReduceMotion` and is suppressed under UI testing; no design-token literals were introduced (effects consume `DesignTokens` spacing/color/animation).
- Design direction follows 2026 mobile UI trends (Liquid Glass as a living material, narrative motion, kinetic typography, spatial depth) researched at the start of the cycle; tracked in `docs/refactor/refactor-ai-pedometer.md`.

## [0.89] - 2026-06-10

### Fixed

- **Launch crash on device (EXC_BREAKPOINT / SIGTRAP, crash type 309).** `MotionService.query(from:to:)` satisfies a `@MainActor` protocol requirement, so its inline completion closure inherited MainActor isolation. `CMPedometerHandler` is a plain Objective-C block (not `@Sendable`), and CoreMotion invokes it on its own background queue — under the iOS 26 Swift runtime a MainActor-isolated closure running off-main trips `swift_task_isCurrentExecutor` (`dispatch_assert_queue`) and traps. This fired through the step-tracking motion fallback (`StepTrackingService.refreshTodayData`), reached on launch and from the background-refresh path that backs smart reminders, so the app crashed on launch on owner-iPhone. The completion handler is now built by a `nonisolated static func makeQueryCallback(...) -> @Sendable …`, mirroring the already-correct `startLiveUpdates`/`makePedometerCallback` pattern in the same file, so it runs nonisolated and resumes the continuation safely off-main. Regression tests `queryCallbackResumesErrorOffMainWithoutIsolationTrap` and `queryCallbackResumesNoDataOffMain` drive the callback from a detached (off-main) task; verified by a clean launch on owner-iPhone.

### Audit

- Reviewed every CoreMotion / HealthKit / WatchConnectivity / notification completion-handler and `withCheckedContinuation` site for the same isolated-closure-on-non-`@Sendable`-callback class. The audit surfaced one more latent instance, now also fixed: **`WatchSyncService.sendMessage`'s `errorHandler`**. `send` runs on `@MainActor` and `WCSession`'s errorHandler block is not `@Sendable` (per `WCSession.h`), so the inline closure inherited MainActor isolation while WatchConnectivity invokes it on a background queue — the same trap, latent because it only fires on a *failed* reachable send. It now uses a `nonisolated static func makeSendMessageErrorHandler() -> @Sendable …`. HealthKit query closures are safe because Apple ships those handlers `NS_SWIFT_SENDABLE` in the iOS 26 SDK; the `StepDataAggregator` actor captures no isolated state; all notification paths use the Swift `async` APIs.

## [0.88] - 2026-06-10

### Changed

- Release-metadata bump to `0.88 (44)` for the first TestFlight/App Store submission attempt of the 0.87 review-cycle changes (Release override lockdown, stale-insight fix, goal/plan caches, Enhanced Security compiler hardening). No source changes beyond the version bump.

### Docs

- Synced every version-referencing doc to `0.88`: `README.md`, App Store publishing playbook, agent build/testing docs, and `test_plan.md`. (`CLAUDE.md`/`AGENTS.md` intentionally carry no hardcoded app version — `project.yml` is the source of truth.)

## [0.87] - 2026-06-10

### Security

- **Release builds no longer honor test launch overrides.** `LaunchConfiguration.isOverridable` returned true in Release when `-ui-testing`/`XCTestConfigurationFilePath` markers were present — both are attacker-suppliable launch inputs via `devicectl` on any Developer-Mode device, so `-force-premium-on` could unlock Premium in a store binary without a purchase. Release now returns `false` unconditionally; every legitimate harness (UI tests, e2e script, CI) runs Debug builds. RevenueCat docs updated to state the overrides are Debug-only.
- **Enhanced Security compiler hardening enabled** via the `audit-xcode-security-settings` audit: project-level `ENABLE_ENHANCED_SECURITY` (security compiler warnings, typed allocators, stack zero-init cascades) plus pointer authentication (arm64e) with an explicit opt-out on watchOS (no arm64e) and SPM arm64e opt-in for RevenueCat (source-only package, verified 0 binary targets) — device build verified. The hardened-process **entitlements** are staged but not default: signing them requires the team provisioning profile to gain the Enhanced Security capability, which needs a one-time interactive Xcode sign-in (`ENHANCED_SECURITY_ENTITLEMENTS=1 Scripts/restore-entitlements.sh` opts in afterwards). Decisions recorded in `xcode-security-settings.md`.
- **Identifier hygiene + guardrail teeth.** Developer team IDs and physical-device identifiers were redacted from tracked docs/memory, and `Scripts/verify-device-identifiers.sh` gained patterns for bare physical UDIDs and UDID-labelled UUIDs in prose (the old patterns only matched command-flag contexts).

### Fixed

- **Daily AI insight no longer inflated by yesterday's steps.** `InsightService.fetchTodayActivityData` merged the app-group shared snapshot into "today" without a freshness gate, so right after midnight (or when the insight task raced the tracking refresh) yesterday's total could be reported — and congratulated — as today's. The merge and both fallback paths now ignore stale snapshots, matching `SmartNotificationService`'s existing gate. Regression test: `dailyInsightIgnoresStaleSharedData`.
- **`Scripts/test-payments-device.sh` TestFlight-group step was dead code**: the embedded `python3 -c` one-liner contained literal `\n` escapes (guaranteed `SyntaxError`), aborting the script after the expensive Release archive on every run. Rewritten as a heredoc.

### Performance

- **Goal lookups are cached.** `GoalService.currentGoal`/`goal(for:)` ran a full-table SwiftData fetch per call, and `StreakCalculator` calls `goal(for:)` once per streak day (up to 400× per refresh, on the main actor, at startup and every foregrounding). Goals are now fetched once and invalidated on `setGoal`.
- **Training-plan lists are cached.** `WorkoutsView` computed properties triggered ~8–10 synchronous plan fetches per body evaluation; `TrainingPlanService.fetchActivePlans()/fetchAllPlans()` now cache with invalidation at the plan mutation points.
- **Workouts carousel query is bounded** (`fetchLimit` 6, completed-only predicate) instead of fetching every workout ever recorded.
- **Watch sync tick path slimmed.** `updateApplicationContext` (plist + XPC per CMPedometer tick) now shares the existing time/step-delta throttle, and the payload encode is skipped entirely when no channel is due.
- Per-render formatter allocations hoisted to cached statics (Dashboard relative-date formatter, Live Activity distance formatter, logger ISO8601 formatter).

### Changed

- Dead code removed: the caller-less AI goal-recommendation path (`generateGoalRecommendation`, prompt builder, `GoalRecommendation` model), `StepTrackingService.fetchTodayActivityCount`, the permanently no-op `registerBackgroundTasks` startup-coordinator step (registration correctly happens in `App.init`), the uncompilable `#else` duplicate of `SharedStepData` in `WatchSyncService`, and the widgets' drifted `WidgetStepData` duplicate (widgets now decode the canonical `SharedStepData`, schema-version aware).
- `saveWorkout`'s duplicated end/finish completion pyramid extracted to one helper; soft-deprecated `presentationMode` replaced with `dismiss`/`isPresented`; `StepTrackingService` gained injectable `calculator`/`sendToWatch` seams.

### Tests

- The 0.85 current-day-merge guard is now mutation-covered: new tests prove a past day is not inflated by today's live total (verified red with the guard removed) and that non-steps mode skips the merge. Suite grew to 460 tests / 79 suites, all passing.
- XCTest stragglers converted to Swift Testing; 11 tautological tests (`XCTAssertTrue(true)`, `XCTAssertNotNil` on non-optionals) deleted; first use of `@Test(arguments: zip(...))` for the DesignTokens monotonicity chains; onboarding accessibility IDs centralized in `A11yID`; `TestUserDefaults` now fails loudly instead of silently falling back to `.standard`.

### Docs

- Synced every version-referencing doc to `0.87`: `README.md`, App Store publishing playbook, agent build/testing docs, and `test_plan.md`. New decision document `xcode-security-settings.md`. Toolchain notes (Xcode 27 beta as machine default, `DEVELOPER_DIR` pinning, simulator runtime `match set`) recorded in `MEMORY.md`.

## [0.86] - 2026-05-31

### Changed

- Release-metadata bump to `0.86 (42)` for the on-device install milestone of the 0.85 review-cycle change (current-day summary merge now uses the shared `DailyStepCalculator`). No source changes beyond the version bump.

### Docs

- Synced every version-referencing doc to `0.86`: `README.md`, App Store publishing playbook, agent build/testing docs, and `test_plan.md`. (`CLAUDE.md`/`AGENTS.md` intentionally carry no hardcoded app version — `project.yml` is the source of truth.)

## [0.85] - 2026-05-31

### Changed

- **Full-review audit cycle (0.85 (41)).** A fresh multi-agent review (concurrency/data-races, state/data correctness, security/privacy, SwiftUI UX/accessibility, test quality) with adversarial verification against the real source found **0 critical, 0 high, 0 medium** correctness defects. Several reviewer findings were already fixed in 0.83 (zero-length streak start, zero-week trend) and were verified as such rather than re-applied.

### Fixed

- **Current-day summary merge now uses the service's shared day-boundary calculator.** `StepTrackingService.mergeCurrentDaySummaryIfNeeded` decided "is this today?" with a one-off `Calendar.current.isDate(_:inSameDayAs:)` — the only spot in the service that bypassed the injected `DailyStepCalculator` used by every other day-boundary decision (`seedLiveBaseline`, `currentBaseline`, `seedPendingBaselineIfNeeded`). It now routes through `calculator.didCrossMidnight`, keeping the merge consistent with the rest of the live-baseline logic and exercisable under a fixed test calendar. Behavior-preserving (both reflect the live time zone); no user-visible change.

### Notes

- **Live pedometer updates bypass the `refreshChain` serialization** (verified real, accepted not fixed): live CMPedometer ticks mutate the same `todaySteps`/`liveBaseline` state the refresh chain protects. The refresh's synchronous tail keeps the final state self-consistent, so the only artifact is a self-healing sub-second flicker; chaining live updates onto the refresh would break the synchronous live-update contract and add a hot-path cost on every tick. See `implementation-notes.html#finding-085-live-interleave`.

### Docs

- Synced every version-referencing doc to `0.85`: `README.md`, App Store publishing playbook, agent build/testing docs, and `test_plan.md`. (`CLAUDE.md`/`AGENTS.md` intentionally carry no hardcoded app version — `project.yml` is the source of truth.)

## [0.84] - 2026-05-31

### Changed

- Release metadata bump to `0.84 (40)` and on-device install milestone for the 0.83 audit-cycle fixes (goal-change gap, zero-week trend, streak start date, off-main GPX parse, DesignTokens cleanup). No source changes beyond the version bump. Built and **installed** on the `owner-iPhone` physical device (iPhone 17 Pro Max) — verified `0.84 (40)` present via `devicectl device info apps`, with the embedded watch app auto-delivered to the paired Apple Watch. Post-install launch initially failed because the device was locked (`FBSOpenApplicationErrorDomain error 7`); after the device was unlocked, a bounded auto-retry **launched the app successfully** on owner-iPhone.

### Docs

- Synced every version-referencing doc to `0.84`: `README.md`, App Store publishing playbook, agent build/testing docs, and `test_plan.md`. (`CLAUDE.md`/`AGENTS.md` intentionally carry no hardcoded app version — `project.yml` is the source of truth.)

## [0.83] - 2026-05-31

### Fixed

- **Daily-goal change left a sub-millisecond gap with no active goal.** `GoalService.setGoal` read `Date()` twice — once to close the previous goal and once (`.now`) to start the new one — so for the instant between them `goal(for:)` matched neither goal and silently fell back to the default daily goal. Both timestamps now share one value, so the closed goal's `endDate` equals the new goal's `startDate` exactly.
- **Week-over-week trend read "stable" when recovering from a zero week.** `HealthKitSyncService` computed no percentage change against a zero prior week, so going from no activity to active still reported "stable" in the AI context snapshot. A zero baseline with current activity now reports "increasing".
- **Streak start date was a future day for a zero-length streak.** `StreakCalculator` computed `-(streakCount - 1)` even when the streak was 0, resolving to *tomorrow*. An inactive streak now reports `streakStartDate == nil`. (No user-visible surface consumed this yet; corrected for model honesty.)

### Changed

- **GPX route import now parses off the main actor.** A selected GPX file (up to the 5 MiB cap) was parsed synchronously in the file-importer callback, hitching the dismissal animation on large routes. Parsing now runs on a background task and the `Sendable` result is applied back on the main actor.
- **DesignTokens enforcement cleanup.** Replaced literal visual constants with existing tokens where an exact-value token exists: Live Activity card `cornerRadius` → `CornerRadius.xl`, Live Activity stat icon frame → `IconSize.sm`, Health Access help-sheet number column → `IconSize.xs`. Zero rendered-size change. Remaining widget chart/ring geometry literals are intentional local layout math with no semantic token (documented in implementation notes).
- Release metadata bump: updated app version/build to `0.83 (39)`.

### Tests

- Added regression tests (each proven to fail before its fix): goal-change leaves no gap between goals, week-over-week trend increases from a zero baseline, and an active streak reports its first day while a zero streak reports `nil`.

### Docs

- Recorded a full goal-mode audit cycle in `implementation-notes.html`: ~14 reviewer-claimed critical/high findings were adversarially verified against the real code and **all were refuted** (false positives or documented-intentional designs); only LOW/MEDIUM polish remained, which is fixed or justified here.
- Synced every version-referencing doc to `0.83`: `README.md`, App Store publishing playbook, agent build/testing docs, and `test_plan.md`.

## [0.82] - 2026-05-28

### Fixed

- **Step count could visibly regress under concurrent refreshes.** `StepTrackingService.refreshTodayData()` had no in-flight guard, so overlapping callers (app foreground, background refresh, pull-to-refresh, settings changes) could interleave across its `await` points — an older, stale HealthKit read could overwrite a newer one and corrupt the live step baseline until the next clean refresh. Refreshes are now serialized so each runs to completion atomically, in call order. A prior cycle had justified this as idempotent; a concrete non-idempotent interleaving (live-baseline corruption) was found and fixed this cycle.
- **AI coaching over-reported earned badges.** The AI context snapshot counted raw `EarnedBadge` rows; older stores can contain duplicate rows for the same badge (the rest of the badge code dedups defensively). The count now reflects distinct badge types, matching the deduped value shown in the Badges UI, so the AI prompt no longer inflates the total.

### Tests

- Added a regression test proving concurrent `refreshTodayData()` calls are serialized (verified failing without the guard: two callers reached the HealthKit fetch simultaneously).
- Added a regression test proving the AI badge count de-duplicates by badge type.

### Changed

- Release metadata bump: updated app version/build to `0.82 (38)`.

### Docs

- Synced every version-referencing doc to `0.82`: `README.md`, App Store publishing playbook, agent build/testing docs, and `test_plan.md`.

## [0.81] - 2026-05-28

### Changed

- Release metadata bump: updated app version/build to `0.81 (37)`.

### Docs

- Synced every version-referencing doc to `0.81`: `README.md`, App Store publishing playbook, agent build/testing docs, and `test_plan.md` (which had drifted to `0.76`).
- Recorded the streak data-access seam in `MEMORY.md`: `StreakCalculator` now reads its historical window through `StepHistoryProviding.fetchDailySteps` (one bucketed `HKStatisticsCollectionQuery`) instead of one query per day.

## [0.80] - 2026-05-28

### Performance

- Streak calculation now prefetches its historical window in a single `HKStatisticsCollectionQuery` instead of issuing one `HKStatisticsQuery` per day (previously up to 400 serial HealthKit round-trips). The cost no longer scales with streak length, so engaged users with long streaks no longer pay seconds of serial query latency and battery on every startup, foreground, and goal change. Streak semantics are unchanged.

### Security

- Hardened the GPX importer against internal-entity expansion ("billion laughs"): a single element's accumulated text is now capped, so a small but hostile GPX cannot balloon memory before the existing element caps trigger. (`shouldResolveExternalEntities` already blocked XXE.)

### Changed

- Release metadata bump: updated app version/build to `0.80 (36)`.

### Tests

- Added `StreakCalculatorTests` (the streak engine previously had no direct coverage): consecutive-day counting, today-included vs. not, gap-breaks-streak, per-day historical goals, empty history, the 400-day lookback cap, and a query-count contract asserting a single bucketed daily query.
- Added a GPX parser regression test for the element-text cap.

## [0.79] - 2026-05-28

### Changed

- Release metadata bump: updated app version/build to `0.79 (35)`.
- Centralized icon sizing, component dimensions, and corner radii into `DesignTokens.IconSize` and extended `DesignTokens.Sizing`; replaced literal `.frame(width: 32/36/44/100, height: …)`, `cornerRadius: 8/10/12`, and chart/card magic numbers across Dashboard, History, Badges, Workouts, AI Coach, Settings, About, Premium gating, and AI availability surfaces.
- Switched fixed `.frame(height:)` to Dynamic-Type-safe `.frame(minHeight:)` on the History weekly chart and badge cards so large accessibility text sizes no longer clip content.
- Resolved the onboarding scroll-page bottom inset and AI Coach chat-bubble gutter to named tokens (`onboardingPageBottomInset`, `chatBubbleGutter`) instead of inline literals.

### Docs

- Updated `DESIGN_SYSTEM.md` and `FRONTEND_GUIDELINES.md` with the new icon-size, component-sizing, and corner-radius rules.
- Synced README, App Store publishing playbook, and agent build/testing docs with the `0.79 (35)` release.

### Tests

- Full simulator verification passed on iPhone 17 (iOS 26.5 Simulator): `480` tests passed, `0` failures, `0` skipped (XCTest unit + Swift Testing + 16 XCUITest UI). Build succeeded with `xcodegen generate` + entitlement restore.

### Fixed

- Honored Reduce Motion across animated dashboard, AI, badge, history, workout, and availability surfaces, and improved VoiceOver summaries for progress rings, widgets, watch summaries, support actions, and selected iPad sidebar rows.
- Made onboarding scroll-safe on compact screens, restored VoiceOver page-position context for the custom dots, preserved Skip as a no-permission-request exit path, and prevented the final onboarding step from completing before permission/goal persistence work finishes.
- Hardened Premium AI fail-closed behavior by removing UI-test auto-unlock and product-ID fallback access, requiring tests to opt into forced premium explicitly.
- Gated GPX route import at the import boundary, so non-premium users cannot bypass the Workouts card gate through direct import actions.
- Requested every HealthKit quantity type written with workout samples, including steps, distance, and active energy.
- Removed the unused BGProcessing task registration/configuration path instead of carrying a no-op background entitlement.
- Validated Foundation Models training-plan payload bounds before persistence and fall back to deterministic local plans when generated output is unsafe or incomplete.
- Made the payment device validation script delete only canonical build-artifact paths under the repo's `build/ipa` directory.

### Changed

- Live Activity workout distance now uses the app's measurement formatter instead of a hardcoded kilometer label.
- Live Activity workout distance uses a shorter `DIST` label because the formatted value already carries the natural unit.
- Locked badge cards keep their card readability while dimming only the locked icon.
- Training-plan generation now presents a blocking loading state instead of allowing concurrent form edits while a plan is being generated.

### Tests

- Added regression coverage for HealthKit write authorization, premium fail-closed behavior, training-plan validation, GPX import gating, removed background processing, motion-aware accessibility helpers, and payment-script path safety.
- Full simulator verification passed on iPhone 17: 16 XCTest unit tests, 438 Swift Testing tests, and 16 UI tests. Build, static analyzer, project generation, string-catalog validation, AGENTS sync, device-identifier scan, and payment-script safety tests also passed.

## [0.78] - 2026-05-23

### Changed

- Release metadata bump: updated app version/build to `0.78 (34)`.
- App Store publishing commands and top-level version references now point to `0.78`.
- Moved GPX route file-access and storage orchestration behind `GPXRouteImporter`, keeping Workouts focused on UI state while preserving local-only Routes & GPX behavior.
- Moved active training-plan workout recommendation projection into `TrainingPlanRecord`, so Workouts consumes a model-owned current-week recommendation instead of duplicating plan mapping logic.

### Docs

- Synced README, App Store publishing playbook, build/testing agent docs, and local memory with the `0.78 (34)` release.

### Tests

- Full simulator suite passed on iPhone 17 after the architecture cleanup: 16 XCTest unit tests, 435 Swift Testing tests, and 15 UI tests.

## [0.77] - 2026-05-20

### Added

- Added Premium-gated Expedition Mode on the Workouts screen; when enabled for a session, live workout metrics refresh at a lower cadence to reduce battery impact during long walks and hikes.
- Added a Premium-gated Routes & GPX card on Workouts with local GPX import, route preview, distance, elevation gain, waypoint count, estimated duration, and persisted last-route storage.
- Added latest HealthKit heart-rate read support and a Dashboard heart-rate stat card.
- Upgraded the imported GPX preview from a static route sketch to a non-interactive MapKit preview with start/finish markers and a route polyline.

### Fixed

- Fixed a regression where the Dashboard heart-rate card never displayed data because the production `HealthKitServiceFallback` wrapper inherited the protocol's default `fetchLatestHeartRate` (returning `nil`) instead of forwarding to the primary or demo HealthKit service.
- Hardened the GPX route importer against malformed or hostile input: file payloads are size-capped at 5 MiB before allocation (`GPXRouteImporter` checks file attributes before mapping into memory), parsing aborts after 50,000 track points / 5,000 waypoints, non-finite or out-of-range coordinates and elevations are rejected, and external XML entity resolution is explicitly disabled (XXE defense in depth).
- Made the test-only forced-premium / forced-HealthKit-sync launch overrides fail closed in App Store release builds, so a stray launch argument or environment variable on a tampered binary cannot unlock Premium AI or reshape user data.
- Gated AI-generated badge celebrations behind the same Premium boundary as the rest of the AI surfaces (Foundation Models is no longer invoked from `BadgeService` for non-Premium users), and reset the smart-notification interruption level from `.timeSensitive` to `.active` so coaching reminders respect Focus modes.
- Replaced `MotionService.query`'s `CMPedometer.startUpdates(from:)` workaround (live-updates API used for a one-shot read, manually guarded by a dedupe lock and `defer { stopUpdates() }`) with Apple's purpose-built `queryPedometerData(from:to:withHandler:)` — same behavior, no manual teardown, no callback dedupe gymnastics.
- Removed `AIPedometer/Core/Workouts/WorkoutService.swift`, which had no callers anywhere in production or tests after `WorkoutSessionController` superseded it; the leftover file was a maintenance hazard.
- Hardened RevenueCat premium access so unrelated active entitlements, expired historical premium products, or failed Trusted Entitlements verification cannot unlock Premium AI.
- Fixed the Premium sheet so an offering without a published RevenueCat Paywall v2 uses the app-owned package UI instead of showing RevenueCat's default debug paywall banner.
- Aligned target privacy manifests with Apple's official Health/Fitness data type identifiers and the no-analytics privacy promise.
- Removed invalid Health/Motion required-reason API categories and declared UserDefaults app-group access with the appropriate Apple reason code.
- Made app structured logger metadata values redacted by default to avoid exposing health-related data, paths, or launch arguments in OS logs.
- Localized HealthKit debug and premium subscription period labels through the app localization path.

### Docs

- Documented the RevenueCat Trusted Entitlements fail-closed behavior in the premium setup and operations docs.
- Added a dedicated RevenueCat + Apple payments setup runbook covering App Store Connect subscriptions, In-App Purchase Key setup, RevenueCat products/entitlements/offerings, local `xcconfig` wiring, sandbox/TestFlight validation, review notes, troubleshooting, and go-live checks.
- Synced README, App Store, testing, security, tech-stack, RevenueCat, and project field-guide docs with the 2026 source/security review and ASC/Xcode verification flow.
- Regenerated the Xcode project from `project.yml` so local ASC/Xcode version metadata matches `0.77 (33)`.
- Updated the PRD to reflect the current RevenueCat-backed Premium AI requirement instead of treating subscriptions as out of scope.
- Documented the recurring `devicectl` warning `Failed to load provisioning paramter list ... No provider was found.` as a host-side CoreDevice/Xcode issue that can appear even when install/launch succeeds.
- Clarified that `Scripts/install-on-device.sh` may hit a first launch denial when the iPhone is locked and then recover on the built-in retry path.

### Changed

- Release metadata bump: updated app version/build to `0.77 (33)`.
- App Store publishing commands, metadata drafts, and top-level version references now point to `0.77`.

### Tests

- Verified the release with targeted RevenueCat, startup, step-tracking, HealthKit, localization, and UI regressions; full simulator test suite (`462` tests), static analyzer, project generation, plist/string-catalog validation, AGENTS sync, and device-identifier scan.

## [0.76] - 2026-03-25

### Changed

- Release metadata bump: updated app version/build to `0.76 (32)`.
- App Store publishing commands and top-level version references now point to `0.76`.

### Tests

- No code changes in this release; verification was limited to release metadata/doc integrity checks.

## [0.75] - 2026-03-25

### Added

- Official `RevenueCatUI` integration for the iOS app target, enabling the native RevenueCat SwiftUI paywall and Customer Center on top of the app-owned premium state layer.
- Regression coverage for premium startup/loading behavior, smart-reminder fail-closed behavior, and training-plan AI unavailability handling.

### Fixed

- Premium access now preserves entitlement state even when offerings fail to load, avoiding false lockouts after a successful purchase or restore.
- Dashboard, History, AI Coach, Workouts, and Training Plans now show a consistent premium-loading state instead of flashing a false gate while customer info is still resolving.
- History weekly AI card now renders a proper empty state instead of showing a blank premium/AI section.
- HealthKit Sync setting changes now refresh current-day tracking state immediately so the dashboard and shared state do not keep stale values.
- Smart reminders now fail closed when premium or AI availability disappears, and reminder scheduling only remains enabled after a successful schedule operation.
- Training-plan generation now preserves the concrete AI unavailability reason instead of collapsing every unavailable state into `modelNotReady`.

### Changed

- Release metadata bump: updated app version/build to `0.75 (31)`.
- RevenueCat local test-store configuration now defaults to the provided local key with entitlement `premium` and offering `default`.

### Tests

- Full simulator release verification passed with RevenueCatUI enabled: `395` unit tests and `14` UI tests.
- Physical-device release verification passed on `owner-iPhone` after install and direct launch.

## [0.74] - 2026-03-10

### Changed

- Release metadata bump: updated app version/build to `0.74 (30)`.
- Release publication sync for the already-verified RevenueCat and workouts codebase shipped in `0.73`.

### Tests

- Release verification: regenerated the Xcode project with `xcodegen generate`, confirmed `AGENTS.md` sync, and reran the full simulator test suite before tagging and publishing.

## [0.73] - 2026-03-10

### Added

- RevenueCat-based premium access management with a native SwiftUI paywall, entitlement-aware feature gates, and local configuration via `Config/Local.xcconfig`.
- Local Markdown rendering support for AI coach/chat surfaces using native `AttributedString(markdown:)`, removing the external `SwiftFastMarkdown` dependency.
- Regression coverage for RevenueCat configuration resolution, premium launch overrides, recent workout filtering, and HealthKit workout sample generation.

### Fixed

- Workout recommendations and training-plan generation now fail closed to deterministic localized fallback content when Foundation Models return invalid, partial, or unavailable responses.
- HealthKit workout saving now persists workout samples for steps, distance, and calories instead of saving workouts without quantity payloads.
- Training Plans and Workouts surfaces now prioritize the user’s active saved plan over speculative AI recommendations and hide raw model-error copy from the UI.
- Recent workouts now exclude in-progress sessions and render a clearer empty state when there is no completed history.

### Improved

- Premium-gated experiences now cover dashboard AI insights, weekly history trends, AI Coach, smart reminders, training-plan creation, and AI workout recommendations with a consistent unavailable-subscriptions state.
- About screen now explains recurring premium support separately from the one-time tip jar.

### Changed

- Release metadata bump: updated app version/build to `0.73 (29)`.

### Tests

- Release verification: unit tests passed with `368 tests / 68 suites`; UI tests passed with `14 tests / 0 failures`, plus a focused rerun of `testWorkoutsShowPremiumGatesWhenPremiumIsForcedOff` passed with `1 test / 0 failures`.

## [0.72] - 2026-03-06

### Fixed

- Launch startup and the first foreground lifecycle refresh are now sequenced so the app does not double-run HealthKit refresh/sync work on first activation.
- Shared App Group step data now fails closed instead of falling back to process-local defaults, and corrupted payloads are quarantined on decode instead of poisoning all future reads.
- SQLite reset now removes the real `default.store-wal` and `default.store-shm` sidecars so UI-test resets and local store wipes do not leave stale state behind.
- HealthKit fallback now propagates real authorization/query failures to sync and workout flows instead of silently relabeling them as fresh zero-step data.
- Weekly summaries now merge the live current-day total before publishing to shared state so charts and widgets stay aligned with the dashboard ring.
- Workout discard now awaits Live Activity shutdown, initial live-metrics warm-up no longer surfaces a false “metrics unavailable” error, and post-HealthKit reconciliation-ID persistence failures are logged separately from HealthKit write failures.
- Training plan generation now rejects unpersistable weekly-target payloads, blocks overlapping generation requests, and rolls back in-memory status mutations when persistence saves fail.

### Improved

- Added regression coverage for startup/lifecycle gating, background-task completion races, shared-step payload staleness/corruption handling, SQLite sidecar cleanup, HealthKit fallback behavior, weekly-summary merging, training-plan fail-closed behavior, and workout shutdown/persistence edges.
- Agent guidance now includes the explicit Xcode AdditionalDocumentation path for Swift / iOS/iPadOS 26 code in both `AGENTS.md` and `CLAUDE.md`.

### Changed

- Release metadata bump: updated app version/build to `0.72 (28)`.

## [0.71] - 2026-02-24

### Fixed

- watchOS sync now handles interactive message payloads via `WCSessionDelegate.session(_:didReceiveMessage:)`, preventing dropped updates when the phone sends direct messages.

### Improved

- App Store publishing toolkit:
  - `Scripts/appstore-materials-prepare.sh` to assemble an ordered screenshot package from UI-test captures.
  - `Scripts/appstore-screenshots-validate.sh` to enforce ASC-compatible dimensions (`IPHONE_65` and `IPAD_PRO_3GEN_129`).
  - `Scripts/appstore-screenshots-upload.sh` to upload screenshot sets via `asc`, with optional automatic localization-ID resolution.
  - `Scripts/appstore-publishing-preflight.sh` to run screenshot matrix check + prepare + validate + optional upload dry-run in one command.
- App Store publishing documentation bundle in `docs/appstore/`:
  - `PUBLISHING_PLAYBOOK.md` (industry-standard flow + checklist),
  - metadata templates for `pt-BR` and `en-US`,
  - screenshot package instructions.
- Marked remaining English string-catalog entries as fully translated status for release readiness.

### Changed

- Release metadata bump: updated app version/build to `0.71 (27)`.
- Documentation sync: aligned release references across `README.md`, App Store playbook examples, and agent build docs.
- Removed redundant watch-only shim file `AIPedometerWatch/WatchDataModels.swift`.
- Localization policy is strict: only devices set to `pt-BR` use Portuguese (Brazil); all other device languages default to English (`en-US`).
- Localization pipeline now resolves strings through `L10n.localized(...)` using explicit app-locale mapping, removing the previous persistent `AppleLanguages` override side effect.

### Tests

- Full quality gate green on release commit: `xcodebuild -scheme AIPedometer -destination 'platform=iOS Simulator,name=iPhone 17' test` (`336 tests`, `66 suites`).

## [0.7] - 2026-02-24

### Fixed

- Background task registration now dispatches handler execution on the main queue with explicit actor isolation, removing the `@unchecked Sendable` wrapper used for `BGTask` bridging.
- Prompt distance formatting in AI services now uses Swift `FormatStyle` number formatting instead of legacy `String(format:)` interpolation in user-context prompts.

### Improved

- MetricKit telemetry logging now uses modern one-decimal `FormatStyle` formatting for memory, CPU, disk, animation hitch, and hang duration fields.
- Added repository-local `PRAGMATIC-RULES.md` and `SECURITY-GUIDELINES.md` documents to satisfy required guideline references in `AGENTS.md`.

### Changed

- Release metadata bump: updated app version/build to `0.7 (26)`.
- Documentation sync: aligned `README.md` version reference with `project.yml`.

## [0.6] - 2026-02-24

### Fixed

- Workouts: fixed a race condition during `preparing` state where discarding or finishing a workout before authorization completed could leave inconsistent in-memory state and continue parts of the startup pipeline.
- Workouts: replaced fragile fixed bottom spacing in scroll content with safe-area-aware bottom inset behavior so the primary CTA is not obscured by the tab bar.
- AI prompts: workout recommendation output now receives explicit app-language instruction to avoid mixed-language responses in localized UI.

### Improved

- Physical-device install workflow (`Scripts/install-on-device.sh`) now supports explicit paired Apple Watch install/verification by name.
- Physical-device install workflow now includes retry controls for build/install/verify and destination timeout tuning.
- Device install flow now auto-falls back from Xcode beta to stable Xcode when beta fails with embedded watch runtime mismatch.
- Device install flow now verifies iOS and watch bundle installation via `devicectl device info apps` after install.
- Dashboard/History/Workouts now share the same tab-bar-aware scroll inset modifier for consistent bottom-safe content layout.

### Tests

- Added workout regression tests for discard/finish during `preparing` to prevent startup-state leaks and stale transitions.
- Expanded state machine tests to cover `preparing -> discard` and `preparing -> finish` transitions.
- Updated install-script shell tests to validate iOS + watch install/verify paths and retry-aware behavior.
- Added prompt coverage ensuring workout recommendation prompt includes app-language directive.
- Strengthened workouts UI assertions to enforce tappable `Start Workout` button and frame separation from tab bar.

### Changed

- Release metadata bump: updated app version/build to `0.6 (25)`.
- Documentation sync: aligned release references across project docs.

## [0.5] - 2026-02-24

### Improved

- History AI weekly analysis flow is now resilient to concurrent in-flight generation: the History tab returns a deterministic fallback instead of surfacing transient contention failures.
- History tab analysis loading was consolidated to a single trigger path, reducing duplicate generation attempts and improving refresh consistency.
- Foundation Models one-shot request paths now use isolated per-call sessions, reducing context bleed across independent AI requests.

### Tests

- Added deterministic concurrent weekly-analysis coverage to ensure one active generation call with fallback behavior for overlapping requests.

### Changed

- Release metadata bump: updated app version/build to `0.5 (24)`.
- Documentation sync: aligned release references across project docs.

## [0.4.20] - 2026-02-11

### Changed

- Release metadata bump: updated app version/build to `0.4.20 (23)`.
- Documentation sync: aligned version references across project docs.

## [0.4.19] - 2026-02-11

### Improved

- AI Coach: stream-render telemetry now breaks down stale discards into `stale_discarded_before_render` and `stale_discarded_after_render`, while preserving aggregated `stale_discarded_updates`.
- AI Coach: aggregated `stale_discarded_updates` is now derived from phase counters (`before_render + after_render`) to eliminate counter drift risk in telemetry accounting.
- AI Coach: stream-render warning severity now triggers only for `stale_discarded_after_render` (work discarded after expensive render); pre-render stale discards are treated as informational coalescing.
- AI Coach: live stream markdown renderer is now injectable in `CoachService` (default unchanged), enabling deterministic performance/telemetry tests without altering production behavior.

### Tests

- Added invariant coverage ensuring aggregated stale-discard telemetry equals the sum of pre-render and post-render stale counters.
- Added deterministic coverage for stale-after-render telemetry using an intentionally slow injected live renderer.

### Changed

- Release metadata bump: updated app version/build to `0.4.19 (22)`.
- Documentation sync: aligned version references across project docs.

## [0.4.18] - 2026-02-11

### Improved

- AI Coach: `CoachService` now marks non-UI internal state with `@ObservationIgnored` to avoid unnecessary Observation churn during high-frequency streaming updates.
- AI Coach: stream-render telemetry now classifies expected coalescing/backpressure as informational (`ai.coach_stream_render_coalesced`) and reserves warnings for stale-discarded updates.
- AI Coach: stream-render telemetry field was clarified from dropped-by-backpressure to `uncommitted_updates` (scheduled but not committed), matching actual runtime accounting.
- AI Coach: stream-render telemetry now also captures explicit `dropped_by_backpressure` from `AsyncStream.YieldResult`, while preserving `uncommitted_updates` as a derived accounting metric.
- AI Coach: stream telemetry now tracks `terminated_input_yields` separately and only counts `scheduled_updates` for enqueued/dropped yields (excluding terminated attempts), improving accounting precision.
- AI Coach: stream markdown pipeline was simplified to a single background render worker that commits directly on `@MainActor`, removing an intermediate output stream stage and reducing concurrency surface area.
- AI Coach: live stream worker now performs a stale-generation pre-check before markdown rendering, avoiding expensive renders for already superseded snapshots.

### Tests

- Added coverage ensuring `clearConversation()` does not publish telemetry snapshots from a cancelled/stale generation.

### Changed

- Release metadata bump: updated app version/build to `0.4.18 (21)`.
- Documentation sync: aligned version references across project docs.

## [0.4.17] - 2026-02-11

### Changed

- Release metadata bump: updated app version/build to `0.4.17 (20)`.
- Documentation sync: aligned version references across project docs.

## [0.4.16] - 2026-02-11

### Improved

- AI Coach: streaming Markdown rendering was refactored to a single worker-pipeline per response (`AsyncStream` + `bufferingNewest(1)`), replacing the previous per-chunk task fan-out.
- AI Coach: live render updates now use generation-fenced delivery through an explicit input/output pipeline, preventing stale rendered chunks from being committed after cancellation or clear events.
- AI Coach: stream rendering keeps burst coalescing (debounce) while avoiding repeated detached-task churn under high-frequency model token snapshots.
- AI Coach: added explicit stream-render telemetry (`scheduled/committed/discarded/backpressure`) and live-render signposts for profile-driven tuning in Instruments/logs.

### Tests

- Added deterministic coverage to ensure `clearConversation()` blocks stale in-flight streamed Markdown renders from reappearing in the UI state.
- Added stress coverage for repeated `clearConversation()` + resend cycles and burst snapshot coalescing under stream backpressure.

## [0.4.15] - 2026-02-11

### Improved

- AI Coach: streaming Markdown rendering now uses an incremental parser + cached final `AttributedString` to keep scrolling smooth while the AI streams responses.
- AI Coach: hardened Markdown defaults (raw HTML disabled) and link opening policy (only `http/https`).
- AI Coach: added a guardrail for very large responses (live rendering falls back to plain text; final message still renders Markdown once).
- AI Coach: hardened streaming lifecycle with response-generation invalidation and explicit cancellation of pending live/final render tasks to prevent stale assistant messages.
- AI Coach: session creation was made protocol-driven (`CoachSessionProtocol`) to enable deterministic streaming tests without changing production behavior.
- AI Coach: empty stream completions now map to a localized invalid-response fallback instead of appending a blank assistant bubble.
- AI Coach: recoverable terminal stream failures now preserve already-generated assistant content and surface the error as banner state, matching modern chat UX expectations.
- AI Coach: stream bridge now uses newest-value buffering to avoid response snapshot backlog under bursty generation.
- AI Coach: partial assistant responses now carry explicit terminal-error metadata and display an inline warning under the message bubble for clearer interruption UX.
- AI Coach: global error banner is now suppressed when the latest assistant bubble already shows the same terminal interruption inline, reducing duplicate error UI noise.
- AI Coach: inline partial-response warnings are now specific and actionable by failure type (generation interruption vs conversation/token limit), instead of reusing generic error copy.
- AI Coach: inline partial-response warnings are now fully localized for `pt-BR` and `en` in the string catalog.
- AI Coach: `clearConversation()` now cancels any in-flight generation task immediately and resets streaming state, preventing latent/stale work from lingering in the background.

### Tests

- Added unit tests for the AI Markdown pipeline (parse options + incremental equivalence) and link policy.
- Reduced UI test flakiness in tab navigation by adding retries and coordinate-tap fallback when elements exist but are not hittable yet.
- Added deterministic `CoachService` streaming lifecycle tests covering clear-during-stream, duplicate chunks, large-response guardrails, terminal errors, and stale error suppression.
- Added deterministic coverage for empty-stream completion fallback in `CoachService`.
- Added deterministic coverage for preserving partial streamed content when a recoverable terminal generation error occurs.
- Added deterministic coverage for token-limit terminal failures preserving partial assistant content and message-level interruption metadata.
- Added deterministic coverage for AI Coach error-presentation policy (inline terminal warning vs global banner dedup).
- Added deterministic coverage for partial-response inline warning copy per error class in `AIServiceError`.
- Added deterministic coverage for explicit in-flight cancellation on `clearConversation()` and for safe immediate re-send after clear without stale-response leakage.
- Added localization coverage ensuring partial-response interruption notices resolve with explicit `pt-BR` translations.

### Security

- AI Markdown links now reject loopback/local hosts (`localhost`, `127.0.0.1`, `::1`, and `*.local`) in addition to scheme/host/credential checks.
- AI Markdown links now also reject private/link-local literal IP targets (RFC1918 IPv4, `169.254.0.0/16`, `fc00::/7`, and `fe80::/10`), reducing accidental local-network navigation from model output.
- AI Markdown links now reject additional non-public literal targets (CGNAT `100.64.0.0/10`, benchmarking `198.18.0.0/15`, IPv4 multicast/reserved ranges, IPv6 multicast `ff00::/8`, IPv6 documentation `2001:db8::/32`, and mapped non-public IPv4 literals).
- AI Markdown links now reject parser-dependent numeric host obfuscation forms (for example integer/short/hex/octal-like hosts such as `2130706433`, `127.1`, and `0x7f000001`) to reduce loopback bypass risk.

## [0.4.14] - 2026-02-10

### Changed

- Version bump for release packaging.

### Added

- `asc`-based TestFlight publishing script to test In-App Purchases on real devices: `Scripts/test-payments-device.sh`.

## [0.4.13] - 2026-02-10

### Fixed

- Step/distance/floors totals now rely on HealthKit's built-in aggregation (`HKStatisticsQuery` / daily `HKStatisticsCollectionQuery`) instead of a custom "pick one source per time bucket" heuristic. This aligns app totals with Health's own deduplication and user-configured source priority, reducing surprising History/Dashboard numbers on multi-device setups (iPhone + Watch + third-party).

### Debug

- Updated HealthKit debug screen copy to clarify that per-source totals are for diagnosis only and may exceed the aggregated total due to overlapping samples.

## [0.4.12] - 2026-02-10

### Changed

- Version bump for release packaging.

## [0.4.11] - 2026-02-10

### Improved

- Health Access help is now fully localized (pt-BR/en) and includes clearer guidance on Health “Data Sources & Access” ordering.
- Simulator E2E became more resilient to rare Accessibility (AX) initialization flakes by waiting for simulator boot readiness and avoiding blind xcodebuild retries.

## [0.4.10] - 2026-02-10

### Fixed

- Restored required entitlements for HealthKit + App Groups (widgets), and added an XcodeGen `postGenCommand` to keep entitlements correct after `xcodegen generate`. This fixes missing HealthKit data on real devices and widget data sharing regressions after regenerating the project.

### Improved

- Health Access help now includes guidance on Health app “Data Sources & Access” ordering, since source priority can change which step totals are shown as primary.

## [0.4.9] - 2026-02-10

### Fixed

- HealthKit totals are now merged across sources using time buckets (5 to 60 min depending on range) instead of picking a single source for the whole day. This prevents undercounting when users switch devices during the day, while still avoiding obvious double counting from overlapping sources.
- HealthKit source selection no longer sums multiple Apple sources (e.g., Watch + iPhone) within the same bucket, reducing inflated Apple totals in mixed-source setups.

### Debug

- HealthKit debug screen now shows the app's computed total (bucket-merged) alongside per-source raw totals for easier diagnosis.

## [0.4.8] - 2026-02-10

### Fixed

- Health access help now supports requesting Health authorization directly from the in-app instructions sheet (when iOS still allows prompting), with clearer error surfacing.
- E2E/UI automation stability improved by removing an early `XCUIApplication.windows` snapshot query that can fail transiently on some simulator environments.

### Tests

- Expanded UI test coverage to validate that Health Access help opens from Settings and can be dismissed reliably.

## [0.4.7] - 2026-02-10

### Fixed

- HealthKit per-source selection is now more robust: when Apple sources are present but significantly lower than a third-party source, the app will prefer the strongest non-Apple source to avoid undercounting for users whose primary step data comes from third-party devices.
- Health access troubleshooting no longer points users to generic app Settings only; it now includes in-app instructions for enabling Health access in the Health app (and the Settings > Health alternative path).

## [0.4.6] - 2026-02-10

### Fixed

- HealthKit step totals now fall back to non-Apple sources when Apple sources exist but sum to zero, avoiding empty history for users whose step data comes from third-party providers.

## [0.4.5] - 2026-02-10

### Fixed

- HealthKit read access is now handled using the request-status API (instead of inferring from share/write authorization), avoiding false "denied" states.
- Health permission prompts now request only the write types the app actually writes (workouts), improving the chance users grant the needed read access for steps/history.
- History now shows a clearer troubleshooting state when Motion has steps but Health history is empty, guiding users to Settings.
- Widgets are now embedded into the iOS app bundle correctly, ensuring the widget extension is installable and discoverable.

## [0.4.4] - 2026-02-10

### Fixed

- HealthKit data no longer fails silently: Dashboard/History now surface a clear permission state when Health access is missing.
- Step tracking falls back to Motion for steps mode when Health access is unavailable or denied, preventing misleading zero values.

### Improved

- Onboarding permissions screen now requests Motion & Health access and shows current permission status.
- Widgets now reload timelines when shared step data changes (throttled to reduce battery impact).
- watchOS sync is faster and more reliable via `updateApplicationContext` and reachable messaging (with throttled `transferUserInfo` fallback).

## [0.4.3] - 2026-02-10

### Improved

- Improved end-to-end QA reliability with more stable screen identifiers and deterministic UI test configuration.
- CI now publishes an E2E summary and produces richer artifacts for faster triage.

### Tests

- Expanded UI test coverage across primary screens, including Badges and Training Plans navigation.

## [0.4.2] - 2026-02-09

### Fixed

- Tip jar purchases now finish reliably even if the app is interrupted, by processing unfinished StoreKit transactions before handling live updates.
- Tip jar no longer shows a "thank you" state unexpectedly when opening the About screen; completion is only surfaced for in-flight purchases.

### Improved

- Tip jar purchase flow now handles restricted payment environments with a clearer error message.

## [0.4.1] - 2026-02-06

### Fixed

- Tip jar support section no longer shows a price placeholder when the product is unavailable.
- StoreKit Configuration now resolves correctly when launched from Xcode — tip jar shows product and price instead of "Product not available."

## [0.4] - 2026-02-04

### Added

- Optional one-time tip jar in About (“Buy me a coffee”) using StoreKit.
- Onboarding skip action for faster setup.

### Improved

- Clarified AI coaching guardrails and surfaced safety disclaimers across AI surfaces.
- Standardized step formatting across dashboard, history, watch, and widgets.
- Refined AI Coach and tip-jar localization copy for en/pt-BR.
- Lightened the progress ring, goal status badges, and locked medal styling for calmer hierarchy.
- Aligned selection, warning, and success accents to design tokens for consistent UI states.
- Documented UI design references and token usage for contributor alignment.

## [0.3] - 2026-02-03

### Fixed

- HealthKit totals now merge overlapping Apple Watch and iPhone samples to prevent double counting while still including non-overlapping device data.

### Observability

- Added structured logs when multi-source HealthKit merges remove overlaps in daily and cumulative totals.

### Tests

- Added HealthKitSourcePolicy priority coverage plus merge tests for overlapping and cross-midnight samples.

## [0.2] - 2026-02-03

### Fixed

- Hardened step merging to consistently prefer HealthKit totals and avoid Apple Watch double counting in live updates.
- Stabilized MotionService delivery tests to remove flaky concurrency timing.
- HealthKit daily summaries now use collection queries and sync respects activity settings (wheelchair/manual distance) to avoid mismatched counts.

### Tests

- Added StepTrackingService merge tests for HealthKit vs pedometer scenarios.
- Extended sync coverage for activity settings and daily summaries.
- Full unit suite now passes deterministically.

## [0.1] - 2026-01-29

Initial public release.

### Features

- **Step Tracking** — HealthKit integration with real-time pedometer and Apple Watch merging
- **AI Insights** — On-device AI analysis using Apple Foundation Models (no cloud, no data leaves device)
- **AI Coach** — Personalized coaching with structured responses via FoundationModelsService
- **AI Training Plans** — AI-generated walking programs adapted to fitness level
- **Workouts** — Active workout sessions with Live Activities and HealthKit recording
- **Badges & Achievements** — Unlockable badges with streak tracking
- **watchOS Companion** — Bidirectional sync via WatchConnectivity
- **Widgets** — Step count, progress ring, and weekly chart widgets (Lock Screen + Home Screen)
- **Accessibility** — Wheelchair push tracking mode, VoiceOver, Dynamic Type
- **Localization** — English and Portuguese Brazil (pt-BR)
- **Design System** — iOS 26 Liquid Glass support with unified design tokens and haptics

### Technical

- Swift 6.2 with strict concurrency (`complete` mode, warnings-as-errors)
- SwiftUI + SwiftData with App Group sharing across iOS, watchOS, and widgets
- Protocol-first architecture with `@MainActor @Observable` services
- XcodeGen for project generation
- Swift Testing framework for unit tests
- Background task scheduling for periodic sync
- DataConfidence pattern to prevent AI hallucination on unreliable data
