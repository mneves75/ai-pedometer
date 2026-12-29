# State transitions and verification

Run `bash Scripts/verify-tla-models.sh` with [EveryState](https://github.com/mattzcarey/everystate) on PATH. The script exhausts the finite graphs below, then turns off **one guard at a time**. Each configuration line such as `CHECK_GENERATION = TRUE \* NoPublicationAfterToggle` names the invariant that must fail with exit 12. A passing mutant, a different violation, a parsing error or a missing control fails the run. Expect 15 models and 36 rejected controls.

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
| [SingleFlight](tla/SingleFlight.tla) · SingleFlightCache | Empty → working → answered, or empty again after a failure. A late answer to an old question changes nothing, and only one flight is live. | Two questions, three overlapping flights. |
| [ReminderReconcile](tla/ReminderReconcile.tla) · ReminderService | A change → run → match iOS with the saved preference → optional words from the model. One run at a time. Once settled, iOS holds exactly what the user turned on, and only the user changes that. | One reminder, two runs. The app starts a run for every change it notices. |
| [CoachTurn](tla/CoachTurn.tla) · CoachService | Send → running → finished, or retired when the conversation starts over. A retired turn adds no reply and cannot end a newer one. | Three turns, three conversations. |
| [TipJarPurchase](tla/TipJarPurchase.tla) · TipJarStore | Interrupted attempt → reconcile or settle. A verified transaction wins over a late reconciliation. No concurrent purchase. A request nobody approves expires, also when the app restarts in between. | Two purchases, one outstanding verification. Apple drops an unapproved request within a day. Cancellation and product errors are outside the model. |
| [AppStartupLifecycle](tla/AppStartupLifecycle.tla) · AppStartupCoordinator | Waiting → starting → complete. Early cancellation returns to waiting so a retry succeeds; late cancellation after the final sync keeps complete so startup side effects run at most once. | One startup sequence with early or late cancellation. |
| [HealthKitSyncSerialization](tla/HealthKitSyncSerialization.tla) · HealthKitSyncService | Concurrent callers wait in a single FIFO chain and guard post-read commits against both disabled sync (direct `UserDefaults` change) and retired `syncGeneration` (`SettingsView` `off -> on` toggle). Models real production order (await HealthKit read, then synchronous MainActor fetch/upsert/save). | Two overlapping callers, up to two toggles, one day row. |
| [TrainingPlanLifecycle](tla/TrainingPlanLifecycle.tla) · TrainingPlanService | Active ↔ paused → completed or abandoned, soft-delete, single-flight creation (`AtMostOneCreate`), and save-failure rollback. Terminal or deleted plans reject further transitions, and memory always matches SwiftData. | One plan, up to two concurrent creates, arbitrary transitions, deletes and save failures. |

## Other stateful paths

These are source-level contracts to check with Swift tests and device flows. The models above cover only the portions explicitly listed.

| Owner | States, transitions and boundary to test |
| --- | --- |
| RootView, OnboardingView, MainTabView | Welcome → goal → permissions → dashboard. Skip and finish require a saved goal. Normalize selection between compact More and regular tabs. |
| HealthKitAuthorization, MotionAuthorization | HealthKit may be unavailable, need a prompt or have been requested. A prior request cannot establish read access. Motion tracks authorization independently. |
| MotionLiveMetricsSource, LiveActivityManager | Start → segment callbacks → stop or resume with a new token. Ignore old callbacks. Finish publishes final values, discard ends the card and relaunch sweeps orphans. |
| WorkoutStateMachine, WorkoutSessionController | Failed preparation or discard → reset. Interrupted stored session → recover, finish or discard. A save failure must leave recovery possible. |
| PersistenceController, GoalService, BadgeService | Retain a legacy store in place or open a new private store. Roll back failed goal changes. Persist a badge before celebrating it. |
| FoundationModelsService, CoachService | Available ↔ unavailable, following the system. Stream → final response, error or retry. |
| GPXRouteImporter, GPXRouteParser, ImportedRouteStorage | Select → bounded parse → validate → store or reject. Segments must stay separate. Revalidate saved coordinates before rendering. |
| WatchSyncClient, WatchSyncService, WidgetDataLoader | Activate → restore context → advertise capability. Use compact encoding only when supported. Test legacy decoding, failed sends, delivery throttles and day rollover when rendering cached data. |

The main implementation checks live in [race reproducers](../AIPedometerTests/Formal/StateMachineRaceReproducerTests.swift), [service tests](../AIPedometerTests/Services), [app lifecycle tests](../AIPedometerTests/App), [background tests](../AIPedometerTests/Background), [shared storage tests](../AIPedometerTests/Shared) and [property tests](../AIPedometerTests/PropertyTests).
