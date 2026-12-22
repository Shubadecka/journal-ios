# Implementation Plan: Journal Transcription App

> **Status note:** This is the original design document from the fork of Apple's
> FastVLM demo. The app now runs on Apple Intelligence (Foundation Models) and
> lives in `app/Journal/` (project `app/Journal.xcodeproj`). The design below is
> largely implemented; where this document conflicts with the code, the code in
> `app/Journal/` and `AGENTS.md` wins.

## What we're building

An iOS/macOS/visionOS app that transcribes handwritten journal pages using
Apple Intelligence (the on-device system language model, via the Foundation
Models framework), then separates the transcription into individual entries
that you can search and browse later. Everything runs on-device — no server,
no data leaves the device.

This started as a fork of Apple's FastVLM demo app (a live-camera VLM chat).
We repurposed its workflow into capture → transcribe → segment → review →
save → search; the FastVLM/MLX engine and the Python training stack have
since been removed.

---

## The data model

Think of this like defining ORM models in SQLAlchemy or Django. SwiftData
(Apple's modern persistence framework) lets you decorate a class with `@Model`
and it automatically creates the database table, handles inserts/queries, and
syncs with SwiftUI views.

Create a new file: `app/Journal/JournalModels.swift`

```swift
import Foundation
import SwiftData

// Like a SQLAlchemy model. @Model tells SwiftData to persist instances.
// "class" not "struct" — SwiftData requires reference types (more on that below).

@Model
class JournalPage {
    @Attribute(.unique) var id: UUID
    var imageData: Data          // the captured/uploaded photo, stored as binary
    var firstEntryDate: Date     // page date: first detected entry date (or fallback)
    var fullTranscription: String  // raw model output for the whole page
    var transcriptionError: String? // set when transcription failed; nil = clean
    var createdAt: Date
    var updatedAt: Date

    // One page has many entries. Inverse relationship.
    @Relationship(deleteRule: .cascade, inverse: \JournalEntry.pages)
    var entries: [JournalEntry] = []

    init(imageData: Data, firstEntryDate: Date) {
        self.id = UUID()
        self.imageData = imageData
        self.firstEntryDate = firstEntryDate
        self.fullTranscription = ""
        self.transcriptionError = nil
        self.createdAt = Date()
        self.updatedAt = Date()
    }
}

@Model
class JournalEntry {
    @Attribute(.unique) var id: UUID
    var text: String
    var date: Date               // extracted from the text by the model,
                                 // falls back to the page's firstEntryDate
    var orderInPage: Int         // position within the source page (0, 1, 2...)
    var needsReview: Bool        // true when the date was inferred, not parsed
                                 // from the model output → red border in the list

    // Many-to-many: an entry can span multiple pages (continues onto next page).
    // This is how we link entries back to their source page(s).
    var pages: [JournalPage] = []

    init(text: String, date: Date, orderInPage: Int, needsReview: Bool = false) {
        self.id = UUID()
        self.text = text
        self.date = date
        self.orderInPage = orderInPage
        self.needsReview = needsReview
    }
}
```

### Why `class` not `struct`?

Swift has two main ways to define a type:
- **`struct`** (value type) — like a Python tuple or a JS primitive. When you
  assign it to a new variable, it's *copied*. Most SwiftUI views are structs.
- **`class`** (reference type) — like a Python object or a JS object. When you
  assign it, you pass a *reference* to the same instance. SwiftData models must
  be classes because the database needs to track a single canonical instance.

### Setting up the database container

In `app/Journal/JournalApp.swift`, you tell the app about the models and
inject the transcription queue:

```swift
@main
struct JournalApp: App {
    @State private var transcriptionQueue = TranscriptionQueue()

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        // This is like telling SQLAlchemy's create_all() which tables to manage.
        // modelContainer creates/opens a SQLite database under the hood.
        .modelContainer(for: [JournalPage.self, JournalEntry.self])
        .environment(transcriptionQueue)
    }
}
```

One line, and every view in the app can now read/write `JournalPage` and
`JournalEntry` objects.

---

## The transcription pipeline

The core flow is two model calls per page, both served by Apple's on-device
system model through the **Foundation Models** framework (no bundled weights,
no MLX, nothing to download before building):

```
Page image ──Call 1──▶ full transcription ──Call 2──▶ separated entries + dates
   (image→text)                               (text→text)
```

### Availability gate

`TranscriptionService.ensureAppleIntelligence()` runs first in both passes:

```swift
guard case .available = SystemLanguageModel.default.availability else {
    throw NSError(domain: "JournalApp", code: 2, userInfo: [
        NSLocalizedDescriptionKey:
            "Apple Intelligence is unavailable: \(SystemLanguageModel.default.availability)",
    ])
}
```

If the device doesn't run Apple Intelligence, every job fails at the banner
with this message — there is no fallback engine, by design. All inference stays
on-device; Private Cloud Compute is deliberately not used.

### Call 1: transcription (`transcribePage`)

A fresh `LanguageModelSession` per call (no shared transcript, so context never
grows across pages), the transcription prompt from `prompts.txt`, and the page
image attached directly — the framework handles scaling and color conversion:

```swift
let session = LanguageModelSession()
let response = try await session.respond {
    prompts.transcription
    Attachment(image)   // CIImage in, framework converts
}
return response.content
```

The queue already decodes page JPEGs with
`CIImage(data:, options: [.applyOrientationProperty: true])`, so EXIF rotation
is handled before the attachment is built.

### Call 2: segmentation (`segmentPageTranscription`)

Text-only. The `{transcription}` placeholder in the segmentation prompt is
filled in, then guided generation returns a typed value instead of freeform
JSON:

```swift
let response = try await session.respond(
    to: filledPrompt,
    generating: SegmentedPage.self)
```

`SegmentedPage`/`SegmentedEntry` are `@Generable` structs with `@Guide`
descriptions in `TranscriptionService.swift`; the schema is derived from them,
so malformed-model-output bugs (fence stripping, bracket slicing) cannot occur
— the model is constrained to the shape at generation time. `date` comes back
as `YYYY-MM-DD` or an empty string; `parseDate` maps anything unparseable to
`nil`, and `inferDates` fills missing dates (first entry falls back to the
page date, later entries to previous date + 1 day) and sets
`needsReview == true` for inferred ones.

### The prompts

Both prompts live in `app/Journal/prompts.txt` so you can edit them
without touching code. The file has two `=== … ===` sections:
**TRANSCRIPTION PROMPT** (sent with the image) and **ENTRY SEGMENTATION
PROMPT** (sent with the transcription text injected at `{transcription}`).
Because guided generation enforces the output shape, the segmentation prompt
carries semantics only: how to split entries, that a date line heads the text
below it, `YYYY-MM-DD` formatting, empty string for undated entries, and
1-indexed sequential `orderInPage`.

> **Gotcha that surfaced in testing:** the model initially paired each date
> with the *preceding* paragraph. The rule "a date line belongs to ALL text
> between it and the next date line; text before the first date line is its
> own undated entry" fixed the pairing. If you touch the prompt, re-run the
> segmentation probe with an undated-first-entry page.

---

## UI screens

The demo's `ContentView.swift` live-camera chat has been removed. The app is a
multi-screen shell. Here's the screen map:

```
App root (JournalApp → RootView)
├── RootView             ← shell: banner on top, bottom bar with Entries / Pages /
│                          + (New) / Settings, one NavigationStack per tab
├── TranscriptionBanner  ← queue status row; expands inline for job details
├── EntryListView        ← main screen: browse + search entries (plus "View Entries"
│   │                      drill-in from a page)
│   └── EntryDetailView  ← entry detail/edit: date + text editing, Save, delete,
│                          "View Source Page" (zoomable sheet) / "Go to Page"
├── ImportView / CaptureView ← New-page sheets: PhotosPicker (up to 10) / camera;
│   └── PageReviewView   ← swipeable multi-page verification: Rotate / Crop / Undo /
│                          Remove, then Transcribe All → enqueue & dismiss
├── TranscriptionQueue   ← serial background pipeline:
│                          transcribe → segment → parse → auto-save to SwiftData
├── PageView             ← browse captured pages (thumbnails + date + status)
│   └── PageDetailView   ← page image; failed pages show the error here;
│                          "Re-transcribe" button; edit page date; "View Entries"
└── SettingsView         ← engine availability, library stats, version, about
```

### Screen 1: EntryListView (main browse/search)

File: `app/Journal/EntryListView.swift`

```swift
import SwiftUI
import SwiftData

struct EntryListView: View {
    // @Query is like a reactive database query. It auto-updates the view
    // whenever entries are added/modified/deleted. Think of it as a live
    // SELECT that re-runs when the database changes.
    @Query(sort: \JournalEntry.date, order: .reverse) var entries: [JournalEntry]

    @State private var searchText = ""

    // Computed property — like a Python @property. Recalculated each render.
    var filteredEntries: [JournalEntry] {
        if searchText.isEmpty {
            return entries
        }
        // localizedStandardContains = case-insensitive, locale-aware substring match.
        // Like Python: searchText.lower() in entry.text.lower()
        return entries.filter { $0.text.localizedStandardContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            List(filteredEntries) { entry in
                VStack(alignment: .leading) {
                    Text(entry.date, style: .date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(entry.text)
                        .lineLimit(3)       // preview, tap to expand
                }
            }
            .searchable(text: $searchText)   // adds a search bar
            .navigationTitle("Journal")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    // NavigationLink pushes a new screen, like a router in a JS SPA.
                    NavigationLink {
                        CaptureView()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
    }
}
```

### Screen 2: CaptureView / ImportView (photo intake)

Files: `app/Journal/CaptureView.swift`, `app/Journal/ImportView.swift`,
`app/Journal/PageReviewView.swift`, `app/Camera/CameraPicker.swift`

The design evolved: instead of a single-photo CaptureView with a date picker,
`RootView`'s New menu opens either `ImportView` (PhotosPicker, up to 10 photos)
or `CaptureView` (`CameraPicker`, UIKit only). Both append `PageDraft`s and end
in `PageReviewView`, where pages can be rotated, cropped, undone, or removed
before "Transcribe All" enqueues one job per page and dismisses. There is no
entry-date picker anymore: undated entries fall back to the enqueue date and
are flagged `needsReview`.

The code sketch below is the original single-photo idea, kept for reference.

```swift
import SwiftUI
import PhotosUI     // for PhotosPicker
import SwiftData

struct CaptureView: View {
    @Environment(\.modelContext) private var modelContext  // like a DB session
    @Environment(\.dismiss) private var dismiss            // close this screen

    @State private var capturedImage: Data?
    @State private var firstEntryDate = Date()

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                // Photo preview or placeholder
                if let imageData = capturedImage,
                   let uiImage = UIImage(data: imageData) {  // UIImage on iOS
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 400)
                } else {
                    Rectangle()
                        .fill(.secondary)
                        .frame(height: 400)
                        .overlay(Text("Capture or import a photo"))
                }

                // Date picker — native SwiftUI component
                DatePicker("Date of first entry", selection: $firstEntryDate,
                           displayedComponents: .date)

                // Import from photo library
                PhotosPicker(selection: $photosPickerItem, matching: .images) {
                    Label("Import from Photos", systemImage: "photo.on.rectangle")
                }

                Button("Transcribe") {
                    // Enqueue for background transcription and close immediately —
                    // the user is never blocked waiting on the model.
                    guard let imageData = capturedImage else { return }
                    queue.enqueue(imageData: imageData, firstEntryDate: firstEntryDate)
                    dismiss()
                }
                .disabled(capturedImage == nil)
            }
            .navigationTitle("New Page")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
```

> **Platform difference:** `UIImage` is iOS-only. On macOS use AppKit
> (`NSBitmapImageRep`, as `PageImageOps.jpegData` does). Use
> `#if canImport(UIKit)` / `#if os(iOS)` / `#if os(macOS)`; the camera UI is
> UIKit-only.

### Screen 3: TranscriptionQueue (serial background pipeline)

File: `app/Journal/TranscriptionQueue.swift`

There is no transcription progress screen. Jobs run in the background while
the user keeps browsing. `TranscriptionQueue` is a `@MainActor @Observable`
class, instantiated once in `JournalApp` and injected via `.environment`.

Jobs drain **serially** — deliberate: one model job at a time keeps entry
ordering and the banner's progress simple (the Foundation Models engine could
run concurrent sessions, but nothing needs that).

