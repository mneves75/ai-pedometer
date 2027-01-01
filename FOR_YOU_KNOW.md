# Engineering lessons

The project contract is [AGENTS.md](AGENTS.md). This file records behavior and
failure modes that are easy to miss when reading individual files. Current
verification results belong in [MEMORY.md](MEMORY.md) and the daily journal.

## Refresh and delivery ownership

A Boolean cannot distinguish an uninterrupted HealthKit read from one spanning off → on. Retire the generation in the toggle setter before asynchronous work. Check it at publication, including fallback and failure paths. Use the same rule when permission or AI availability can change during reminder recovery.

WatchConnectivity keeps incoming and outgoing application contexts separately. Only the incoming Watch capability allows compact phone snapshots. Retain the legacy path when no capability has arrived. Test the framed bytes and reverse message separately from raw payload sizes.

## Ownership and navigation

`AIPedometerApp` creates and injects the services. `AppStartupCoordinator` owns
one-time startup; `AppLifecycleCoordinator` owns foreground refresh. Keep that
policy out of feature views.

`RootView` selects onboarding or the main app. `MainTabView` uses `TabView` on
iPhone and `NavigationSplitView` on iPad. Passing one layout does not verify the
other. [APP_FLOW.md](APP_FLOW.md) maps the product flows.

`NavigationSplitView` keeps the screens pushed in its detail column. A new `.id` on the
`NavigationStack` there does not remove them, with or without a bound path (iPadOS 26.2 and
27.2). The `.id` must be on the split view. Clearing a path of value links also works, but the
next root keeps the previous one's title style. 1.0.1 shipped the first form with its visual
check pending, and the bug lived until 1.2.0 because CI ran only on iPhone. Do not record a
navigation fix as done before seeing it on the layout it is for.

SwiftUI can omit a `Label` identifier from the concrete tab-bar button. The UI
driver may select the five stable iPhone tabs by ordinal, but must then assert
the destination's accessibility marker. A tap alone does not prove navigation.
Markers must be visually empty: `opacity(0.01)` still renders text. Preserve
the clear 1×1 `uiTestMarker` and its primary-tabs regression.

## Async state and persistence

`StepTrackingService` combines activity sources, updates current metrics and
shared snapshots, and triggers weekly summaries and badges. Weekly-summary and
streak calculations use latest-request-wins generations so older results cannot
overwrite newer state.

`refreshTodayData()` is serialized separately, by a chained `Task` (`refreshChain`).
It is `@MainActor` but `async`, and about five callers can fire it concurrently;
`@MainActor` serializes only synchronous regions, so without the chain a stale-low
HealthKit read overwrites a newer `todaySteps` and clamps the `seedLiveBaseline`
Apple Watch offset to 0. Keep it run-to-completion: a drop/coalesce guard trades
this bug for a different one. The regression is `refreshTodayDataSerializesConcurrentCalls`
in `AIPedometerTests/Services/StepTrackingServiceTests.swift`, which asserts a mock's
`maxConcurrentFetchSteps` stays at 1. Known-accepted gap: live CMPedometer ticks reach
`updateLiveData` outside the chain, so a tick inside an `await` can interleave. It is
low severity and self-healing, and chaining live updates was rejected because it breaks
the synchronous live-update contract that several tests assert. Read
`implementation-notes.html#finding-085-live-interleave` before "fixing" it.

`StreakCalculator` reads history through the `StepHistoryProviding` seam on the
`StepDataAggregator` actor. `fetchDailySteps(from:to:)` issues one bucketed
`HKStatisticsCollectionQuery` keyed by start-of-day and the streak loop iterates that
in memory, instead of up to 400 serial per-day queries. Inside the actor, bind
`calendar` to a local `let` before `enumerateStatistics`, or Swift 6 reports a
sending-risk data race.

