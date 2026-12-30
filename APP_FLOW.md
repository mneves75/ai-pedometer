# App Flow

This flow is derived from current SwiftUI navigation and tabs.

## Onboarding
1. Welcome: value rows (on-device AI, privacy, iPhone + Watch + widgets, everything included); Skip
2. Daily goal: one-tap presets (5.000-12.500) and a slider; Skip
3. Connect Apple Health: pre-permission screen with one "Continue" that opens the Health and Motion
   system alerts (no Skip, no second action)
4. Completion saves the goal, sets onboardingCompleted and routes to MainTabView; a goal save failure
   keeps onboarding open with an alert

## Main Navigation (iPhone)
Tabs:
- Dashboard
- History
- Workouts
- AI Coach
- More

## Main Navigation (iPad)
NavigationSplitView sidebar:
- Dashboard
- History
- Workouts
- Badges
- AI Coach
- Settings

Choosing another item closes the screens opened under the previous one.

## Dashboard
- Daily header
- Daily suggestion card, with or without Apple Intelligence (it may reword it and can offer another)
- Progress ring
- Stats grid with distance, calories, floors, latest heart rate, and streak
- Profile button routes to Settings

## History
- Weekly summary chart
- Weekly trend card, with or without Apple Intelligence (it may reword the advice)
- Daily history rows
- Empty/loading/error states

## Workouts
- Active workout banner (if active) -> ActiveWorkoutView sheet
- Workout suggestion computed from recent activity
- Expedition Mode toggle for reduced live metrics cadence during long workouts
- Routes & GPX card for importing a route file and reviewing distance, estimated time, elevation gain, waypoints, and a MapKit route preview
- Both start actions share one in-flight guard. Finish and discard confirmations open from their respective controls. Cancelling returns to the active workout.
- Training Plans card -> TrainingPlansView
- Recent workouts carousel

## Active Workout (Sheet)
- Status header
- Metrics grid
- Target progress (if target steps)
- Pause/Resume and End actions
- Discard action (toolbar)

## Training Plans
- Empty state -> Create plan (the app computes the weekly targets; Apple Intelligence may write the name and description)
- List of plans -> Plan detail
- CreatePlanSheet keeps the chosen settings after a failed save and offers an inline retry. Success closes the sheet.

## Badges
- Earned and Locked sections
- Badge celebration sheet when earned

## AI Coach
- Message list
- Suggested questions
- Input field and send action
- AI availability banner and disclaimer
- The first message of a conversation carries the last 7 days of Apple Health data, the goal and the
  streak (refreshed after 30 minutes, a new day, or a message about Apple Health); tools fetch longer periods

## Settings
- Daily goal sheet (the same picker as onboarding). Save locks the picker until persistence finishes. Failure keeps the requested value in the editor and offers Try Again. Cancel leaves the saved goal unchanged.
- Activity tracking mode
- Distance estimation mode
- Notifications + Smart reminders (a notice with Allow Notifications / Open Settings when a saved
  reminder cannot be delivered; the saved choice is never cleared for the user)
- HealthKit sync
- About row -> AboutView
- Debug section in DEBUG builds

## About
- Hero and feature cards
- Links (App Store review, feedback, privacy policy)
- Support (tip jar) section
- Version info

## More
- Badges
- Support AI Pedometer (opens About and the optional tip jar)
- Settings

## watchOS
- Step summary view

## Widgets
- Step Count widget
- Progress Ring widget
- Weekly Chart widget
- Live Activity widget
