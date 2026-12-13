# Contributing

Parlo is a native iOS app: SwiftUI, SwiftData, and a small Swift package for the pieces that do not need either. Version 0.1.0 is early. A change should leave the app buildable.

## Layout

- `Parlo/App` — entry point and per-window navigation.
- `Parlo/Core` — models and services. No view code.
- `Parlo/Features/<feature>` — SwiftUI for that feature.
- `Parlo/Shared` — shared views inside the app target.
- `ParloKit` — protocol adapters, SSE parsing, request building, backup, MCP, SSH. No SwiftUI and no SwiftData. New provider work belongs here, behind `StreamEvent`.
- `Shared/` — source compiled into the app and, file by file, into `ParloWidgets` and `ParloShare`. The three targets share the App Group `group.com.bo0lean.parlo`.
- `project.yml` — XcodeGen spec. `Parlo.xcodeproj` is generated and gitignored. After changing the spec or adding and removing files, run `xcodegen generate`.

Prefer an Apple framework. Add a package only when it clearly removes complexity, and pin it in `project.yml` or `ParloKit/Package.swift`. Textual is pre-1.0; `project.yml` allows patch updates only.

## Signing and secrets

Device builds read `DEVELOPMENT_TEAM` from `Config/Signing.local.xcconfig`. Copy the example file beside it. That copy is gitignored.

API keys, backup passwords, and SSH keys are entered in the app and stored in the Keychain (`KeychainStore`). Do not commit them, and do not add an `.env` or a provisioning profile. Tests use obvious placeholders (`sk-test`, `test-key`) or the published AWS documentation examples. The private keys in `ParloKit/Tests/ParloKitTests/SSHTests.swift` are throwaway parser fixtures.

`com.bo0lean` is the author's bundle id prefix. Changing it means updating `project.yml`, `Shared/AppGroup.swift`, the entitlements, `Info.plist`, the Keychain service name, and the background-task identifier together.

## Build and test

Requirements and commands are in the [README](../README.md#build). ParloKit tests run on the Mac:

```bash
swift test --package-path ParloKit --scratch-path "$TMPDIR/parlokit-build"
```

Put `swift test` and `xcodebuild` products on an internal volume. An exFAT checkout creates `._*` AppleDouble files next to build products, and codesign then fails. The targets already exclude those files from sources.

The simulator cannot exercise Siri, Shortcuts, or the Photos app. The share extension can be tried from Safari. `BGContinuedProcessingTask` fails to submit on the simulator; the app falls back to `beginBackgroundTask`.

## Code

- Swift 6. The default actor isolation is `MainActor`. Keep network and stream parsing off the main thread.
- Use `@Observable`. Do not add `ObservableObject`.
- SwiftData relationship arrays are unordered. Sort when order matters. Every model keeps a stable `id: UUID` for backup and export.
- User-facing strings are English in code. Catalogs live in `Parlo/Resources`, `ParloWidgets`, and `ParloShare`. Siri phrases live in `Parlo/Resources/AppShortcuts.xcstrings`. A command-line build does not register new keys; check with `python3 tools/sync_strings.py <DerivedData>`.
- Window layout uses the size the view was given. Do not read `UIScreen.main`, device orientation, or a device idiom. State that a resize would drop, such as the composer draft, lives on the model.
- Cover behavior you change with Swift Testing. Logic that can live in ParloKit should live there, with the test next to it.

## Kelivo

[Kelivo](https://github.com/Chevey339/kelivo) is AGPL-3.0 and is a reference for behavior only. Do not copy, translate, or rewrite its source. Visual design follows the iOS Human Interface Guidelines.