The app computes every number, trend and target. The on-device model may only replace one sentence of advice, the
words of a plan or a reminder, so when it is missing, slow or wrong the app's own sentence stays. `InsightService`
keys `SingleFlightCache` by the prompt, and the prompt names no activity mode: ask `canWrite(for:)` before the
cache, or someone who switched to wheelchair pushes sees the walking idea from before.

Badge celebrations are plain rules and need no model.

> **Superseded in `1.1.2`**: `HealthKitSyncService.fetchEarnedBadgeCount()` was removed along with the dead AI context snapshot builder. `BadgeService.deduplicateBadges` remains the single deduplication contract if a future caller counts earned badges.

`WorkoutSessionController` snapshots mutable fields and commits transitions only
after SwiftData saves succeed. Failed start, resume, finish or discard operations
remain retryable. Terminal finish/discard calls are single-flight across awaits.

Completed workouts persist before HealthKit export. Schema V2 stores export state,
a stable external UUID and privacy-safe failure metadata. Startup, foreground,
pull-to-refresh and background reconciliation retry bounded pending batches even
inside the six-hour daily-sync throttle. An empty pending queue must not request
HealthKit authorization. The adapter resolves `HKMetadataKeyExternalUUID` before
export so a crash after HealthKit commits cannot create a duplicate. Preserve the
V1→V2 migration and idempotency tests when changing this path.

Historical activity uses `GoalService.goal(forDayContaining:)` for each summary date: the
latest-starting goal active at any moment of that day, so a goal changed at 14:00 judges the whole day,
matching the dashboard. It is overlap-based, not an end-of-day instant, because stores written before
`setGoal` shared one `now` can hold a gap at the boundary. `goal(for:)` keeps exact-instant semantics.
The current goal is only a fallback when no historical goal exists.

`ReminderService.reconcile()` is the only code that talks to iOS about reminders. It compares the saved
preferences with the notifications iOS is holding and fixes the difference, one run at a time, so launch,
Settings and the background refresh can all call it without knowing about each other. The code before it
answered each change with its own schedule or cancel call, and one of those calls waited for the notification
daemon on the main thread: Settings froze for minutes.

## Health and AI boundaries

`AppLogger` redacts every metadata value; only the event name (a `StaticString`) and the `code` field
are public in a device syslog, which `idevicesyslog -p AIPedometer` over USB shows without reinstalling.
An empty Tip Jar price ("Loading price…", then "Product unavailable") on a build installed outside Xcode
means StoreKit returned no product: check the Paid Apps Agreement, banking and tax, then the product's
price and localizations, before touching code (Apple TN3186). A ⌘R run serves products from
`StoreKit/TipJar.storekit`, never from App Store Connect.

The app had a RevenueCat Premium subscription through 1.0.7; from 1.0.8 it is a one-time paid download with every
feature included (2026-09-23). Every AI surface is gated only by Apple Intelligence availability. The
lessons that came from the subscription (tri-state access, suspended smart reminders, Ask to Buy markers)
are in Git history and `memory/2026-09-2x.md`; they no longer apply to the source.

The on-device model decides on its own whether to call a tool, and in the AI Coach it almost never did:
it asked the user for the tool's `days` argument, then said it could not access HealthKit (owner report,
2026-09-24; 0 tool calls in 16 replayed turns). `CoachService` therefore sends the Apple Health data with
the first turn of a session (refreshed after 30 minutes, a new day, a rebuilt session, or a message that
names Apple Health, which is when the model most often still claimed it had no access), and the tools
stay for longer periods. Two rules came out of measuring it with the real model
(`Scripts/coach-grounding-eval.swift`): anything the model can
quote back, headings included, must be localized, or English leaks into pt-BR answers; and the app states
totals and averages, because the model miscalculates them. Measure prompt changes with that eval, not by
reading one reply. Also note: the Tip Jar loads outside ⌘R only from App Store Connect (IAP `6816210322`,
created 2026-09-25). After any edit to it, the sandbox that TestFlight uses can take up to an hour to return
the product (TN3186), and a simulator run is no evidence either way: Apple documents sandbox purchases on
devices. "Product not available" in TestFlight right after an edit is that delay, not a code bug; check the
Paid Apps Agreement, banking and tax next.

