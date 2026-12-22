# Repository Guidelines

## Project Overview

On-device handwritten-journal app: photograph/import paper journal pages →
transcribe the handwriting with Apple's on-device system model → segment the
transcription into dated entries → persist and search them. All inference is
on-device; there is no backend.

The transcription engine is **Apple Intelligence (Foundation Models)**: a
`LanguageModelSession` per pass, image attachments for transcription and
`@Generable` guided generation for segmentation. The repo is a single Swift
app — the retired MLX engine (a vendored vision-language framework plus its
Python training/eval/export stack) was fully removed; git history retains it.

## Architecture & Data Flow

Two LLM calls per page, then SwiftData persistence:

1. Capture: `EntryListView` → `ImportView` (PhotosPicker) or `CaptureView`
   (`CameraPicker` wrapper) collect page photos into `PageDraft`s →
   `PageReviewView` (verification screen) lists them with Rotate/Crop/Undo
   (edits in memory only; JPEG-encoded once at Transcribe) → Transcribe
   enqueues one job per image and dismisses.
2. `TranscriptionQueue.drain` (serial loop) decodes each image.
3. `TranscriptionService.transcribePage` — VLM call 1: image → verbatim
   transcription (prompt from `prompts.txt`, image passed as a Foundation
   Models `Attachment`).
4. `segmentPageTranscription` — VLM call 2: text-only guided generation
   (`respond(to:generating: SegmentedPage.self)`, `{transcription}` filled
   into the segmentation prompt) → typed `SegmentedPage` of `{date, entry,
   orderInPage}`.
5. `parseDate` (`yyyy-MM-dd` UTC, empty/`null` → nil) and `inferDates` (fills
   missing dates, sets `needsReview`).
6. Auto-save `JournalPage` + `JournalEntry` into the passed `ModelContext`;
   `EntryListView` renders them via `@Query`, search via `.searchable`.
   `TranscriptionBanner` (`.safeAreaInset`) shows queue progress.

Key types (all in `app/Journal/`):

|Type|Role|
|---|---|
|`JournalApp` (`JournalApp.swift`)|`@main`; owns `TranscriptionQueue`, injects `.environment`, installs `.modelContainer`|
|`TranscriptionQueue`|`@MainActor @Observable` serial job queue (`TranscriptionJob`/`JobPhase`). **In-memory only — app kill loses queued work.**|
|`TranscriptionService`|`@MainActor` static namespace: availability gate, prompt loading, the two Foundation Models passes, date inference|
|`JournalPage` / `JournalEntry` (`JournalModels.swift`)|SwiftData `@Model`s; entries many-to-many `pages` (cross-page entries), `needsReview` flag|

Authoritative design doc: `docs/plan.md` (data model rationale, pipeline, screen
map, decisions). Its implementation-order section marks steps 1–7 done
(7 = PageView + re-transcription, shipped as `PageView.swift`,
`PageDetailView` Re-transcribe, `TranscriptionQueue.retranscribe`); 8 (polish)
is open.

## Key Directories

- `app/Journal/` — SwiftUI app: views, queue/service, SwiftData models,
  `prompts.txt`, entitlements. **All product code lives here.**
- `app/Camera/` — `CameraPicker` (`UIImagePickerController` → JPEG `Data`),
  compiled only where UIKit exists (macOS has library-import only).
- `docs/` — living `plan.md` and `bugs.md` (see Testing & QA).

## Development Commands

Build/run (Mac with Apple Silicon + Xcode 27+); no model download needed:

```bash
open app/Journal.xcodeproj   # scheme "Journal", ⌘R
# CLI equivalent:
xcodebuild -project app/Journal.xcodeproj -scheme Journal build
```

Destination: iOS 27+ device (Apple Intelligence required for transcription) or
My Mac (macOS 27+); set your development team under Signing & Capabilities on
first build. macOS currently supports library import only — the camera UI is
iOS/visionOS-only and gated behind `#if canImport(UIKit)`.

## Code Conventions & Common Patterns

- **State**: Observation framework — `@MainActor @Observable` classes created in
  `JournalApp`, injected once with `.environment(...)`, read with
  `@Environment(Type.self)`. Views hold local state in `@State`; shared forms
  take `@Binding` (see `PageReviewView`).