```swift
enum JobPhase: Equatable {
    case queued, transcribing, segmenting
    case done
    case failed(String)
}

struct TranscriptionJob: Identifiable {
    let id = UUID()
    let imageData: Data
    let fallbackDate: Date        // anchors undated-entry inference
    var phase: JobPhase
    // Set ⇒ drain updates this page instead of inserting a new one
    var existingPage: JournalPage?
}

@MainActor
@Observable
class TranscriptionQueue {
    var jobs: [TranscriptionJob] = []

    // ⚠️ IN-MEMORY ONLY — READ BEFORE RELYING ON THIS:
    // Force-quitting the app, iOS reclaiming memory, or the app being
    // suspended mid-job DELETES ALL IN-PROGRESS IMAGES AND TEXT. Nothing
    // is persisted until a job finishes and auto-saves its entries to
    // SwiftData. Accepted tradeoff: simplicity over resume support.

    func enqueue(imageData: Data, fallbackDate: Date, modelContext: ModelContext) {
        jobs.append(TranscriptionJob(
            imageData: imageData, fallbackDate: fallbackDate, phase: .queued))
        startDrainingIfNeeded(modelContext: modelContext)   // one Task drains serially
    }

    func cancelQueued(_ id: UUID) {
        // Removes .queued jobs only. The ACTIVE job cannot be cancelled —
        // it runs to completion.
    }

    func retranscribe(page: JournalPage, modelContext: ModelContext) {
        // Re-runs an existing page. The job carries the page reference, so
        // the drain loop UPDATES it instead of inserting a new one.
        jobs.append(TranscriptionJob(
            imageData: page.imageData, fallbackDate: page.firstEntryDate,
            phase: .queued, existingPage: page))
        startDrainingIfNeeded(modelContext: modelContext)
    }
}
```