A notification permission read never writes a reminder preference. `.notDetermined` (a fresh install or a
restore to a new device) and `.denied` both leave the saved choice as is; Settings explains why nothing is
delivered and offers Allow Notifications or Open Settings. Pending requests survive a denial and deliver
again once the user allows notifications.

Only the iOS app owns HealthKit. Widgets read `SharedStepData` from app-group
UserDefaults; the watch receives snapshots through WatchConnectivity and has
neither HealthKit nor app-group entitlements. The fallback service supports denied
permissions and unavailable HealthKit; deterministic demo data belongs to explicit
test/demo flows.

A callback from a C or Objective-C framework whose block is not `@Sendable`, invoked from a
`@MainActor` or actor context and called by the framework on a background queue, traps at
runtime. Extract a `nonisolated static func makeXCallback(continuation:) -> @Sendable (…) -> Void`
so the closure is formally nonisolated; `MotionService.makeQueryCallback` and
`makePedometerCallback` are the reference, mirrored in `HealthKitService` and `WatchSyncService`.
Check the SDK header for `@Sendable` on the specific handler parameter — that annotation is the
dividing line, and it is why the HealthKit paths never crashed while CoreMotion did.

`FoundationModelsService` checks device availability and owns text/structured
generation. Feature services own insights, coaching, plans and smart notifications.
Health context and AI inference stay on-device. Heart rate is the latest current-day
sample for display; it is not a training-zone or medical recommendation.

Expedition Mode checks persisted preferences in its controller before changing live-metric cadence.
Keep that check.

GPX imports currently provide a local summary and MapKit preview. They do not
implement live navigation, offline maps or watch maps. `GPXRouteImporter` owns
security-scoped access, the bounded read, parsing handoff and storage. It reads at
most `maxFileSizeBytes + 1` through a `FileHandle` and rejects the file when the read
exceeds the cap; a `stat` preflight is deliberately not used, because reported size is
not a bound on what the handle yields. `GPXRouteParser` validates XML and builds the
summary; `ImportedRouteStorage` retains only the last summary. Keep file ingest out of
`WorkoutsView`.

`WorkoutSuggestion` owns the workout offered today: intent, reason, target and minutes, from the
active plan's `currentWeekTarget` or from recent days. Views only show it.

With `@Observable`, `didSet` runs for assignments in `init` when the property has a default value. A
`didSet` that persists state therefore also runs when `init` restores that state. It restarted the Tip
Jar's 24-hour wait on every launch until 1.2.0.

HealthKit statistics include samples from every app the user lets write that type, so a sum is
lower-trust input: it can be non-finite or beyond `Int`, where `Int(_: Double)` traps (reproduced
with an injected 1e19 on 2026-09-23). Convert counts and heart rate through `HealthCount.clamped`.

`AICoachView` replaces the environment's `openURL` for its whole subtree with the model-link policy,
which discards anything that is not https. A system URL opened through `@Environment(\.openURL)` in a
view shown there (the Apple Intelligence Settings button was one) silently does nothing; open system
URLs with `UIApplication.shared.open`. Sheets presented from that subtree inherit the override.

## Shared storage and performance

App-group snapshot writes coalesce the latest value for at most five seconds.
Goal/streak/week changes, day rollover, 100-step milestones and backgrounding flush
immediately. Encoding, persistence, widget reload and watch transport have Points
of Interest signposts without step totals or identifiers.

Fresh SwiftData stores live in private Application Support. Upgrades with an existing
app-group store continue opening it in place to preserve history. Widgets never open
SwiftData. Moving legacy SQLite/WAL files requires an interruption-tested migration;
the fresh-store policy does not prove isolation for all existing installations.

For streaming text, Swift semantic prefix equality is not byte-prefix equality.
`K` and `K` exposed a corruption bug when a semantic match reused a UTF-8 offset.
Use the production accumulator's exact byte-prefix invariant and Unicode regressions.
The synthetic parser benchmark does not measure SwiftUI rendering, model inference
or battery usage.

