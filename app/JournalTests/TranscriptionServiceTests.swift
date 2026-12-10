import Foundation
import Testing

@testable import Journal
import Foundation

private func utcDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.date(from: components)!
}


// Tests for the segmentation-output date logic: inferDates fills undated
// entries from the page date / the previous entry, flags every inferred date
// needsReview, and pageDate(from:) picks the first date the model detected.
@Suite
@MainActor
struct TranscriptionServiceTests {

    private let pageDate = utcDate(2026, 1, 1)
    @Test("first entry without a date gets the page date and needsReview")
    func firstEntryUndatedFallsBackToPageDate() {
        let segments = [SegmentedEntry(date: "", entry: "A", orderInPage: 1)]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)

        #expect(entries.count == 1)
        #expect(entries[0].date == pageDate)
        #expect(entries[0].needsReview)
        #expect(entries[0].entry == "A")
    }

    @Test("undated entry after a dated entry infers the next day")
    func undatedEntryAfterDatedInfersNextDay() {
        let segments = [
            SegmentedEntry(date: "2026-01-05", entry: "B", orderInPage: 1),
            SegmentedEntry(date: "", entry: "C", orderInPage: 2),
        ]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)

        #expect(entries[0].date == utcDate(2026, 1, 5))
        #expect(!entries[0].needsReview)
        #expect(entries[1].date == utcDate(2026, 1, 6))
        #expect(entries[1].needsReview)
    }

    @Test("undated entry after an inferred entry keeps counting days forward")
    func undatedEntriesAfterInferredKeepCountingForward() {
        let segments = [
            SegmentedEntry(date: "", entry: "A", orderInPage: 1),
            SegmentedEntry(date: "", entry: "B", orderInPage: 2),
        ]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)

        #expect(entries[0].date == pageDate)
        #expect(entries[1].date == utcDate(2026, 1, 2))
        #expect(entries.map(\.needsReview) == [true, true])
    }

    @Test("null, empty, and unparseable date strings are treated as undated")
    func unparseableDateStringsAreUndated() {
        let segments = [
            SegmentedEntry(date: "null", entry: "A", orderInPage: 1),
            SegmentedEntry(date: "", entry: "B", orderInPage: 2),
            SegmentedEntry(date: "2026-13-45", entry: "C", orderInPage: 3),
            SegmentedEntry(date: "01/05/2026", entry: "D", orderInPage: 4),
        ]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)

        let allNeedReview = entries.allSatisfy { $0.needsReview }
        #expect(allNeedReview)
        #expect(entries[0].date == pageDate)
        #expect(entries[1].date == utcDate(2026, 1, 2))
        #expect(entries[2].date == utcDate(2026, 1, 3))
        #expect(entries[3].date == utcDate(2026, 1, 4))
    }

    @Test("valid explicit date strings parse to UTC midnight with no review flag")
    func explicitDatesParseCleanly() {
        let segments = [SegmentedEntry(date: "2026-01-05", entry: "B", orderInPage: 1)]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)

        #expect(entries[0].date == utcDate(2026, 1, 5))
        #expect(!entries[0].needsReview)
    }

    @Test("duplicate orderInPage values keep source order instead of reordering entries")
    func duplicateOrderInPageKeepsSourceOrder() {
        let segments = [
            SegmentedEntry(date: "", entry: "written-later", orderInPage: 2),
            SegmentedEntry(date: "2026-01-05", entry: "written-earlier", orderInPage: 2),
        ]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)

        #expect(entries[0].entry == "written-later")
        #expect(entries[0].date == pageDate)
        #expect(entries[1].entry == "written-earlier")
        #expect(entries[1].date == utcDate(2026, 1, 5))
    }

    @Test("pageDate is the first detected date in page order")
    func pageDateUsesFirstDetectedDate() {
        let detected = [
            ParsedEntry(entry: "A", date: pageDate, orderInPage: 1, needsReview: true),
            ParsedEntry(entry: "B", date: utcDate(2026, 1, 5), orderInPage: 2),
        ]

        #expect(TranscriptionService.pageDate(from: detected, fallback: pageDate) == utcDate(2026, 1, 5))
    }

    @Test("pageDate falls back when no date was detected")
    func pageDateFallsBackWithoutDetectedDate() {
        let allInferred = [
            ParsedEntry(entry: "A", date: pageDate, orderInPage: 1, needsReview: true),
        ]

        #expect(TranscriptionService.pageDate(from: allInferred, fallback: pageDate) == pageDate)
    }
}
