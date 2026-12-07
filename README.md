# AIPedometer

> Open source iOS pedometer showcasing Apple Foundation Models on-device AI

[![Swift](https://img.shields.io/badge/Swift-6.2-orange.svg)](https://swift.org)
[![Platform](https://img.shields.io/badge/Platform-iOS%2026%2B%20%7C%20watchOS%2026%2B-blue.svg)](https://developer.apple.com/ios/)
[![Xcode](https://img.shields.io/badge/Xcode-26%20%7C%2027-blue.svg)](https://developer.apple.com/xcode/)
[![License](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)

## Overview

AIPedometer is a modern step tracking application featuring **on-device AI coaching** powered by Apple Foundation Models. AI inference and its activity/health context stay on the device and are not sent to a cloud AI service. It is a one-time R$ 1,99 purchase with no subscription: every feature is included, and the App Store (Apple) processes the purchase and the optional tip.

### Key Features

- **Step Tracking** — HealthKit integration with real-time pedometer, Apple Watch merging, flights climbed, and latest heart-rate display
- **AI Insights** — On-device AI analysis using Apple Foundation Models
- **AI Coach** — Personalized coaching with local Markdown rendering and resilient fallback behavior
- **AI Training Plans** — AI-generated workout programs adapted to your fitness level, with deterministic localized fallbacks when the model response is invalid
- **Workouts** — Live workout tracking with history, plans, Expedition Mode, and GPX route import for long walks or hikes
- **watchOS App** — Companion app that mirrors the phone's daily step snapshot
- **Widgets** — Lock screen and Home Screen widgets
- **Accessibility** — Wheelchair mode for push tracking, VoiceOver support
- **Tip Jar** — Optional one-time “Buy me a coffee” support (USD $4.99 in the US)

GPX imports retain separate track segments, tracks and routes: gaps do not add
distance, climbing or connecting lines to the preview. Existing saved imports
remain readable; reimport the original GPX to recover boundaries discarded by
older builds. The simplified map preview remains limited to 160 points, so it
may omit detail from files containing many disconnected segments.

## Requirements

| Dependency | Version |
|------------|---------|
| iOS | 26.0+ |
| watchOS | 26.0+ |
| Xcode | 26.x or 27.x |
| Swift | 6.2 |

## Quick Start

```bash
# Install XcodeGen (if needed)
brew install xcodegen

# Generate Xcode project (the postGen hook restores entitlements)
xcodegen generate

# Open project
open AIPedometer.xcodeproj
```

Local signing configuration (copy once, then edit the existing file):

```bash
test -f Config/Local.xcconfig || cp Config/Local.xcconfig.example Config/Local.xcconfig
# set DEVELOPMENT_TEAM
```

The only in-app purchase is the optional Tip Jar (StoreKit 2, `StoreKit/TipJar.storekit` locally); it unlocks nothing. See [StoreKit](docs/appstore/howto-storekit.md).

Agent setup and verification commands live in [AGENTS.md](AGENTS.md) and the [testing guide](docs/agents/testing.md). CLAUDE.md imports the same contract. Native builds use Xcode/SPM; optional JavaScript development tooling uses the pinned pnpm version and `pnpm install --frozen-lockfile`.

## Project Structure

```
├── AIPedometer/           # Main iOS app
│   ├── App/               # App entry point, lifecycle
│   ├── Core/              # Services (AI, HealthKit, Persistence, etc.)
│   └── Features/          # Feature modules (Dashboard, History, etc.)
├── AIPedometerWatch/      # watchOS companion app
├── AIPedometerWidgets/    # iOS widgets (Lock Screen, Home Screen)
├── AIPedometerTests/      # Unit tests (Swift Testing)
├── AIPedometerUITests/    # UI tests
├── Shared/                # Cross-target code (Models, DesignSystem, Utilities)
├── StoreKit/              # StoreKit Configuration for tip jar testing
├── Scripts/               # Build and utility scripts
└── project.yml            # XcodeGen configuration
```

## Development

### Build & Test

```bash
# Verify local App Store Connect CLI/auth state
asc doctor

# Confirm generated Xcode project version/build metadata
asc xcode version view --project AIPedometer.xcodeproj --target AIPedometer

# Build for simulator with the supported stable Xcode
DEVELOPER_DIR=/Applications/Xcode.app xcodebuild -scheme AIPedometer -destination 'platform=iOS Simulator,name=iPhone 17' build

# Run all unit tests
DEVELOPER_DIR=/Applications/Xcode.app xcodebuild -scheme AIPedometer -destination 'platform=iOS Simulator,name=iPhone 17' \
  -parallel-testing-enabled NO -only-testing:AIPedometerTests test

# Run all UI tests
DEVELOPER_DIR=/Applications/Xcode.app xcodebuild -scheme AIPedometer -destination 'platform=iOS Simulator,name=iPhone 17' \
  -parallel-testing-enabled NO -only-testing:AIPedometerUITests test

# Run static analysis
DEVELOPER_DIR=/Applications/Xcode.app xcodebuild -scheme AIPedometer -destination 'platform=iOS Simulator,name=iPhone 17' analyze

# Run specific test file
DEVELOPER_DIR=/Applications/Xcode.app xcodebuild -scheme AIPedometer -destination 'platform=iOS Simulator,name=iPhone 17' \
  test -only-testing:AIPedometerTests/DailyStepCalculatorTests

# Install on physical iPhone (by name)
DEVELOPER_DIR=/Applications/Xcode.app bash Scripts/install-on-device.sh --device-name "My iPhone" --launch

# Install on iPhone + paired Apple Watch with retries
DEVELOPER_DIR=/Applications/Xcode.app bash Scripts/install-on-device.sh \
  --device-name "My iPhone" \
  --watch-name "My Apple Watch" \
  --launch \
  --build-retries 3 \
  --install-retries 4 \
  --retry-delay 4 \
  --destination-timeout 180
```

App Store Connect readiness, when ASC credentials and IDs are configured:

```bash
asc validate --app "<APP_ID_ASC>" --version "<VERSION>" --platform IOS --output table
asc validate testflight --app "<APP_ID_ASC>" --build-id "<BUILD_ID>" --output table
asc status --app "<APP_ID_ASC>" --include app,builds,testflight,appstore,submission --output table
```

The App Store listing (`store/app-store/`) validates offline, plus URL checks:

```bash
asc metadata validate --dir store/app-store --check-urls --output table
```

Notes for physical-device installs:
- `devicectl` may print `Failed to load provisioning paramter list ... No provider was found.` on this host even for `--help` or `list devices`; in our verified runs it was a benign CoreDevice/Xcode warning and did not block build, install, or final launch.
- If the iPhone is locked, the first `devicectl device process launch` attempt can be denied with `Locked`; the script already retries automatically and often succeeds on the second attempt once the device is unlocked.

### Configuration

Swift 6.2 strict concurrency is enforced project-wide:

- `SWIFT_STRICT_CONCURRENCY: complete`
- `SWIFT_TREAT_WARNINGS_AS_ERRORS: YES`
- `GCC_TREAT_WARNINGS_AS_ERRORS: YES`

The repo uses XcodeGen. If `project.yml` changes, regenerate before building or publishing:

```bash
xcodegen generate
```

Privacy and security checks expected before release:

```bash
plutil -lint AIPedometer/Resources/PrivacyInfo.xcprivacy \
  AIPedometerWatch/Resources/PrivacyInfo.xcprivacy \
  AIPedometerWidgets/Resources/PrivacyInfo.xcprivacy
jq empty Shared/Resources/Localizable.xcstrings AIPedometer/Resources/InfoPlist.xcstrings
bash Scripts/verify-entitlements.sh
```

### Localization

Supports English (`en`) and Portuguese Brazil (`pt-BR`) via String Catalogs.
Language policy is strict: only `pt-BR` devices use Portuguese; all other languages default to English (`en-US`).
Localization lookup is centralized through `L10n.localized(...)` with explicit locale resolution (no persistent `AppleLanguages` override).

## Documentation

| Document | Purpose |
|----------|---------|
| [CLAUDE.md](CLAUDE.md) | AI assistant guidance for codebase |
| [CHANGELOG.md](CHANGELOG.md) | Version history and release notes |
| [AGENTS.md](AGENTS.md) | Agent guidelines and workflows |
| [SECURITY.md](SECURITY.md) | Security policy and private vulnerability reporting |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Contribution guidelines |
| `DESIGN_SYSTEM.md` / `FRONTEND_GUIDELINES.md` | UI tokens and UI engineering conventions |
| `docs/appstore/` | Publicação App Store (playbook, metadata e StoreKit) |
| [store/app-store/](store/app-store/README.md) | App Store listing (`asc metadata`): textos, links de privacidade e suporte, preço R$ 1,99 |

## Contributing

We welcome contributions! See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines.

## Version

**Current source**: 1.1.2 (74). Builds upon 1.1.1 (73) with native Swift Charts History graphs, Liquid Glass Light/Dark UI refinements across iOS/watchOS/widgets, formal TLA+ & property-based concurrency tests, launch/watch-sync runtime optimizations, a zero-CLS Light/Dark `docs/` showcase site, and a 6-phase security audit/hardening pass (`GPXRouteParser` depth/DTD bounds, `AIChatLinkPolicy` host/BiDi/length checks, `WatchPayload` clamping, linear HTML sanitizer, and `SECURITY.md` `SEC-21` runbook; see [CHANGELOG](CHANGELOG.md)). The app remains a one-time R$ 1,99 purchase with no subscription (`store/app-store/`). Physical-device acceptance of HealthKit, motion, notifications, upgrade preservation, Apple Intelligence runtime guardrails, and StoreKit 2 Sandbox transactions remains an explicit gap.

**Previous source (1.0.11 build 71)**: It carries the never-uploaded 1.0.10 (70) fixes (workout metric boundaries, manual stride updates, Coach retry context, segmented GPX import, sheet/navigation behavior) and a review of every Swift source against the Xcode 27.2 SDK: `isolated deinit` instead of `MainActor.assumeIsolated`, a Sendable log timestamp style, `@concurrent` GPX parsing, async HealthKit request status, system `ContentUnavailableView` History states and smaller idiom updates ([CHANGELOG](CHANGELOG.md)). The app remains a one-time R$ 1,99 purchase with no subscription (`store/app-store/`). On 2026-10-31, App Store Connect reported 1.0.8 as `READY_FOR_DISTRIBUTION` (live) and 1.0.9 (69) as the latest uploaded build. Physical-device acceptance of HealthKit, motion, notifications, upgrade preservation and the Tip Jar remains an explicit gap.

**Beta delivery (2026-09-30)**: `v1.0.9-beta1` identifies commit `c78a421`, uploaded as 1.0.9 (69). App Store Connect reports processing `VALID`, `APP_STORE_ELIGIBLE`, explicit assignment to the existing Internal Testers group and `READY_FOR_BETA_TESTING`. This confirms internal TestFlight availability. A separate local installation of the verified, development-signed Release archive on the owner's USB-connected iPhone reports `installed=true`; no uninstall occurred. The installer exited 1 at post-install verification. One Argent launch reported success without an app accessibility tree, and subsequent launch attempts report that the phone is locked. Installed-version, foreground UI and upgrade-preservation observations await an unlocked phone with the app in the foreground. This local installation does not establish access through the phone's current TestFlight account. Version 1.0.9 has not been submitted or released to the App Store. TestFlight review validation also reports missing contact first name, last name, email and phone.

**Verification of 1.0.10 (2026-10-01)**: TestFlight delivery is held. All 679 unit tests and two focused onboarding UI regressions pass, but the final independent full iPad UI suite passed 31/34 tests, with three unresolved native accessibility audits. The complete E2E video is saved privately under ignored `.argent/recordings/`; the [daily journal](memory/2026-10-01.md) records its path, hash and capture gap.

The subsequent pre-commit autoreview found unbounded Coach context replay and restoration of exhausted replay after further failures. Their correction passes all 682 unit tests, including large-history, repeated-overflow and exhausted-budget regressions. Retry sends bounded recent excerpts; older visible messages remain in the app but may be omitted from model context. The existing build 70 archive, iOS simulator video and owner-device installation predate this correction and do not verify the updated source. Real Foundation Models recovery remains a physical-device verification gap.

**Stable verification (2026-10-02)**: Xcode 27.0/iOS 27.0 passes all 682 unit tests and 33 of 34 UI tests. The save-error alert accessibility audit still fails, so TestFlight remains held. Existing large-iPad audit filters limit contrast coverage; passing audits do not disprove earlier beta-runtime failures. A new 11m47s recording captures the native iOS screen, with a short gap between capture parts; it documents this failed full suite. The [daily journal](memory/2026-10-02.md) records raw results, video hashes and the task-local workaround for the upstream actionlint deadlock.

The [matching source CI](https://github.com/mneves75/ai-pedometer/actions/runs/36965755223) passes 681 unit and all 34 UI tests on Xcode 26.3/iOS 26.2, with both downloaded result bundles strictly validated. This does not clear the reproduced iOS 27 audit failure. [CodeQL](https://github.com/mneves75/ai-pedometer/actions/runs/36965755185) reports zero results across 27 rules, with 123 of 197 Swift files scanned.

See [CHANGELOG.md](CHANGELOG.md) for release history.

## License

Apache License 2.0. See [LICENSE](LICENSE) for details.