The drain loop per job: resolves/creates the `JournalPage` first (so PageView
can show a spinner) → `transcribePage(image)` → `segmentPageTranscription(text,
pageDate)` → insert `JournalEntry` records into `modelContext`, then mark the
job `.done`. On a successful re-run it replaces the page's exclusive entries
and updates `fullTranscription` / `firstEntryDate`. Failures save the page —
image + date + error message in `transcriptionError` — so a failed capture is
never lost (see "PageView & re-transcription" below).

**Auto-save + review flags.** Because saving is automatic, review is deferred
instead of blocking:

- `JournalEntry.needsReview = true` when the date was *inferred* rather than
  explicitly parsed — "DATE: none" lines, and entries inheriting a date from
  the previous entry or the page's `firstEntryDate`.
- Explicitly dated entries save clean.
- Nothing is ever held back waiting for the user — the queue never stops.

### Screen 4: TranscriptionBanner (queue status, pinned above everything)

File: `app/Journal/TranscriptionBanner.swift`

An inline banner pinned above all tab content as a plain VStack row in
`RootView.swift` (zero-height when idle) — it sits above **every** screen, not
inside `EntryListView`. (It is deliberately not a bottom `safeAreaInset`: on
iOS 27 the inset's expanded safe area doesn't reach pushed NavigationStack
content.)

