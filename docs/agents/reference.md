# Agent Reference Details

Supplemental operational details moved out of `AGENTS.md` to keep the always-loaded contract concise.

## Delegation, Model Routing, and Autoreview

- Model selection belongs to the runtime, not hardcoded rankings. Honor an explicit Sol-with-Astra request: Sol executes; Astra advises on difficult decisions or reviews independently with fresh context.
- Define observable completion criteria up front and execute authorized follow-through. Batch independent reads; keep dependent edits and shared-device jobs sequential.
- Preserve the original objective, user steering, rejected approaches, artifact paths, and open gates across compaction. Report meaningful progress and prefer targeted edits. Revalidate model availability and effort in the tool schema.
- Current prompting sources and task-specific verification belong in the ExecPlan, so a model release does not add another copied instruction catalog to `AGENTS.md`.
- Review the actual final diff against the task and repository standards. When autoreview is requested or required by a release, use the installed skill on a frozen candidate, with P3 coverage and outputs outside the repository. Resolve justified findings and recheck affected evidence. One initial review and one post-fix rerun is the normal bound; repeated defects require simplifying the design. Do not treat a reviewer claim as proof or a bound as permission to ship a known material defect.

## Beta and App Store Delivery

- Before beta delivery, bump the numeric version/build in `project.yml`, rename the `store/app-store/version/` folder to match (the App Store listing), regenerate with `xcodegen generate`, update [CHANGELOG.md](../../CHANGELOG.md) and relevant docs, then freeze and review.
- Inspect actual archive and IPA versions, products, entitlements, and Release configuration.
- A beta tag identifies the immutable shipped commit and uses `v<version>-beta<count>`; never move a pushed tag.
- TestFlight upload, processing, group availability, and App Store production release are distinct actions. Deployment does not authorize tester invitations.

## Apple Platform Documentation Details

- Check API behavior against the docs bundled with the Xcode `Scripts/preflight.sh` actually resolved, never an assumed one: append `../PlugIns/IDEIntelligenceChat.framework/Versions/A/Resources/AdditionalDocumentation` to that resolved Developer directory (`xcode-select -p` can differ from an explicit pin; see [toolchain selection](build-and-dev.md#xcode)).
- Skills live in `~/dev/Skills`: `swiftui-specialist`, `swiftui-whats-new-27`, `audit-xcode-security-settings`, `modernize-tests`, `device-interaction`. Load one when its subject matches the change; do not preload them.
- Deployment target is iOS/watchOS 26 while the build toolchain may be 26.x or 27.x (CI selects the newest installed stable supported toolchain), so an API introduced in 27 needs `#available` for the runtime and `#if compiler(>=6.3)` for the 26 SDK, where the symbol does not exist. Confirm the target in `project.yml` before adopting anything new.
