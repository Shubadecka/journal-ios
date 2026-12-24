import Foundation
import CoreImage
import FoundationModels
import VisionKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// Which engine performs the image → text step. Everything downstream —
// segmentation, date inference, needsReview, persistence — is shared and
// always runs on Apple Intelligence; the method only swaps the OCR step.
// .dualEngine runs both OCR engines and adds an Apple Intelligence merge
// pass that compares the two transcripts before segmentation.
enum TranscriptionMethod: String, CaseIterable, Identifiable {
    case appleIntelligence
    case visionKit
    case dualEngine

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleIntelligence: "Apple Intelligence"
        case .visionKit: "Live Text (VisionKit)"
        case .dualEngine: "Both Engines + AI Merge"
        }
    }

    var detail: String {
        switch self {
        case .appleIntelligence: "The on-device Apple Intelligence model reads the page image."
        case .visionKit: "Apple's Live Text recognition — the same engine behind Apple Photos."
        case .dualEngine: "Runs both engines on the page, then has Apple Intelligence compare the two transcripts and merge them into the best single reading. Slowest, most thorough."
        }
    }
}

struct ParsedEntry {
    var entry: String
    var date: Date
    var orderInPage: Int
    // True when the date was inferred (raw date was nil) — the queue saves
    // this as JournalEntry.needsReview so the entry shows the Needs Review
    // badge in the list.
    var needsReview: Bool = false
}

// Guided-generation shape for the segmentation pass. The wrapper struct
// exists because top-level array generation is the less-documented API
// shape; a collection inside one @Generable struct is the canonical pattern.
@Generable
struct SegmentedEntry {
    @Guide(description: "The entry date in YYYY-MM-DD format, or an empty string if the entry has no date.")
    var date: String

    @Guide(description: "The journal entry text, copied verbatim from the transcription.")
    var entry: String

    @Guide(description: "1-indexed position of the entry on the page.")
    var orderInPage: Int
}

@Generable
struct SegmentedPage {
    @Guide(description: "The journal entries, in page order.")
    var entries: [SegmentedEntry]
}

@MainActor
enum TranscriptionService {
    // Apple Intelligence must be available before any session work.
    private static func ensureAppleIntelligence() throws {
        guard case .available = SystemLanguageModel.default.availability else {
            throw NSError(domain: "JournalApp", code: 2, userInfo: [
                NSLocalizedDescriptionKey:
                    "Apple Intelligence is unavailable: \(SystemLanguageModel.default.availability)",
            ])
        }
    }

