# Journal: On-device handwritten journal transcription and search

An iOS/macOS app that turns photos of handwritten journal pages into searchable
text. Photograph or import one or more pages, and Apple's on-device model
transcribes the handwriting; a second model pass splits each transcription
into individual dated entries. Entries and their source images are stored
locally with SwiftData, so you can browse and search your journal later — all
privately, with no data leaving the device.

The transcription engine is **Apple Intelligence (Foundation Models)** — the
system language model, with image understanding for page photos and guided
generation for structured segmentation. Nothing to download: the model ships
with the OS.

## How it works

1. **Capture** — photograph one or more journal pages, or import them from
   Photos. Each batch is queued and transcribed in the background while a
   banner shows progress.
2. **Transcribe** — the on-device model reads each page verbatim; unreadable
   words are marked `[illegible]`.
3. **Segment** — a second text-only model pass splits the transcription into
   individual entries and assigns each a date (dates may be inferred from the
   page and flagged for review).
4. **Store** — entries are saved together with the source image in a local
   SwiftData store.
5. **Search** — browse entries newest-first and full-text search past entries;
   entries with inferred dates are marked with a red border for review.
6. **Pages** — browse captured pages, view a page full-screen with pinch zoom,
   and re-transcribe a page after editing.

## Status

The journal flow is implemented end-to-end on Apple Intelligence: multi-page
capture/import, on-device transcription and segmentation via Foundation Models,
a serial transcription queue with progress banner, browse/search over saved
entries, page browsing, and re-transcription. Polish remains — see
[`docs/plan.md`](docs/plan.md) for step status and [`AGENTS.md`](AGENTS.md)
for the codebase structure.

## Getting Started

The app uses the built-in Apple Intelligence model. You need a Mac (Apple
Silicon) with Xcode to build it.

### Requirements

- A device that supports Apple Intelligence (Apple Silicon Mac, or iPhone
  15 Pro or newer) with Apple Intelligence enabled in System Settings /
  Settings. Without it, transcription jobs fail with an availability message.
- Xcode 27 or newer; the app targets iOS 27 / macOS 27 / visionOS 27.

### Build and run

```bash
open app/Journal.xcodeproj
```

Select the `Journal` target and a destination (iOS device, or My Mac on
macOS 27+), set your development team under Signing & Capabilities, then `⌘R`.
No model download is needed — the engine is part of the OS.

## Acknowledgements
Our codebase is built using multiple opensource contributions, please see [ACKNOWLEDGEMENTS](ACKNOWLEDGEMENTS) for more details.

## License
Please check out the repository [LICENSE](LICENSE) before using the provided code.
