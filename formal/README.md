# State transitions and verification

Run `bash Scripts/verify-tla-models.sh` with [EveryState](https://github.com/mattzcarey/everystate) on PATH. The script exhausts the finite graphs below, then turns off **one guard at a time**. Each configuration line such as `CHECK_GENERATION = TRUE \* NoPublicationAfterToggle` names the invariant that must fail with exit 12. A passing mutant, a different violation, a parsing error or a missing control fails the run. Expect 11 models and 22 rejected controls.

For example, a Motion fallback starts with sync off. The user turns sync on and off while the read is suspended. The final setting agrees with the original value, but the result belongs to a retired generation. To see the counterexample, run this from the repository root in Bash or zsh.

```sh
everystate -config <(sed '/CHECK_GENERATION/s/TRUE/FALSE/' formal/tla/SyncReadOwnership.cfg) formal/tla/SyncReadOwnership.tla
```

To compare a recorded execution, run the [Swift trace suite](../AIPedometerTests/Formal/TLAStateMachineConformanceTests.swift) with `AIPEDOMETER_EMIT_TLA_TRACES=1` in the test runner. Split the `TLA_TRACE|Model|JSON` lines by model into a fresh directory, keeping only JSON, one observation per line. Run `bash Scripts/verify-tla-models.sh --conform-dir "$trace_dir"`. The script checks the traces supplied. Expect conformance for StepTrackingRefresh, TipJarPurchase and WorkoutLifecycle when using the full suite.

## Checked boundaries

Each row describes a separate model. The checks cover reachable states within its bounds. They do not establish that every Swift execution refines the model, that the system will eventually deliver an event, or that different models compose safely.

| Model and Swift owner | Transitions and invariant | Bound or assumption |
| --- | --- | --- |
| [ForegroundRefresh](tla/ForegroundRefresh.tla) · AppLifecycleCoordinator | Startup completes, then an active scene takes the initial shortcut or owns a full refresh. A background return requires a full refresh. A stale scene cannot commit. | Five scene generations starting active, onboarding complete. One owner represents coalesced callers. |
| [BackgroundCompletion](tla/BackgroundCompletion.tla) · BackgroundTaskService | Refreshing → ready → stopped. Expiration can race with the last cancellation check. Exactly one completion when stopped or expired. | One task and one expiration. The lock is atomic. |
| [StepTrackingRefresh](tla/StepTrackingRefresh.tla) · StepTrackingService | Begin → await → commit or drop. Midnight resets the displayed day. Switching to pushes clears the step baseline. | Two days, one steps-to-pushes switch. BeginRefresh assumes a serialized chain. |
| [SyncReadOwnership](tla/SyncReadOwnership.tla) · SettingsView and StepTrackingService | Today, Motion, weekly or streak read → setting change → discard, or publish when unchanged. | One in-flight read, up to two binding writes followed by at most one direct defaults change. |
| [SharedSnapshotFlush](tla/SharedSnapshotFlush.tla) · SharedDataStore | Immediate write or pending snapshot → replace → flush. An obsolete timer cannot flush a later burst. | Four updates, arbitrary timer order, successful local writes. |
| [WatchDeliveryOrder](tla/WatchDeliveryOrder.tla) · WatchSyncService and WatchPayloadAcceptanceState | Encode → queue → deliver in any order. Revision rollover changes sender before encoding. A retired sender stays retired. | Two senders, three revisions each, monotonic send clock. |
| [WorkoutLifecycle](tla/WorkoutLifecycle.tla) · WorkoutSessionController | Orphan cleanup → preparing → active ↔ paused → terminating → completed → reset. One live owner, no promotion during termination, no late throttle write while paused. | Two start waiters, one stalled update and three throttle tokens. |
| [WorkoutExport](tla/WorkoutExport.tla) · HealthKitService and HealthKitSyncService | Pending → lookup → create or reuse → save. Failure leaves the row retryable. Relaunch between creation and save must reuse the workout. | One exportable row, stable identifier, shared flight and lookup visibility of acknowledged writes. |
| [InsightGeneration](tla/InsightGeneration.tla) · InsightService | Start → wait or cancel → success or transient error. Clearing the cache retires the old result. A processed cancellation releases the waiter. | Three cache generations and one waiter. |
| [SmartReminderRecovery](tla/SmartReminderRecovery.tla) · SettingsSideEffects and SmartNotificationService | Enabled → suspended → automatic resume. Recheck AI at completion. A permission read preserves the saved preference. | Three Settings generations, one pending operation and three authorization categories. |
| [TipJarPurchase](tla/TipJarPurchase.tla) · TipJarStore | Interrupted attempt → reconcile or settle. A verified transaction wins over a late reconciliation. No concurrent purchase. | Two purchases, one outstanding verification. Cancellation and product errors are outside the model. |

## Other stateful paths

These are source-level contracts to check with Swift tests and device flows. The models above cover only the portions explicitly listed.

| Owner | States, transitions and boundary to test |
| --- | --- |
| RootView, OnboardingView, MainTabView | Welcome → goal → permissions → dashboard. Skip and finish require a saved goal. Normalize selection between compact More and regular tabs. |
| AppStartupCoordinator | Waiting → starting → complete. Cancellation before final sync allows a retry. Late cancellation must preserve completed startup. |
| HealthKitAuthorization, MotionAuthorization | HealthKit may be unavailable, need a prompt or have been requested. A prior request cannot establish read access. Motion tracks authorization independently. |
| HealthKitSyncService, HistoryAnalysisGate | Cold, incremental, manual or export-only sync → read → persist → update markers where applicable. Disabled sync interrupts work. History loading → error, empty or analysis only for the current request. |
| MotionLiveMetricsSource, LiveActivityManager | Start → segment callbacks → stop or resume with a new token. Ignore old callbacks. Finish publishes final values, discard ends the card and relaunch sweeps orphans. |
| WorkoutStateMachine, WorkoutSessionController | Failed preparation or discard → reset. Interrupted stored session → recover, finish or discard. A save failure must leave recovery possible. |
| PersistenceController, GoalService, BadgeService | Retain a legacy store in place or open a new private store. Roll back failed goal changes. Persist a badge before celebration, then invalidate pending content on dismissal. |
| FoundationModelsService, CoachService | Checking → available or unavailable. Send → stream → final response, error or retry. Reset retires render work and clears conversation state. |
| TrainingPlanService | Generate → validate or fall back → persist. Active ↔ paused → completed or soft-deleted. Failed edits restore the previous fields and invalidate caches. |
| NotificationService, SettingsView | Daily and smart preferences are distinct from system permission and pending requests. Test denial, retries, restored permission and failed scheduling separately. |
| GPXRouteImporter, GPXRouteParser, ImportedRouteStorage | Select → bounded parse → validate → store or reject. Segments must stay separate. Revalidate saved coordinates before rendering. |
| WatchSyncClient, WatchSyncService, WidgetDataLoader | Activate → restore context → advertise capability. Use compact encoding only when supported. Test legacy decoding, failed sends, delivery throttles and day rollover when rendering cached data. |

The main implementation checks live in [race reproducers](../AIPedometerTests/Formal/StateMachineRaceReproducerTests.swift), [service tests](../AIPedometerTests/Services), [app lifecycle tests](../AIPedometerTests/App), [background tests](../AIPedometerTests/Background), [shared storage tests](../AIPedometerTests/Shared) and [property tests](../AIPedometerTests/PropertyTests).
