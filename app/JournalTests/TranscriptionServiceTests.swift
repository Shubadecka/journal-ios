import Foundation
import Testing

@testable import Journal

private func utcDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.date(from: components)!
}


// Tests for the segmentation-output date logic: parsedEntries assigns each
// entry exactly the date the model detected — nil when the page shows none,
// never inferred or defaulted — and flags undated entries needsReview;
// firstDetectedDate(from:) picks the first detected date in page order.
@Suite
@MainActor
struct TranscriptionServiceTests {

    @Test("a dated entry keeps the detected date with no review flag")
    func datedEntryKeepsDetectedDate() {
        let segments = [SegmentedEntry(date: "2026-01-05", entry: "B", orderInPage: 1)]
        let entries = TranscriptionService.parsedEntries(from: segments)

        #expect(entries.count == 1)
        #expect(entries[0].date == utcDate(2026, 1, 5))
        #expect(!entries[0].needsReview)
        #expect(entries[0].entry == "B")
    }

    @Test("an entry without a detected date gets nil and needsReview")
    func undatedEntryGetsNilDate() {
        let segments = [SegmentedEntry(date: "", entry: "A", orderInPage: 1)]
        let entries = TranscriptionService.parsedEntries(from: segments)

        #expect(entries[0].date == nil)
        #expect(entries[0].needsReview)
    }

    @Test("null and unparseable date strings are treated as undated")
    func unparseableDateStringsAreUndated() {
        let segments = [
            SegmentedEntry(date: "null", entry: "A", orderInPage: 1),
            SegmentedEntry(date: "", entry: "B", orderInPage: 2),
            SegmentedEntry(date: "2026-13-45", entry: "C", orderInPage: 3),
            SegmentedEntry(date: "01/05/2026", entry: "D", orderInPage: 4),
        ]
        let entries = TranscriptionService.parsedEntries(from: segments)

        #expect(entries.allSatisfy { $0.date == nil && $0.needsReview })
    }

    @Test("entries come back in orderInPage order, ties keep source order")
    func entriesSortByOrderInPage() {
        let segments = [
            SegmentedEntry(date: "2026-01-05", entry: "written-later", orderInPage: 2),
            SegmentedEntry(date: "", entry: "written-earlier", orderInPage: 2),
        ]
        let entries = TranscriptionService.parsedEntries(from: segments)

        #expect(entries[0].entry == "written-later")
        #expect(entries[0].date == utcDate(2026, 1, 5))
        #expect(entries[1].entry == "written-earlier")
        #expect(entries[1].date == nil)
        #expect(entries[1].needsReview)
    }

    @Test("firstDetectedDate is the first date in page order, skipping undated entries")
    func firstDetectedDateSkipsUndated() {
        let entries = [
            ParsedEntry(entry: "A", date: nil, orderInPage: 1, needsReview: true),
            ParsedEntry(entry: "B", date: utcDate(2026, 1, 5), orderInPage: 2),
            ParsedEntry(entry: "C", date: nil, orderInPage: 3, needsReview: true),
        ]

        #expect(TranscriptionService.firstDetectedDate(from: entries) == utcDate(2026, 1, 5))
    }

    @Test("firstDetectedDate is nil when no date was detected")
    func firstDetectedDateNilWithoutDates() {
        let entries = [
            ParsedEntry(entry: "A", date: nil, orderInPage: 1, needsReview: true),
        ]

        #expect(TranscriptionService.firstDetectedDate(from: entries) == nil)
    }
}