- Collapsed: one line, e.g. `Transcribing page 2 of 3…`, or a status line
  (`2 queued · 1 failed`, `Done`). Hidden entirely when `jobs.isEmpty`.
- Tap toggles expansion in place: per-job rows (thumbnail, page date, phase,
  ✕ on queued rows; ✕ to dismiss failed rows).
- Done jobs flash briefly (removed automatically ~2s after completing).
- Failed rows show in red until dismissed with the ✕; the page's error also
  lives in `transcriptionError` (PageView red border, PageDetailView message).
- Reads `TranscriptionQueue` from the environment; `@Observable` makes UI
  updates automatic as phases change.

### PageView & re-transcription

Files: `app/Journal/PageView.swift`, `app/Journal/PageDetailView.swift`

**Failure display.** When a job fails, the queue saves the page — image +
`firstEntryDate`, empty `fullTranscription`, `transcriptionError` set — instead
of dropping it:

- `PageView` (a tab in the bottom bar) lists captured pages as thumbnails
  with dates.
- Page state is **derived, no status enum**: `transcriptionError != nil` →
  failed; `fullTranscription.isEmpty` → pending; else done.
- A failed page's thumbnail gets a red border — same stroke-overlay technique
  as the `needsReview` rows in EntryListView.
- A job currently running for a page is visible via `queue.jobs` — show a
  spinner on that page's row.
