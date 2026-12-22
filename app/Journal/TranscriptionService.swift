import Foundation
import CoreImage
import FoundationModels

struct ParsedEntry {
    var entry: String
    var date: Date
    var orderInPage: Int
    // True when the date was inferred (raw date was nil) or the detected
    // date is implausibly far from the page date (likely a misread) — the
    // queue saves this as JournalEntry.needsReview so the entry shows the
    // Needs Review badge in the list.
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
    static func loadPrompts() throws -> (transcription: String, review: String, segmentation: String) {
        guard let url = Bundle.main.url(forResource: "prompts", withExtension: "txt") else {
            throw NSError(
                domain: "JournalApp",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "prompts.txt not found in bundle"])
        }
        let contents = try String(contentsOf: url, encoding: .utf8)
        // Splitting on ALL THREE headers yields four components:
        // [0] = anything before the first header (should be empty),
        // [1] = transcription prompt, [2] = review prompt,
        // [3] = segmentation prompt.
        let header1 = "=== TRANSCRIPTION PROMPT ==="
        let header2 = "=== TRANSCRIPTION REVIEW PROMPT ==="
        let header3 = "=== ENTRY SEGMENTATION PROMPT ==="
        guard let r1 = contents.firstRange(of: header1),
              let r2 = contents.firstRange(of: header2),
              let r3 = contents.firstRange(of: header3),
              r1.upperBound <= r2.lowerBound, r2.upperBound <= r3.lowerBound else {
            throw NSError(domain: "JournalApp", code: 1, userInfo: [NSLocalizedDescriptionKey: "prompts.txt not separating cleanly"])
        }
        let transcriptionPrompt = String(contents[r1.upperBound..<r2.lowerBound])
        let reviewPrompt = String(contents[r2.upperBound..<r3.lowerBound])
        let segmentationPrompt = String(contents[r3.upperBound...])
        return (transcription: transcriptionPrompt, review: reviewPrompt, segmentation: segmentationPrompt)
    }

    // Transcribe a page image
    static func transcribePage(_ image: CIImage, dateHint: Date?) async throws -> String {
        let image = PageImageOps.enhance(image)
        try ensureAppleIntelligence()
        let prompts = try loadPrompts()
        // One session per call: no shared transcript, no context growth
        // across pages.
        let session = LanguageModelSession()
        let response = try await session.respond(options: GenerationOptions(temperature: 0)) {
            prompts.transcription
            Attachment(image)
        }
        return response.content
    }

    // Second model pass: check the draft transcription against the page
    // image and return a corrected transcription. One fresh session, same
    // as every other pass — no shared state.
    static func reviewTranscription(_ image: CIImage, draft: String, dateHint: Date?) async throws -> String {
        try ensureAppleIntelligence()
        let prompts = try loadPrompts()
        let dateHintText = dateHint.map {
            " The first entry on this page is believed to be dated \(dateOnlyFormatter.string(from: $0)); use it as a hint when checking dates."
        } ?? ""
        let filledPrompt = prompts.review
            .replacingOccurrences(of: "{dateHint}", with: dateHintText)
            .replacingOccurrences(of: "{dateFlags}", with: dateAnomalyNote(in: draft))
            .replacingOccurrences(of: "{draft}", with: draft)
        let session = LanguageModelSession()
        let response = try await session.respond(options: GenerationOptions(temperature: 0)) {
            filledPrompt
            Attachment(image)
        }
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

    // Date-only formatter in the user's calendar. Journal dates are
    // date-only values; storing them as noon local (see parseDate) and
    // formatting locally keeps every view — and the DatePicker — on the
    // written day in the home timezone.
    private static let dateOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    // Detected dates farther than this from their neighbor (in the review
    // pass) or from the page date (in inferDates) are treated as likely
    // misreads.
    static let maxPlausibleDateGap: TimeInterval = 90 * 86400

    private static let monthsByName: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
        "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11,
        "dec": 12, "december": 12,
    ]

    // Month-name dates: "June 1, 2027", "Sept. 3 2026". Groups: 1 = month,
    // 2 = day, 3 = year.
    private static let monthDateRegex = try! NSRegularExpression(
        pattern: #"\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{1,4})\b"#,
        options: [.caseInsensitive])

    // Numeric dates: "2027-06-01", "6/1/27", "3-06-01". Groups: 1-3 = the
    // three components.
    private static let numericDateRegex = try! NSRegularExpression(
        pattern: #"\b(\d{1,4})[-/.](\d{1,2})[-/.](\d{1,4})\b"#)

    // Parse a guided-generation date string ("YYYY-MM-DD", "null", or "")
    // into a Date; anything unparseable becomes nil. Stored as noon in the
    // user's calendar: the value is date-only, and noon reads as the written
    // day in every view and DatePicker (UTC midnight displayed locally lands
    // a day early in the Americas).
    private static func parseDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null",
              let midnight = dateOnlyFormatter.date(from: trimmed) else { return nil }
        return Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: midnight)
    }

    private static func validDate(year: Int, month: Int, day: Int) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: components)
    }

    // Date-like substrings in a draft transcription, in order of appearance.
    // `date` is nil when the components don't form a real calendar date.
    // Nothing is normalized: a 2-digit or tiny year is surfaced as-is so the
    // anomaly check can flag it instead of silently correcting it.
    static func draftDates(in text: String) -> [(text: String, date: Date?)] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var matches: [(range: NSRange, date: Date?)] = []

        for match in monthDateRegex.matches(in: text, range: full) {
            let month = monthsByName[ns.substring(with: match.range(at: 1)).lowercased()]
            let day = Int(ns.substring(with: match.range(at: 2)))
            let year = Int(ns.substring(with: match.range(at: 3)))
            // Month-name dates put the year last, unambiguously.
            let date = month.flatMap { m in day.flatMap { d in year.flatMap { y in
                validDate(year: y, month: m, day: d) } } }
            matches.append((match.range, date))
        }

        for match in numericDateRegex.matches(in: text, range: full) {
            let a = Int(ns.substring(with: match.range(at: 1)))
            let b = Int(ns.substring(with: match.range(at: 2)))
            let c = Int(ns.substring(with: match.range(at: 3)))
            var date: Date?
            if let a, let b, let c {
                // A component above 31 can't be a day, so it's the year
                // (ISO year-first or a bare misread like "3-06-01"); anything
                // else is read as month/day/year.
                let (year, month, day) = a > 31 ? (a, b, c) : (c, a, b)
                date = validDate(year: year, month: month, day: day)
            }
            matches.append((match.range, date))
        }

        matches.sort {
            $0.range.location != $1.range.location
                ? $0.range.location < $1.range.location
                : $0.range.length > $1.range.length
        }
        var result: [(text: String, date: Date?)] = []
        var lastEnd = 0
        for match in matches {
            guard match.range.location >= lastEnd else { continue }  // overlaps an earlier match
            lastEnd = match.range.location + match.range.length
            result.append((ns.substring(with: match.range), match.date))
        }
        return result
    }

    // "" or a paragraph for the review prompt: lists the draft's dates and
    // flags ones that look misread — before 1800, after the current date,
    // out of page order, or more than 90 days from the neighboring date.
    static func dateAnomalyNote(in draft: String) -> String {
        let dated = draftDates(in: draft).compactMap { match -> (String, Date)? in
            match.date.map { (match.text, $0) }
        }
        guard !dated.isEmpty else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date()
        var problems: [String] = []
        for (text, date) in dated {
            let year = calendar.component(.year, from: date)
            if year < 1800 {
                problems.append("\(text) (year \(year) is before 1800)")
            } else if date > now {
                problems.append("\(text) (after the current date)")
            }
        }
        for i in dated.indices.dropFirst() {
            let previous = dated[i - 1].1
            let current = dated[i].1
            if current < previous {
                problems.append("\(dated[i].0) (earlier than \(dated[i - 1].0) — out of order)")
            } else if current.timeIntervalSince(previous) > maxPlausibleDateGap {
                problems.append("\(dated[i].0) (more than 90 days after \(dated[i - 1].0))")
            }
        }
        guard !problems.isEmpty else { return "" }
        let allDates = dated.map(\.0).joined(separator: ", ")
        let flagged = problems.joined(separator: "; ")
        return "The draft contains these dates: \(allDates). " +
            "Suspicious: \(flagged). Double-check those against the image."
    }

    // Removes a leading date-only line from entry text: the segmentation
    // prompt says the entry text excludes its date line, but the model
    // sometimes copies it anyway. Only whole-line dates are removed — a line
    // carrying more than the date is left alone.
    static func strippingDateLine(from entry: String) -> String {
        var lines = entry.components(separatedBy: "\n")
        guard let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return entry
        }
        let line = lines[first]
        let matches = draftDates(in: line)
        guard matches.count == 1 else { return entry }
        let remainder = line
            .replacingOccurrences(of: matches[0].text, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t.,-–—:"))
        guard remainder.isEmpty else { return entry }
        lines.removeSubrange(0...first)
        // Collapse the blank lines the date line used to separate.
        while let next = lines.first, next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.remove(at: 0)
        }
        return lines.joined(separator: "\n")
    }

    // The page's date: the first date the segmentation actually detected
    // and not flagged, in page order (needsReview marks entries whose date
    // was inferred, or whose detected date is implausible — see inferDates).
    // Falls back when no entry has a trusted detected date —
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
                    // Calendar-day advance, not +86400s: noon stays noon
                    // across DST changes.
                    date = Calendar.current.date(byAdding: .day, value: 1, to: previousEntry.date)!
                }
            }
            // The entry's date is attached separately — drop a leading
            // date-only line when the model copied it into the text.
            let entryText = rawDate == nil
                ? segment.entry
                : strippingDateLine(from: segment.entry)
            // Add the entry to the parsed entries now that we have unwrapped the date
            parsedEntries.append(
                ParsedEntry(
                    entry: entryText,
                    date: date,
                    orderInPage: segment.orderInPage,
                    needsReview: rawDate.map {
                        abs($0.timeIntervalSince(pageDate)) > maxPlausibleDateGap
                    } ?? true
                    )
                )
            }
        return parsedEntries
    }
}