    // Load prompts from the prompts.txt file
    static func loadPrompts() throws -> (transcription: String, segmentation: String, merge: String) {
        guard let url = Bundle.main.url(forResource: "prompts", withExtension: "txt") else {
            throw NSError(
                domain: "JournalApp",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "prompts.txt not found in bundle"])
        }
        let contents = try String(contentsOf: url, encoding: .utf8)
        // Splitting on ALL THREE headers yields four components:
        // [0] = anything before the first header (should be empty),
        // [1] = transcription prompt, [2] = segmentation prompt,
        // [3] = merge prompt (the dual-engine comparison step).
        let header1 = "=== TRANSCRIPTION PROMPT ==="
        let header2 = "=== ENTRY SEGMENTATION PROMPT ==="
        let header3 = "=== MERGE PROMPT ==="
        guard let r1 = contents.firstRange(of: header1),
              let r2 = contents.firstRange(of: header2),
              let r3 = contents.firstRange(of: header3),
              r1.upperBound <= r2.lowerBound,
              r2.upperBound <= r3.lowerBound else {
            throw NSError(domain: "JournalApp", code: 1, userInfo: [NSLocalizedDescriptionKey: "prompts.txt not separating cleanly"])
        }
        let transcriptionPrompt = String(contents[r1.upperBound..<r2.lowerBound])
        let segmentationPrompt = String(contents[r2.upperBound..<r3.lowerBound])
        let mergePrompt = String(contents[r3.upperBound...])
        return (transcription: transcriptionPrompt, segmentation: segmentationPrompt, merge: mergePrompt)
    }

    // Transcribe a page image with the chosen engine. Only this step varies
    // — segmentation and everything after it is shared.
    static func transcribePage(_ image: CIImage, method: TranscriptionMethod) async throws -> String {
        switch method {
        case .appleIntelligence:
            return try await transcribeWithAppleIntelligence(image)
        case .visionKit:
            return try await transcribeWithVisionKit(image)
        case .dualEngine:
            return try await transcribeWithDualEngine(image)
        }
    }

    // One session per call: no shared transcript, no context growth
    // across pages.
    private static func transcribeWithAppleIntelligence(_ image: CIImage) async throws -> String {
        try ensureAppleIntelligence()
        let prompts = try loadPrompts()
        let session = LanguageModelSession()
        let response = try await session.respond {
            prompts.transcription
            Attachment(image)
        }
        return response.content
    }

    // VisionKit's Live Text recognizer, headless: the same engine Apple
    // Photos uses. No prompt or session — the transcript comes back as-is
    // and feeds the shared segmentation pass. Any failure (unsupported
    // device, no text, empty result) throws like every other pipeline
    // error, so the page keeps its image and nothing silently switches
    // engines.
    private static func transcribeWithVisionKit(_ image: CIImage) async throws -> String {
        guard ImageAnalyzer.isSupported else {
            throw visionKitFailure("Live Text (VisionKit) is not supported on this device.")
        }
        let configuration = ImageAnalyzer.Configuration([.text])
        #if canImport(UIKit)
        let analysis = try await ImageAnalyzer().analyze(
            UIImage(ciImage: image), configuration: configuration)
        #else
        // AppKit's analyzer takes an NSImage; render the upright CIImage
        // (EXIF orientation is baked in at decode) through a CGImage.
        guard let cgImage = CIContext().createCGImage(image, from: image.extent) else {
            throw visionKitFailure("Could not render the page image for Live Text.")
        }
        let nsImage = NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
        let analysis = try await ImageAnalyzer().analyze(
            nsImage, orientation: .up, configuration: configuration)
        #endif
        guard analysis.hasResults(for: .text) else {
            throw visionKitFailure("Live Text could not find any text in this image.")
        }
        let transcript = analysis.transcript
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw visionKitFailure("Live Text returned an empty transcription.")
        }
        return transcript
    }

    private static func visionKitFailure(_ message: String) -> NSError {
        NSError(domain: "JournalApp", code: 6, userInfo: [
            NSLocalizedDescriptionKey: message,
        ])
    }

    // Both engines read the same page concurrently, then Apple Intelligence
    // compares the two full-page transcripts and merges them into the best
    // single reading; the merged text feeds segmentation exactly like a
    // single-engine transcript.
    //
    // Failure policy: the engines fail independently. If one fails and the
    // other succeeds, the surviving transcript is used as-is (identical to
    // picking that engine alone — there is nothing left to compare
    // against). Only a double failure is fatal. The merge step itself is
    // required: without Apple Intelligence there is nothing to compare
    // with, so the method fails fast with the standard availability error
    // instead of silently degrading to Live Text alone.
    private static func transcribeWithDualEngine(_ image: CIImage) async throws -> String {
        try ensureAppleIntelligence()

        async let aiAttempt = transcribeWithAppleIntelligence(image)
        async let visionAttempt = transcribeWithVisionKit(image)

        var aiTranscript: String?
        var visionTranscript: String?
        var failures: [String] = []

        // Await both before handling either: awaiting them separately lets a
        // successful engine's transcript survive its sibling's error.
        do {
            aiTranscript = try await aiAttempt
        } catch {
            failures.append("Apple Intelligence: \(error.localizedDescription)")
        }
        do {
            visionTranscript = try await visionAttempt
        } catch {
            failures.append("Live Text (VisionKit): \(error.localizedDescription)")
        }

        if let aiTranscript, let visionTranscript {
            return try await mergeTranscriptions(
                visionKitTranscript: visionTranscript, aiTranscript: aiTranscript)
        }
        if let aiTranscript { return aiTranscript }
        if let visionTranscript { return visionTranscript }

        throw NSError(domain: "JournalApp", code: 7, userInfo: [
            NSLocalizedDescriptionKey:
                "Both transcription engines failed — \(failures.joined(separator: "; "))",
        ])
    }

    // The comparison step: one Apple Intelligence session weighs the two
    // transcripts against each other and returns the single best reading.
    // Text-only — the image is not re-attached; the model resolves
    // disagreements by plausibility (real words, coherent dates, consistent
    // names) rather than by re-reading the page.
    private static func mergeTranscriptions(
        visionKitTranscript: String, aiTranscript: String) async throws -> String {
        let prompts = try loadPrompts()
        let filledPrompt = prompts.merge
            .replacingOccurrences(of: "{transcriptionA}", with: visionKitTranscript)
            .replacingOccurrences(of: "{transcriptionB}", with: aiTranscript)

        let session = LanguageModelSession()
        let response = try await session.respond { filledPrompt }
        return response.content
    }

    // Segment a page transcription into entries
    static func segmentPageTranscription(_ transcription: String, pageDate: Date) async throws -> [ParsedEntry] {
        try ensureAppleIntelligence()
        let prompts = try loadPrompts()
        let filledPrompt = prompts.segmentation
            .replacingOccurrences(of: "{transcription}", with: transcription)

        let session = LanguageModelSession()
        let response = try await session.respond(
            to: filledPrompt,
            generating: SegmentedPage.self)

        return inferDates(from: response.content.entries, pageDate: pageDate)
    }

    // Date-only UTC formatter for guided-generation date strings.
    private static let utcDateOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)  // dates are date-only, UTC makes sense
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    // Parse a guided-generation date string ("YYYY-MM-DD", "null", or "")
    // into a Date; anything unparseable becomes nil.
    private static func parseDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
        return utcDateOnly.date(from: trimmed)
    }

    // The page's date: the first date the segmentation actually detected,
    // in page order (needsReview marks entries whose date was inferred, not
    // detected). Falls back when the page has no detected date at all —
    // new pages get the enqueue fallback, re-runs keep their previous date.
    static func pageDate(from entries: [ParsedEntry], fallback: Date) -> Date {
        entries.first(where: { !$0.needsReview })?.date ?? fallback
    }

    // Infer dates from the order of entries and the page data
    static func inferDates(from segments: [SegmentedEntry], pageDate: Date) -> [ParsedEntry] {
        // Sort by orderInPage, breaking ties by source position — the model
        // occasionally emits duplicate orderInPage values, and an ambiguous
        // sort could reorder same-ranked entries and mis-infer dates.
        let sortedEntries: [SegmentedEntry] = segments.enumerated()
            .sorted { ($0.element.orderInPage, $0.offset) < ($1.element.orderInPage, $1.offset) }
            .map(\.element)
        var parsedEntries: [ParsedEntry] = []
        var date: Date
        for (index, segment) in sortedEntries.enumerated() {
            // Set the date from the entry if it exists, otherwise infer it from the previous entry or the page date
            let rawDate = parseDate(segment.date)
            if let entryDate: Date = rawDate {
                date = entryDate
            } else {
                if index == 0 {
                    date = pageDate
                } else {
                    let previousEntry = parsedEntries[index - 1]
                    date = previousEntry.date.addingTimeInterval(86400)
                }
            }
            // Add the entry to the parsed entries now that we have unwrapped the date
            parsedEntries.append(
                ParsedEntry(
                    entry: segment.entry,
                    date: date,
                    orderInPage: segment.orderInPage,
                    needsReview: rawDate == nil
                    )
                )
            }
        return parsedEntries
    }
}