- Tapping a page (failed or not) opens `PageDetailView`: the full page image,
  the error message when failed, and a **Re-transcribe** button at the bottom
  of the screen.

**Re-transcription (any page, not just failed ones).** The button calls
`queue.retranscribe(page:)`:

- `TranscriptionJob` gains `var existingPage: JournalPage?`. When present, the
  drain loop **updates** that page — sets `fullTranscription`, clears
  `transcriptionError` — instead of inserting a new one.
- **Old entries are deleted only after the new transcription succeeds.**
  If the re-run fails, the page keeps its old entries and gets a fresh error.
  Deleting upfront would lose good data on a failed re-run — worse than
  showing stale text.
- **Deletion rule:** remove `JournalEntry` objects whose `pages` contains ONLY
  this page (`entry.pages.count == 1`). Entries shared with other pages
  (cross-page continuations) are left untouched, link included — their stale
  page-side text is accepted for now.
- Re-created entries follow the normal rules: explicit dates save clean,
  inferred dates get `needsReview = true` (red border).
- Guard: if a job for the same page is already queued/running, the
  Re-transcribe button is disabled (derived from `queue.jobs`).

Failed banner rows stay in the banner until dismissed with the ✕; done rows
auto-drop after ~2s.

### Reviewing flagged entries (red border in EntryListView)

Entries auto-save, so review happens whenever the user feels like it:

- `EntryListView` shows a red "Needs Review" capsule badge on rows whose
  `entry.needsReview == true`.
- Tapping an entry opens `EntryDetailView`, where its date and text can be
  edited (draft state; Save writes to SwiftData and clears `needsReview`).
- `@Query` auto-refreshes when SwiftData changes, so freshly saved entries
  — flagged or not — just appear in the list.

### Wiring it all together

`app/Journal/JournalApp.swift` sets `RootView` as the window content, injects
the queue once, and attaches the SwiftData container:

```swift
@main
struct JournalApp: App {
    @State private var transcriptionQueue = TranscriptionQueue()

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(for: [JournalPage.self, JournalEntry.self])
        .environment(transcriptionQueue)
    }
}
```

`RootView` puts `TranscriptionBanner` at the top, the per-tab
`NavigationStack`s in the middle (Entries / Pages / Settings), and the
`BottomBar` (tabs + New menu) below. The old `ContentView.swift` live-camera
demo, the vendored FastVLM framework, and the Python training stack have all
been removed from the project.

---

## Implementation order

Work top-down through these steps. Each step builds on the previous one, and
each is independently testable. Steps 1–7 are implemented; Step 8 is partially
done.

### Step 1: SwiftData models + container (no UI, no model) — Done

- Create `app/Journal/JournalModels.swift` with `JournalPage` and
  `JournalEntry` (code above).
- Add `.modelContainer(for:)` to `JournalApp.swift`.
- **Test:** Build the app. It should compile and launch with an empty database.
  No UI changes yet — just confirm it runs.

### Step 2: EntryListView (read-only browse, no entries yet) — Done

- Create `app/Journal/EntryListView.swift`.
- Set it as the root view in `JournalApp.swift`.
- **Test:** Build and run. You should see an empty list with a search bar and
  a "+" button. The "+" button doesn't go anywhere yet.