## Regional formatting

iOS keeps Settings > Measurement System and Number Format as preferences outside the locale
identifier: a US-region phone set to Metric reports `en_US` with a metric `measurementSystem`.
`MeasurementFormatter`'s natural scale ignores that preference (yards and miles), `FormatStyle`
(`.formatted()`) honors it but ignores Number Format, and `%lld` in `Localization.format` never
groups digits. Route user-visible distances through `Formatters.distanceString`/`elevationString`/
`stepLengthString` (`UnitLength(forLocale:usage:)` picks the unit, `MeasurementFormatter` in the
provided unit formats the number) and counts through `Formatters.stepCountString`/`formattedSteps`.

A unit test with `Locale(identifier:)` cannot reproduce a preference-only state, and a legacy
formatter applies the device's Number Format override to an injected locale whose identifier matches
the current one. The device state is pinned in UI tests with Apple's test-only argument-domain keys
(`-AppleLocale en_US -AppleMetricUnits <true/> -AppleMeasurementUnits Centimeters
-AppleICUNumberSymbols {…}`); see `launchWithUSRegionMetricAndCommaDecimals`. 1.0.2 shipped a
formatter "fix" proven only with explicit locales, and it changed nothing on the affected phone.

`Localization.format` (`String(format:)`) never applies a catalog plural variation: it gets the
`other` form, so "%lld days" reads "1 days". Put the count through an interpolated `L10n.localized`
(`Localization.streakDays`) and pass the resulting string as `%@`. The widget kept the old pattern
until 1.0.6 even though the formatter's comment warned about it.

## Verification and release lessons

- A test that looks redundant can be the only guard of its behavior, and a title does not show which.
  The 2026-12-31 prune first judged tests by title and found nothing to remove. Read by body, 27 could
  go, and `shouldUseFakeDataReturnsFalseByDefault`, which looked just as trivial, was the only test to
  fail with demo data on by default. Before removing a duplicate, plant the regression and see the
  other test fail. Plants read from an environment variable (`TEST_RUNNER_<NAME>`) need only one build
  ([journal](memory/2026-12-31.md)).
- XcodeGen snapshots version/build fields. Change `project.yml` before generation,
  then inspect compiled and archived values. Entitlements are restored by the
  postGen hook; manual generated-file edits disappear.
- The app uses a manual `AIPedometer/Resources/Info.plist`. `INFOPLIST_KEY_*` settings
  alone may not reach the bundle. Test the source plist and inspect the built one.
  The manual plists also never declared `CFBundlePackageType`: every local build, test,
  archive and export succeeded without it, and only App Store Connect processing rejected
  1.0.5 (61) with ITMS-90183. No build had reached TestFlight before that fix, so an
  upload is the first gate that sees some keys; `validate-release-artifact.py` now checks it.