- **Concurrency**: service methods are `static` `async throws` on a
  `@MainActor` namespace; the queue is serial by design (single `drainTask`).
  Each pass creates its own `LanguageModelSession` — no shared session state,
  so parallel generation wouldn't race.
- **Error handling**: `throws` with `NSError(domain: "JournalApp", code: …)`;
  job failures surface as `JobPhase.failed` + banner row, never crashes.
  `ensureAppleIntelligence()` gates both passes — on non-Apple-Intelligence
  devices every job fails with the availability message; there is no fallback
  engine.
- **Model errors are thrown**: `LanguageModelSession.respond` is a throwing
  API; failures propagate out of `transcribePage`/`segmentPageTranscription`
  into the queue's catch. There is no string-smuggling error channel.
- **Prompts are config**: behavior tweaks usually mean editing
  `app/Journal/prompts.txt` (`=== SECTION ===` headers, `{transcription}`
  placeholder, `[illegible]` marker), not Swift. Guided generation
  (`SegmentedPage`) enforces the output shape, so the prompt carries semantics
  only. Date-line ownership is load-bearing: a date heads the text BELOW it;
  text before the first date line is its own undated entry.
- **Navigation**: enum-driven routing (`PageSource` + `.navigationDestination(item:)`),
  one `NavigationStack` at root.
- **Naming**: standard Swift — UpperCamelCase types/files, lowerCamelCase
  members; `// MARK: -` sections where they help.

## Important Files

|File|Why it matters|
|---|---|
|`app/Journal/JournalApp.swift`|Entry point: DI + SwiftData container|
|`app/Journal/TranscriptionService.swift`|The two-call Foundation Models pipeline + guided-generation types + date inference — most bug-prone area|
|`app/Journal/TranscriptionQueue.swift`|Serial job lifecycle (enqueue/drain/cancel/auto-save)|
|`app/Journal/prompts.txt`|Runtime prompts; editing it changes transcription quality|
|`app/Journal.xcodeproj/project.pbxproj`|Single app target `Journal` (objectVersion 77, folder-synced groups: `Journal`, `Camera`); zero SPM packages|
|`docs/plan.md`, `docs/bugs.md`|Living architecture plan and bug tracker|

## Runtime/Tooling Preferences

- **Host**: macOS on Apple Silicon; Xcode 27+ (project `objectVersion 77`),
  Swift 5. Multi-platform target: iOS 27 / macOS 27 / visionOS 27.
- **Dependencies**: none — the Foundation Models framework is part of the OS
  SDK. The project has zero SwiftPM packages; don't add other package
  managers.
- **Model files**: the app ships no weights (the engine is the OS's Apple
  Intelligence model). Code is licensed under `LICENSE`.
- **Sandbox**: the app is sandboxed with camera, user-selected read-only files,
  network client, and increased-memory entitlements — widen deliberately.
  Foundation Models needs no entitlement.

## Testing & QA

- **Unit tests (macOS-runnable).** A `JournalTests` unit-test target (scheme
  "Journal", macOS destination) covers the pure logic: segmentation date
  inference (`TranscriptionService.inferDates`/`pageDate`), `CropSheet`
  geometry, and `PageImageOps` pixel math. Run:

  ```bash
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
    xcodebuild test -project app/Journal.xcodeproj -scheme Journal \
    -destination 'platform=macOS' -allowProvisioningUpdates
  ```

  Tests use Swift Testing (`#expect`). The two Foundation Models passes are
  NOT covered — they need a real Apple-Intelligence device.
- No CI. Beyond the unit suite, QA is manual: every implementation step in
  `docs/plan.md` carries a verification checklist; `docs/bugs.md` is the
  regression list (worked top to bottom). Its pre-2026-11 entries describe
  the retired MLX engine and were closed by the Foundation Models swap;
  verify a listed bug still reproduces before "fixing" it.
- **Verify pipeline changes end-to-end**: build, run a real page image through
  capture → transcribe → segment → save, and inspect the parsed entries and
  `needsReview` flags in `EntryListView`. A compiling build is not proof here.
  Requires a device with Apple Intelligence enabled — simulators are not
  eligible.
