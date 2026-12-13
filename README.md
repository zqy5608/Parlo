# Parlo

[中文说明](README.zh-CN.md)

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-iOS%2026%2B-black)
![Swift](https://img.shields.io/badge/Swift-6-F05138.svg)
![Version](https://img.shields.io/badge/version-0.1.0-lightgrey)

Parlo is a native iOS client for chatting with large language models. It speaks OpenAI Chat Completions, OpenAI Responses, Anthropic Messages, and Google Gemini, and it can run Apple's on-device model with no API key. Replies stream into a SwiftUI chat that renders Markdown, code, tables, and math.

The name is Italian for "I speak."

This is an early-stage personal project (version 0.1.0). The [roadmap](docs/ROADMAP.md) through phase 7 is implemented in this tree. There is no App Store listing, no continuous-integration workflow, and no screenshots in the repository yet.

Product behavior is informed by [Kelivo](https://github.com/Chevey339/kelivo). Parlo is a separate SwiftUI implementation. Kelivo's source is not included. See [Third-party code](#third-party-code).

## Screenshots

<!-- TODO: screenshots. The repository has no images of the app yet. Capture these on a device or simulator and drop them in docs/screenshots/ before relying on this page as a portfolio piece. Do not commit a screen that shows a real API key. -->

Still to capture:

1. iPhone conversation list, including a pinned chat.
2. A chat mid-reply: streamed Markdown, a code block, and the reasoning disclosure.
3. Provider settings, with the key field filled by a placeholder such as `test-key`.
4. The same chat on iPad (or a wide window) so the split view is visible.
5. Optional: tool-call approval, the home-screen widget, and the share sheet.

## Status

| Area | In this tree | Honest limit |
| --- | --- | --- |
| Chat | Streaming replies, stop, regenerate, copy, Markdown via [Textual](https://github.com/gonzalezreal/textual), collapsible reasoning, generated titles | Pre-release UI. No shipped screenshots. |
| Layout | iPhone navigation stack, iPad split view, resizable windows. Drafts are stored on the conversation. | Layout follows the view's size, not a device check. |
| Providers | OpenAI Chat Completions, OpenAI Responses, Anthropic, Gemini, Apple Foundation Models. Presets for common public endpoints, plus Ollama and LM Studio. Several keys per provider, custom headers and body. | You bring your own key. Nothing is proxied. |
| Responses background mode | The server can finish a reply after the connection drops, and the app resumes from the last event. | Other providers only have the on-device background task below. |
| Assistants | System prompt, model, sampling, context length, quick phrases, branches, search, pin, move, context compression | — |
| Tools | Web search, MCP over Streamable HTTP and SSE, questions to the user, calendar, reminders, location, weather, health, clipboard, image generation, memory, skills | MCP stdio is unavailable: iOS cannot spawn that subprocess. Weather uses Open-Meteo. |
| Workspace | Sandboxed files, JavaScript via JavaScriptCore, optional SSH on a machine you own | SSH accepts Ed25519 and ECDSA P-256. RSA keys and passphrase-protected keys are refused. |
| Voice and files | Photos, PDF, documents, on-device OCR, speech in and out, on-device or model translation | — |
| Memory | Extraction after a chat, edit and merge, world book, prompt injections, `SKILL.md` | — |
| Backup | Export a file into iCloud Drive through the Files app, plus WebDAV and S3 (SigV4, no AWS SDK) | This is file backup, not CloudKit sync. |
| System | Share extension, App Intents (ask, new chat, open chat), widgets, Control Center, usage stats | Continued replies use `BGContinuedProcessingTask` and its system progress UI. The simulator refuses that task; the app falls back to `beginBackgroundTask`. |

The detailed checklist, in Chinese, is [docs/ROADMAP.md](docs/ROADMAP.md).

## Architecture

```
Parlo/            SwiftUI app
  App/            Entry, root view, per-window navigation
  Core/Models/    SwiftData models (each has a stable UUID)
  Core/Services/  ChatEngine, Keychain, backups, speech
  Core/Tools/     Tool catalog and device tools
  Features/       Chat, conversations, settings, App Intents
  Shared/         Shared SwiftUI pieces and preview data
ParloKit/         Swift package: protocols, streaming, storage, SSH
ParloWidgets/     Widgets and the New Chat control
ParloShare/       Share extension
Shared/           App Group, inbox, widget snapshot, link routes
```

Providers are adapted to one stream of events (`StreamEvent`: text, reasoning, tool calls, images, usage). `ChatEngine` is one object for the whole app: it sends, writes the stream, stops, and titles conversations. `URLSession` bytes feed a small SSE parser in ParloKit. SwiftData stores conversations; relationship arrays are unordered, so anything that needs order is sorted explicitly. Secrets stay in the Keychain.

Widgets and the share extension are separate targets. They exchange data through the App Group `group.com.bo0lean.parlo`: a `widget-snapshot.json` file, and an `Inbox/` directory the share extension writes. `parlo://new`, `parlo://chat/<id>`, and `parlo://inbox` open the app.

ParloKit does not import SwiftUI or SwiftData, so its tests run with `swift test` on the Mac. Networking and stream parsing are `nonisolated` or on their own actors. The app uses Swift 6 with `MainActor` as the default isolation, and Observation (`@Observable`) rather than `ObservableObject`.

## Requirements

- Xcode 27.2 or later (Swift 6.4)
- iOS 26.0 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

`Parlo.xcodeproj` is generated and is not in git.

## Build

```bash
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
# Device builds: set DEVELOPMENT_TEAM in that file. The simulator can omit it.

xcodegen generate
open Parlo.xcodeproj
```

Command line:

```bash
xcodebuild -scheme Parlo -destination 'generic/platform=iOS Simulator' build
xcodebuild -scheme Parlo -destination 'platform=iOS Simulator,name=SIMULATOR' test
```

`xcrun simctl list devices` prints simulator names. Regenerate the project after editing `project.yml` or adding and removing source files. Build settings belong in `project.yml`; edits made only in Xcode are lost on the next generate.

The bundle id prefix `com.bo0lean` is the author's. A fork that runs on another Apple Developer account needs its own prefix in `project.yml`, `Shared/AppGroup.swift`, and the places that reference `com.bo0lean.parlo` (entitlements, `Info.plist`, the Keychain service, background-task identifiers).

Building on exFAT produces AppleDouble `._*` files that break code signing. Generate and build on a normal volume. `project.yml` already excludes those files from the targets.

## Configuration and secrets

API keys are typed into provider settings in the app. `KeychainStore` saves them as generic passwords. They are not read from the repository, from an `.env` file, or from an xcconfig.

To try the app with no real key:

```bash
python3 tools/mock_server.py
```

Add a provider with base URL `http://localhost:8765/v1` and API key `test-key`, then fetch models.

- `mock-reasoner` streams reasoning first.
- A message containing `slow` streams slowly, so Stop can be tested.
- A message containing `fail` returns HTTP 500.
- OpenAI Responses accepts `background: true` on this server. See the docstring in `tools/mock_server.py` for the other dialects (Anthropic, Gemini, images, speech).

Local backup servers, with the fake account printed at the top of the file:

```bash
python3 tools/mock_storage_server.py
```

WebDAV is `http://127.0.0.1:8767/backups/`. S3 is `http://127.0.0.1:8768`. Both listen on localhost only.

Apple Intelligence needs no key. It appears as an on-device provider when the system model is available.

## Tests

ParloKit (no simulator):

```bash
swift test --package-path ParloKit --scratch-path "$TMPDIR/parlokit-build"
```

The package holds the protocol, streaming, backup, MCP, search, workspace, and SSH tests (Swift Testing). `ParloTests` covers selection, storage, and system integration, and runs as the Xcode test action above.

Background Responses against the mock server:

```bash
python3 tools/mock_server.py
TEST_RUNNER_PARLO_MOCK_TEST=1 xcodebuild -scheme Parlo \
  -destination 'platform=iOS Simulator,name=SIMULATOR' test \
  -only-testing:ParloTests/BackgroundReplyTests
```

Backup integration tests need the storage mock:

```bash
python3 tools/mock_storage_server.py
PARLO_STORAGE_TEST=1 swift test --package-path ParloKit --scratch-path "$TMPDIR/parlokit-build"
```

String catalogs are not updated by a command-line build. After adding user-facing strings, compare catalogs with `python3 tools/sync_strings.py <DerivedData>`.

Siri, Shortcuts, and the share extension need a device. The simulator has no Shortcuts app. `BGContinuedProcessingTask` failing to submit on the simulator is expected.

## Third-party code

Parlo's own source is under the [MIT license](LICENSE). Dependencies are fetched by Swift Package Manager and are not copied into this repository:

| Package | Role | License |
| --- | --- | --- |
| [Textual](https://github.com/gonzalezreal/textual) 0.5.x | Markdown rendering | MIT |
| [swift-nio](https://github.com/apple/swift-nio) | Networking for SSH | Apache-2.0 |
| [swift-nio-ssh](https://github.com/apple/swift-nio-ssh) | SSH | Apache-2.0 |
| [swift-crypto](https://github.com/apple/swift-crypto) | Keys for SSH | Apache-2.0 |

Using those packages from an MIT app is compatible with their licenses. Their notices stay with the packages SwiftPM checks out.

[Kelivo](https://github.com/Chevey339/kelivo) is AGPL-3.0. It is a product reference for features and interaction only. Do not copy, translate, or rewrite Kelivo's source into this repository. The interface follows the iOS Human Interface Guidelines, including Liquid Glass, rather than Kelivo's Material 3 look.

## Author

Qingyi Zhao (Daniel) — [github.com/zqy5608](https://github.com/zqy5608)

## License

[MIT](LICENSE) © 2026 Qingyi Zhao