- A `Copy failed` from `xcodebuild -exportArchive` on this host is Homebrew rsync on `PATH`,
  not signing: export under `env PATH=/usr/bin:/bin:/usr/sbin:/sbin` (build guide, "Release
  archive and TestFlight upload"). A `VALID` build still waits on export compliance before
  internal testers can install it; `ITSAppUsesNonExemptEncryption` answers that from 1.0.5 on.
- Zero tests, skipped tests and inconsistent xcresult counts do not prove completion.
  `xcodebuild test` refuses an existing `-resultBundlePath` (exit 64, `Existing file at
  -resultBundlePath`) without running a test, and a summary of that path then reports the
  previous candidate's results as if fresh. On 2026-10-31 a gate script reused its bundle
  names and printed green counts from runs hours older than the candidate. Give every run a
  new bundle path and read the test step's exit code before its summary. A negative gate needs a violation inside its actual path/selector scope and a
  clean control. Empty redaction output is not a useful test.
- Identifier-scanner exemptions must name existing self/fixture paths. Obsolete
  allowlist entries can silently exempt new files from the privacy gate.
- On this shared host, inspect destination ownership, available storage and actual
  service state. Argent reported a boot error in September 2026 while a later
  inventory showed the requested simulator booted. Reconcile state before retrying.
- Keep project version, compiled version, archive, IPA, uploaded build, TestFlight
  availability and App Store availability separate. Release authentication
  must exist before building the final artifact.
- AGENTS.md owns agent instructions; CLAUDE.md imports it. A copied global skill
  catalog hid project rules and made triggers stale. Keep references conditional
  and validate the portable contract on a clean clone.
- After any push, check the hosted run before calling a cycle verified. Local green
  is not CI green; a red workflow went unnoticed for a week.
- Never wholesale-rewrite a tool-owned file. Reserializing `Localizable.xcstrings`
  through a generic JSON writer reformatted every line and lost Xcode's own key
  collation. Preserve original order and formatting, then confirm the diff is
  purely additive.
- `#expect(!localized.isEmpty)` is satisfied by the returned key itself, so a set of
  localization assertions written that way cannot fail. Two suites had encoded the
  missing translations as expected behavior and only failed once the strings were
  actually translated. Assert the resolved value, not mere non-emptiness.
  For English-source keys `localized != key` is *not* a valid fix, because the catalog key
  legitimately is the English string; assert catalog membership instead (1.0.1 did this for
  the key lists in `LocalizationTests`, with a negative control). The literal-scan test in
  `StringCatalogCompletenessTests` skips interpolated literals (`"\(count) days"`), whose
  keys depend on argument types; pluralized keys are asserted with literal values in `PluralTests`.
- A test must not assert a result against the same constant that produced it. While adding
  the GPX route-name bound, the first version of the regression asserted
  `route.name.count <= GPXRouteParser.maxRouteNameCharacters` — which passes for *any* value
  of that constant, including the 1,000,000 it was meant to prevent. Neutralising the bound
  to see red caught it; the assertion now uses a literal. Run the red half of every negative
  test, especially in a change whose purpose is deleting tests that cannot fail.
- Swift evaluates default-argument expressions at the *call site*, before the callee body, so
  an early `guard` in the callee does not prevent them from running. `LaunchConfiguration`
  read `ProcessInfo.processInfo.environment` — which rebuilds a dictionary on each access,
  measured 23.7 µs for 87 variables — on every call from SwiftUI modifier bodies, despite a
  `guard allowsOverrides else { return false }` that is a compile-time `false` in Release.
  Snapshot expensive defaults in a `static let`.
- A gate that tests fixtures cannot detect that the host is broken. `Scripts/tests/xcode-toolchain.sh`
  passed while the selector it tests failed on every real invocation, because no Xcode 26 was
  installed. Fixture tests pin logic; `Scripts/preflight.sh` pins the host. Keep both.
- Shell scripts must run under `/bin/bash`, which is **bash 3.2** on macOS and on GitHub's macOS
  runners. A dev machine with a homebrew bash 5 will happily run `mapfile`, `readarray`,
  `declare -A` or `${x^^}` and then fail in CI with `command not found`. This shipped once:
  `Scripts/verify-swift-build-settings.sh` used `mapfile` and turned CI red on its first run.
  New script tests should invoke the script under `/bin/bash` explicitly, for both the passing
  and the violating case, rather than trusting the ambient shell.
- Configuration that no gate executes drifts to fiction, and reviewing it by eye does not help.
  Sixteen fabricated `SWIFT_UPCOMING_FEATURE_*` names and a `DEVELOPER_DIR` pin to an Xcode that
  was not installed both survived months of audits, because reading them proves nothing — Xcode
  ignores an unknown build setting silently, and the pin resolved to whatever was there. The
  durable fix is an executable check (`Scripts/verify-swift-build-settings.sh`,
  `Scripts/preflight.sh`), not a better-worded instruction. Published analysis of agent
  instruction files puts prose compliance around 25–40% against roughly 95% for an enforced gate;
  prefer converting a lesson here into a gate whenever the lesson is mechanically checkable.
- A capability that fails closed without a log looks like a user setting. `NSSupportsLiveActivities`
  was missing from `Info.plist` for the app's whole life, so `areActivitiesEnabled` was false and no
  workout ever showed a Live Activity; nine audits read `LiveActivityManager` and none noticed. Keys that
  gate a whole feature get a source-plist test (`PrivacyManifestPresenceTests`).
- Foundation Models error types depend on the SDK: 26 throws `LanguageModelSession.GenerationError`,
  27 adds `LanguageModelError`, `SystemLanguageModel.Error`, `LanguageModelSession.Error` and
  `GeneratedContent.ParsingError`. Map both in `AIServiceError.fromFoundationModels`, and wrap 27-only
  types in `#if compiler(>=6.3)` as well as `#available`: CI builds with Xcode 26.3, where the types do
  not exist and `#available` alone does not compile.
- When the lead delegates to parallel subagents, a shared account session limit can stop all of them at
  once mid-change. Workers that write the failing test first leave a tree that still builds and whose red
  tests describe the unfinished work; that is what made the 1.0.1 pass recoverable.
- A `#Preview` body is type-checked in Release. A preview that calls a `#if DEBUG` helper compiles in every
  Debug gate (CI, tests, device installs) and breaks only the archive. Keep preview helpers and the
  previews that call them under the same condition, and compile the Release configuration before a delivery.
- `Localization.format("%lld days", …)` never pluralizes: `String(format:)` receives the key's `other` form.
  Pluralized keys must be rendered through `L10n.localized("\(count) days")` (see `Localization.streakDays`).
- When the value shown depends on a mode as well as a count (steps vs wheelchair pushes), every throttle keyed on
  count and time must also release on a mode change, or the relabel waits for the next step delta.
- `.accessibilityLabel`/`.accessibilityValue` on a container of shapes and hidden text reach no element, so
  VoiceOver skips them silently; give the container `.accessibilityElement(children: .ignore)`. The XCUITest
  failure attachment "App UI hierarchy" shows what is really exposed when `describe` returns an empty tree.
- A UI assertion that fails on `waitForExistence` with no message proves the query, not the behavior: read
  which line failed before counting a run as the red half of a reproducer.
- When a structural argument and an experiment disagree, the experiment wins. Bisect
  before defending a hypothesis, and scope any find/replace to the specific call.

- Xcode 27 accessibility audits of production-glass screens scrolled with `swipeUp()` (momentum) or a long
  drag flag opaque black text across the board and report "inaccessible text" with no element; the same
  nodes pass at rest. Scroll with a short press-drag that holds before lifting
  (`scrollWithoutMomentum`), then audit. Content entirely behind the tab bar is not judged for contrast
  (`isHiddenBehind`, which keeps the tab bar's own buttons audited); it is audited after the scroll.
  Exemptions stay keyed by identifier and backed by an inspected screenshot, never by label.

## Settled non-findings (do not re-audit)

- *(Updated 2026-12-07:)* Watch payloads still communicate solely between owner-paired companion devices over `WCSession`, and `SharedStepData` / `WatchPayload` keep identical JSON `CodingKeys` for wire compatibility; `WatchPayload.init(from:)` now applies the same `SharedStepData.clampDecodedCount` / `clampDecodedProgress` / 7-day cap and a 64 KiB payload size check as defense-in-depth against malformed payloads.
- *(Updated 2026-12-07:)* `SECURITY.md` now includes the `SEC-21` incident response & credential revocation runbook; `TipJarStore.handleAppBecameActive()` remains intentionally preserved as the StoreKit settlement regression seam (`foregroundingKeepsPendingPurchaseBlocked`), and SwiftData `SchemaV1`/`SchemaV2` (`AIContextSnapshot`, `AuditEvent`) remain untouched for store migration compatibility.
- *(Updated 2026-12-07:)* `GPXRouteParser` still relies cleanly on `XMLParser.shouldResolveExternalEntities = false` + `maxElementDepth = 32` + explicit DTD/entity rejection delegate callbacks throwing `.invalidDocument`.

- `ActiveWorkoutView` labels its count "Steps" in every activity mode on purpose: workout metrics come
  from `CMPedometer` via `WorkoutLiveMetricsSource`, which counts steps even for wheelchair users.
- Sibling `.glassCard()` surfaces are not wrapped in `GlassEffectContainer`: shapes inside the container's
  spacing blend into one, which would merge separate cards, and no measured rendering cost justifies it.
- `ProgressClamp.percent` intentionally has no high-side clamp. It guards `isFinite`
  and clamps low to zero; the watch's 32-bit `Int` would only trap above roughly
  21 million times the goal, which real step data cannot reach.
- `Shared/` and `AIPedometerWatch/` were swept for the 32-bit overflow class. The only
  large constant was the wrapping-`UInt32` hash already fixed in 0.90. Shared code still
  compiles for `arm64_32`, so new hashing there needs explicit wrapping arithmetic.
- GPX internal-entity amplification ("billion laughs") is rejected by Darwin's XML parser itself
  (error 111 within a millisecond, text and attributes); `rejectsBillionLaughs` pins it.
- Watch and App Group payloads are written only by this app's own targets (companion pairing, App Group
  entitlement), so post-decode size bounds were declined as validation without an attacker. The SwiftData
  store keeps the default protection class because background step and HealthKit writes run while locked.
- AI coach input and output need no extra length caps: the on-device model's context window bounds both,
  and oversized input maps to `exceededContextWindowSize`.
- Fresh SwiftData stores in private Application Support are the mitigation for the store
  boundary. Existing app-group stores stay in place to avoid upgrade data loss, and
  SwiftData has no public relocation API — do not implement a raw SQLite/WAL move.
- Security audit run-1 (2026-09-23, source ref `499e615`, standard profile, 15 units; the report stays
  outside the repository): no confirmed vulnerability. Declined there as
  hardening, not findings: excluding the SwiftData store from backups (users would lose history on
  restore), pinning `resolvedActiveEntitlement` to one id (the alias fallback is the tested dashboard
  naming contract), and digest-binding the IPA to the archive (only the maintainer's host promotes).
- *(Superseded in `1.2.1` by `ReplacingAlertQueue<Item>`)* `AboutView` and `ActiveWorkoutView` previously kept legacy `alert(item:)` because `alert(_:isPresented:presenting:)` drops replacement items arriving while an alert is visible. Both views now enqueue items in `ReplacingAlertQueue` and advance on dismissal after `Task.yield()` so newer items present sequentially without dropping or looping same-ID items (`ReplacingAlertQueueTests`).
- Declined in the 2026-10-31 SDK review, with reasons: the `HKWorkoutBuilder`/`HKSampleQuery`
  callback-to-async rewrite (the real export path runs only on a device; tests use injected executors),
  UIKit haptic generators → `sensoryFeedback` (27 imperative call sites tied to async outcomes), fixed SF
  Symbol hero sizes and widget `.caption2` (a visual change that needs Dynamic Type screenshot review), and
  splitting views into one type per file (churn without a defect).
- On the iOS 26.5 simulator runtime, `testDashboardAndWorkoutRecoveryPassAccessibilityAudit` reports
  contrast on "Planos de Treino IA" just above the glass tab bar although the element's own pixels measure
  18.5:1; master fails identically (2026-10-31 journal). Before blaming a change for an audit failure,
  build master in a task worktree and run the same test on the same simulator as a control.
- `xcodebuild` cannot use the iPhone Duo simulator's special runtime (`iOS-27-2-iPhone19-4`, build
  `24B91016s`): it fails with `invalidDigitCount` and "runtime is not available". Test on a regular
  iPhone created on the standard iOS 27.2 runtime.
