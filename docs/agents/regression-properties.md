# Regression properties

The baseline at `ad83248` contains 233 commits, 58 conventional fix subjects and 184 top-level bullets under “Fixed” across 47 releases. These overlap. Some bullets describe several changes, release chores or code that no longer ships. The table groups every conventional fix by the behavior it protects and includes related changelog families. A row records where to look, not a claim that each line of a historical diff has a generated test.

Recreate the inventory from the same revision, even after the changelog grows.

```sh
git log ad83248 --format='%h %s' | grep -E '^[0-9a-f]+ fix(\(.*\))?:'
git show ad83248:CHANGELOG.md | awk '/^## /{v=$2; f=0} /^### /{f=($2=="Fixed")} f && /^- /{print v,$0}'
```

## Generated and table-driven checks

Run the [unit gate](testing.md#full-local-gate), including [PropertyTests](../../AIPedometerTests/PropertyTests). Inspect the result bundle for a nonzero test count. Seeded generators repeat the same choices of inputs and operations. System-assigned UUIDs and persistence timestamps can differ. The checks depend on identity relationships and interval adjacency.

| Regression family | Fix commits | Invariant and check |
|---|---|---|
| Civil days, stale presentations and refresh ownership | `41ae1e2` `33bc935` `24fc879` `a00a02f` `487f993` `82410d0` | `SharedStepDataPropertyTests` checks Watch and widget slots by index over 23- and 25-hour days, clock rollback and short histories. `StepTrackingAndGoalPropertyTests` checks calendar ranges. `StateMachineRaceReproducerTests` separately suspends real refreshes across midnight and mode changes. |
| Watch fallback and stream ordering | `c76b8a5` `799fcb5` `34104d5` | `WatchPayloadPropertyTests` checks the transport decision for both modes, five times and four delivery outcomes. An independent log predicts 5,000 accept/reject decisions, including retired senders. Generated snapshots compare negotiated and legacy encodings, including the size budget. `WatchPayloadTests` covers metadata-only sends and outdated callbacks. |
| Route boundaries, extension isolation, Markdown and data bounds | `daa347a` `d51e29c` `f617b8b` `70d3cb4` | `GPXAndRoutePropertyTests` compares combined spans to the sum of individual routes, checks finite metrics, ignores extension points, and checks combining-mark Unicode scalar caps. `StreamingMarkdownAndLinkPropertyTests` compares streamed and final output. `AIChatMarkdownTests` compares the plain-prose fast path against `AttributedString(markdown:options:)`. `SharedStepDataPropertyTests` checks count limits. `SecurityHardeningTests` covers revision recovery. |
| Workout startup, terminal ownership, interrupted exports and saved metrics | `8a9c0f4` `ff09e12` `5630cd6` `7768e11` `4014fdb` | `WorkoutLifecyclePropertyTests` checks terminal transitions, single open sessions and elapsed time. `WorkoutSessionControllerTests`, `HealthKitSyncServiceTests` (including randomized serialized sync/toggle/export), and `ReplacingAlertQueueTests` exercise failed saves, late results, export retries, and queued alerts. |
| Goal changes, daily summaries, streaks and badge thresholds | `8f21fcb` `d5b4393` | `StepTrackingAndGoalPropertyTests` compares 600 requested edits with saved history, matching each end to the next start. `StreakCalculatorTests` covers empty history, per-day targets and wheelchair counts. `BadgeDefinitionsTests` checks awardable types and distances. `TrainingPlanRecordTests` checks terminal/deleted transition immutability and clamped `daysPerWeek`. |
| Regional units, spacing, localization and accessibility values | `e935362` `de05cc6` `6b5d852` `64beb85` | `regionalUnitsFollowEachRequest` alternates regions at the kilometer rounding boundary. `FormattersTests` compares cached `FastTemplate` output byte-for-byte against fresh `MeasurementFormatter` across 9 locales and 105 values. `PluralTests` and `StringCatalogCompletenessTests` cover number preferences, plural forms and missing translations. |
| Suspended reminders, permission changes and account migration | `725530e` `7d2511f` `1729a9e` `1c40fea` | `ReminderPropertyTests` runs 60 generated sequences of toggles, permission changes and AI states: what iOS will deliver always equals the saved preferences it is allowed to deliver, and only the user clears a preference. |
| Adaptive layout, onboarding, foreground recovery and cleanup | `d95a836` `bc0542b` `184b06c` `58483fb` | `NavigationPropertyTests` checks alternating layout selections. `AppLifecycleCoordinatorTests`, `AppStartupCoordinatorTests`, `BackgroundTaskServiceTests` and `PersistenceControllerTests` exercise recovery and cleanup with fixtures. |
| Coach grounding, retry budgets and model availability | `b0e871c` `302604a` `97f4453` | `CoachServiceTests` varies health questions and replay text and checks that exhausted context stays exhausted. `FoundationModelsServiceTests` checks that availability follows the system. `AdvicePropertyTests` checks that the app's own words and numbers stand when the model is missing, wrong or late, and that cached advice belongs to the current mode. Real model output still requires device evaluation. |
| Health aggregation, authorization, cancellation and automatic export | `2ad1212` `cd08a28` `ea726ae` `d860abc` `4913e23` | `HealthKitServiceErrorTests` covers quantity selection, clamping and calendar anchors. `HealthKitServiceTests` checks cancellation ordering. `HealthKitSyncServiceTests` varies sync state and operations. HealthKit owns source overlap resolution since 0.4.13. |

## Separate gates and gaps

| Family | Fix commits | Evidence still needed beyond generated tests |
|---|---|---|
| UI layout, VoiceOver, dismissal, launch ordering and audit exclusions | `24f52b0` `3c9648a` `d2f38c1` `c481ba3` `2bff42b` `f886981` `89a5257` | [UI tests](../../AIPedometerUITests/AIPedometerUITests.swift) include audits, filter controls, onboarding, badge dismissal and workouts. Inspect carousel indicators, scrolling and VoiceOver on affected OS versions and sizes. |
| Device callbacks and numeric width | `585d11b` `e85992e` | Exercise motion and Watch callbacks on hardware. Build the watch target for `arm64_32`. A 64-bit simulator cannot establish 32-bit arithmetic safety. |
| Configuration, CI, simulator retries and distribution | `363d2af` `08914ab` `5145374` `70592ee` `bff117d` | [Shell fixtures](../../Scripts/tests) exercise toolchains, retry classification, installer output, entitlements and screenshots. Hosted workflows, archive metadata, signing and App Store processing each need direct checks. |
| Listing, privacy and repository metadata | `698b4f2` `8b8419e` `cad089c` | `StoreListingTests` and `PrivacyManifestPresenceTests` cover local inputs. Review the published wording and funding links separately. |
| Removed subscription checks | `57bc8ec` | RevenueCat and premium access were retired. Keep the one-time purchase contract. For Tip Jar interruptions and stale reconciliation use `TipJarStoreTests` and `StateMachineRaceReproducerTests`, then verify StoreKit on device. |

Other release work includes concurrency fixes in `952dac7`, onboarding in `13d3768`, Live Activities in `c626937`, stale insights in `73b53cd`, larger text in `56dc610` and a benchmark fixture correction in `40c2d32`. The applicable checks above also cover those families. Run `HillclimbRuntimeBenchmarks` for the fixture. This inventory does not establish exhaustive schedule coverage, OS behavior, or formal proof of arbitrary inputs.