### Step 3: TranscriptionService (model calls, no UI) — Done

- Create `app/Journal/TranscriptionService.swift`.
- Add `prompts.txt` to Copy Bundle Resources in Xcode.
- **Test:** Hardcode a test image path, call `transcribe` and `segment`,
  print the result. You can do this in a temporary button on EntryListView:
  `print(await service.transcribe(image: testImage))`.

### Step 4: CaptureView (photo + date input) — Done (evolved into ImportView/CaptureView + PageReviewView)

- Create `app/Journal/CaptureView.swift`.
- Wire the "+" button in EntryListView to navigate to CaptureView.
- The "Transcribe" button calls `queue.enqueue(...)` and dismisses — the
  transcription doesn't run yet (the queue is next).

### Step 5: TranscriptionQueue (the background pipeline) — Done

- Create `app/Journal/TranscriptionQueue.swift`.
- Inject it via `.environment(TranscriptionQueue())` in `JournalApp.swift`.
- The drain loop calls `TranscriptionService.transcribe` then `.segment`,
  then inserts `JournalPage` + `JournalEntry` records (with `needsReview`
  flags) into `modelContext`.
- **Test:** Capture a photo of a handwritten page, tap Transcribe, and
  immediately navigate back to the list. The queue drains in the background;
  entries appear when done. Verify `needsReview` is true only for entries
  with inferred ("DATE: none" / inherited) dates.

### Step 6: TranscriptionBanner + needs-review editing (close the loop) — Done

- Create `app/Journal/TranscriptionBanner.swift`; pin it with
  `.safeAreaInset(edge: .top)` at the app root so it sits above every screen.
- Draw a red border on `needsReview` rows in `EntryListView`; tapping a
  flagged entry opens the edit view (inline DatePicker, TextEditor,
  merge-with-next — reuse the old ReviewView editing code).
- **Test:** Transcribe two pages back to back — the banner shows the queue
  draining on every screen. Flagged entries show the red border; editing a
  flagged entry's date clears the flag. Search for a word in the
  transcription to confirm search works.

### Step 7: PageView + re-transcription — Done

- Add `transcriptionError: String?` to `JournalPage` (optional property —
  SwiftData lightweight-migrates it, no DB wipe needed).
- Switch the queue's failure path to save the page (image + date + error).
- Create `PageView.swift` (+ toolbar entry point in EntryListView) and
  `PageDetailView.swift` with the Re-transcribe button.
- Teach the queue to update an existing page (`existingPage` on the job) and
  to delete page-exclusive entries after a successful re-run.
- **Test:** transcribe a blank/garbage image to force a failure — the page
  appears in PageView with a red border and the error on tap. Then
  re-transcribe a good page: its page-exclusive entries disappear and new
  ones appear; an entry shared with another page survives untouched.

### Step 8: Polish — Partial

- Empty states ("No entries yet — capture your first page!")
- Error handling (model fails to load, transcription is garbage, etc.)
- Date formatting in the list
- Image viewing (tap an entry to see its source page image)
- Delete entries/pages

**Beyond the original plan (implemented):** `PageDraft` / `PageReviewView` /
`CropSheet` (multi-photo verification with rotate / crop / undo), `ImportView`,
`EntryDetailView`, `ZoomablePageImageView`, `SettingsView`, bottom-bar tab
navigation with per-tab `NavigationStack`s, the Entries page-filter drill-in,
the unsaved-changes gate, and the `JournalTests` Swift Testing suite.

---

## Swift concepts cheat sheet (for a Python/JS developer)

