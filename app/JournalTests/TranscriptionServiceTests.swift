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

// parseDate stores dates as noon in the local calendar (date-only values
// read as the written day in every view); mirror that here.
private func noonDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    let midnight = Calendar.current.date(from: components)!
    return Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: midnight)!
}

private func nextDay(_ date: Date) -> Date {
    Calendar.current.date(byAdding: .day, value: 1, to: date)!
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

        #expect(entries[0].date == noonDate(2026, 1, 5))
        #expect(!entries[0].needsReview)
        #expect(entries[1].date == nextDay(noonDate(2026, 1, 5)))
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

    @Test("valid explicit date strings parse to local noon with no review flag")
    func explicitDatesParseCleanly() {
        let segments = [SegmentedEntry(date: "2026-01-05", entry: "B", orderInPage: 1)]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)

        #expect(entries[0].date == noonDate(2026, 1, 5))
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
        #expect(entries[1].date == noonDate(2026, 1, 5))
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

    @Test("detected date far from the page date is flagged for review")
    func farDetectedDateFlagged() {
        let segments = [SegmentedEntry(date: "2027-06-01", entry: "B", orderInPage: 1)]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)
        #expect(entries[0].needsReview)
        #expect(entries[0].date == noonDate(2027, 6, 1))
    }

    // MARK: dateAnomalyNote — regex date extraction feeding the review pass

    @Test("year before 1800 is flagged with the verbatim date text")
    func tinyYearFlagged() {
        let note = TranscriptionService.dateAnomalyNote(in: "June 1, 3\nWrote about the garden.")
        #expect(note.contains("June 1, 3"))
        #expect(note.contains("before 1800"))
    }

    @Test("date after the current date is flagged")
    func futureDateFlagged() {
        let note = TranscriptionService.dateAnomalyNote(in: "2100-01-01\nEntry.")
        #expect(note.contains("2100-01-01"))
        #expect(note.contains("after the current date"))
    }

    @Test("out-of-order dates are flagged")
    func outOfOrderFlagged() {
        let note = TranscriptionService.dateAnomalyNote(in: "2027-06-01\nA.\n\n2026-05-01\nB.")
        #expect(note.contains("out of order"))
    }

    @Test("dates more than 90 days apart are flagged")
    func farApartFlagged() {
        let note = TranscriptionService.dateAnomalyNote(in: "2027-01-01\nA.\n\n2027-06-01\nB.")
        #expect(note.contains("90 days"))
    }

    @Test("plausible in-order dates produce no note")
    func cleanDatesProduceNoNote() {
        let note = TranscriptionService.dateAnomalyNote(in: "2026-05-01\nA.\n\n2026-05-03\nB.")
        #expect(note.isEmpty)
    }

    @Test("draft with no date-like text produces no note")
    func noDatesProduceNoNote() {
        #expect(TranscriptionService.dateAnomalyNote(in: "Just some text with 3 apples.").isEmpty)
    }

    // MARK: date-line stripping — entry text excludes its date line

    @Test("detected date line is stripped from the entry text")
    func dateLineStrippedFromEntryText() {
        let segments = [
            SegmentedEntry(date: "2026-01-05", entry: "2026-01-05\n\nWrote about the garden.", orderInPage: 1),
            SegmentedEntry(date: "2026-02-01", entry: "February 1, 2026\nSaw a heron.", orderInPage: 2),
        ]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)
        #expect(entries[0].entry == "Wrote about the garden.")
        #expect(entries[1].entry == "Saw a heron.")
    }

    @Test("line with more than a date on it is not stripped")
    func dateWithTrailingTextIsKept() {
        let segments = [
            SegmentedEntry(date: "2026-01-05", entry: "2026-01-05 — zoo day with the kids.", orderInPage: 1),
        ]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)
        #expect(entries[0].entry == "2026-01-05 — zoo day with the kids.")
    }

    @Test("undated entry keeps its text even when it starts with a date line")
    func undatedEntryTextUntouched() {
        let segments = [
            SegmentedEntry(date: "", entry: "2026-01-05\nWrote about the garden.", orderInPage: 1),
        ]
        let entries = TranscriptionService.inferDates(from: segments, pageDate: pageDate)
        #expect(entries[0].entry == "2026-01-05\nWrote about the garden.")
    }
}