| Swift | Python equivalent | JS equivalent | Notes |
|---|---|---|---|
| `struct` | tuple / dataclass (immutable) | object (value-copy semantics) | Value type — copied on assignment. Most SwiftUI views are structs. |
| `class` | class | class | Reference type — shared reference. SwiftData models must be classes. |
| `@State` | React `useState` | React `useState` | Local view state. Mutating it triggers re-render. |
| `@Observable` | `@property` + observer | Vue reactivity / MobX | Class whose property changes notify observers. |
| `@Binding` | callback ref | controlled component props | Two-way binding to parent's `@State`. |
| `@Query` | reactive SQLAlchemy query | live query / subscription | Auto-updates view when SwiftData changes. |
| `@Environment` | React Context | React Context | Dependency injection — access shared objects like `modelContext`. |
| `@Environment(\.dismiss)` | router.back() | navigation.goBack() | Close the current sheet/navigation. |
| `some View` | — | — | "some type that conforms to View protocol" — like a generic return type. Don't overthink it. |
| `async`/`await` | `async`/`await` | `async`/`await` | Same concept. |
| `Task { }` | `asyncio.create_task()` | `new Promise()` | Launch async work. Cancelled when the view disappears (if in `.task`). |
| `AsyncStream` | async generator (`async yield`) | Observable / async iterable | Not used anymore — the camera is a UIKit picker, not a frame stream. |
| `.task { }` | `useEffect(() => {...}, [])` | `useEffect` | Runs async code when a view appears. |
| `#if os(iOS)` | — | — | Compile-time conditional. Not runtime — the other branch isn't even compiled. |
| `Protocol` | ABC / interface | TypeScript interface | A contract a type can conform to. |
| `@Model` | SQLAlchemy `@declarative_base` | ORM model decorator | SwiftData persistence marker. |
| `modelContext` | DB session | DB connection/transaction | Insert/fetch/delete objects through this. |

### Common patterns you'll see in this codebase

**Property wrappers (`@` prefix):** These are decorators that add behavior to a
property. `@State`, `@Binding`, `@Query`, `@Observable` — they look weird at
first but they're just Swift's way of saying "this property has special
behavior" (like Python decorators on methods).

**`$variable` prefix:** When you see `$searchText`, it means "a binding to
this state" — a two-way reference. You pass `$searchText` to a text field so
the field can both read and write the value. Without `$`, you'd only pass the
current value (read-only).

**`some View`:** Every SwiftUI view's `body` returns `some View`. Think of it
as "a specific type that conforms to the View protocol, but I don't want to
write out the exact type." It's the compiler's job to figure it out. Just
return your view hierarchy and don't worry about the return type.

**`ForEach` + `List`:** Like mapping over an array in React (`items.map(...)`)
but for native lists. SwiftUI handles scrolling, selection, and swipe-to-delete
for free.

---

## Key files reference

| File | Role | Status |
|---|---|---|
| `app/Journal/JournalApp.swift` | App entry point — SwiftData container + TranscriptionQueue injection; root `RootView` | Done |
| `app/Journal/RootView.swift` | Bottom-bar shell: per-tab NavigationStacks, banner row, new-page sheets, unsaved-changes gate | Done |
| `app/Journal/SettingsView.swift` | Apple Intelligence status, library stats, version, About | Done |
| `app/Journal/prompts.txt` | Transcription + segmentation prompts | Done |
| `app/Journal/JournalModels.swift` | SwiftData models (+ `transcriptionError` failure state on pages) | Done |
| `app/Journal/TranscriptionService.swift` | Two-call pipeline (Foundation Models: image attachment + guided generation) + date inference | Done |
| `app/Journal/TranscriptionQueue.swift` | Serial background job queue: transcribe → segment → auto-save. **In-memory only — app kill deletes all in-progress images/text.** | Done |
| `app/Journal/TranscriptionBanner.swift` | Inline queue banner pinned above every screen | Done |
| `app/Journal/EntryListView.swift` | Browse + search entries; Needs Review badge on flagged rows; page filter | Done |
| `app/Journal/EntryDetailView.swift` | Entry detail/edit: drafts, Save, delete, "View Source Page", "Go to Page" | Done |
| `app/Journal/CaptureView.swift` | Camera capture sheet (UIKit only); appends drafts | Done |
| `app/Journal/ImportView.swift` | Photos import sheet (PhotosPicker, up to 10) | Done |
| `app/Journal/PageReviewView.swift` | Multi-page verification/edit screen shared by Import/Capture | Done |
| `app/Journal/PageDraft.swift` | PageDraft + PageImageOps (rotate/crop/JPEG) + pageThumbnail | Done |
| `app/Journal/CropSheet.swift` | Free-form crop popup + pure geometry helpers | Done |
| `app/Journal/PageView.swift` | Browse pages (thumbnails); derived state, spinner for in-flight jobs | Done |
| `app/Journal/PageDetailView.swift` | Page image + error; Re-transcribe button; edit page date; "View Entries" | Done |
| `app/Journal/ZoomablePageImageView.swift` | Pinch-zoom page image sheet | Done |
| `app/Camera/CameraPicker.swift` | UIImagePickerController wrapper (UIKit only) | Done |
| `app/JournalTests/` | Swift Testing suites: TranscriptionService, PageImageOps, CropSheetGeometry | Done |

---

## Decisions summary

| Decision | Choice |
|---|---|
| Storage | SwiftData (`@Model` classes, SQLite under the hood) |
| Capture | Multi-page batches: Import (up to 10) and camera appends, one photo per page; `PageReviewView` edits before Transcribe All |
| Search | `localizedStandardContains` on entry text + date-sorted browse; SQLite FTS5 later if needed |
| Platform | iOS + macOS + visionOS (universal; `#if canImport(UIKit)` / `#if os(iOS)` / `#if os(macOS)`) |
| Cross-page entries | Many-to-many `pages` schema; merging an entry across pages is still future work |
| Entry dating | Model extracts dates during segmentation; undated entries infer page date / previous + 1 day and set `needsReview`; page date = first detected date |
| Segmentation | Second model call (text-only, Foundation Models guided generation into `SegmentedPage`) using the segmentation prompt |
| Prompts | `app/Journal/prompts.txt` — editable, loaded at runtime via `Bundle.main` |
| Transcription | Backgrounded serial queue (`TranscriptionQueue`) — no progress screen; user never waits on the model |
| Job persistence | In-memory only: killing the app deletes all in-progress images and text; finished results auto-save to SwiftData |
| Review | Auto-save + `needsReview` flag on inferred dates; Needs Review badge in EntryListView; edit on tap, never blocking |
| Cancel | Queued jobs cancellable from the banner; the active job runs to completion |
| Failure handling | Failed job saves the page (image + `transcriptionError`); red border in PageView, error in the detail view |
| Re-transcription | Button in PageDetailView; updates the existing page; entries exclusive to that page are deleted only after the new run succeeds |

---

## Open questions to resolve during implementation

1. **Text-only VLM call:** ~~Does `UserInput(images: [])` work cleanly with
   FastVLM, or does the model require an image token?~~ Resolved 2026-10: the
   engine is now Foundation Models; Call 2 is a plain text prompt with guided
   generation, no image-token concerns exist.

2. **Token streaming in the banner:** ~~`FastVLMModel.generate` streams tokens
   into `model.output` live.~~ Resolved 2026-10: FastVLMModel is deleted; the
   Foundation Models session returns complete responses. The banner shows
   phase + queue position. Optional polish: partial/streaming responses while a
   job is transcribing (`session.streamResponse`).

3. **Image storage size:** Storing full-resolution photos as `Data` in SwiftData
   works but can bloat the database. Consider downsampling before storage, or
   storing images as files in the app's Documents directory and keeping only a
   path reference in SwiftData. Still open: pages store full-resolution
   `imageData` in SwiftData.

4. **macOS photo import:** `PhotosPicker` works on both platforms, but macOS
   also benefits from drag-and-drop file import. Consider adding a
   `.fileImporter` modifier for Mac. Still open — PhotosPicker only. Low
   priority.

5. **Multiple pages per upload session:** ~~The plan assumes one page at a
   time.~~ Resolved: `ImportView` (up to 10) and `CaptureView` (appends
   captures) both go through `PageReviewView`, and "Transcribe All" enqueues
   one job per page. Cross-page entry merging remains future work.

6. **Re-transcription vs. cross-page entries:** An entry spanning pages A+B
   keeps its stale page-A content after A is re-transcribed (deletion rule
   only covers entries exclusive to the page). A future refinement could
   re-link the new A-side text into the shared entry instead of leaving the
   stale version in place.
