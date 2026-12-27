import Foundation
import SwiftData

@Model
class JournalPage {
    // Unique id for the page
    @Attribute(.unique) 
    var id: UUID

    // Page data
    var imageData: Data
    // First date the segmentation detected on this page; nil when the page
    // has no date (or none yet). Never defaulted — the date comes only from
    // the transcription, or from the user editing it in PageDetailView.
    var firstEntryDate: Date?
    var fullTranscription: String
    // Set when transcription failed; nil = clean. A failed page is saved with
    // an empty fullTranscription so it stays browsable and re-runnable.
    var transcriptionError: String?
    var createdAt: Date
    var updatedAt: Date

    // One page has many entries, so this is an inverse relationship
    @Relationship(deleteRule: .cascade, inverse: \JournalEntry.pages)
    var entries: [JournalEntry] = []

    init(imageData: Data) {
        self.id = UUID()
        self.imageData = imageData
        self.firstEntryDate = nil
        self.fullTranscription = ""
        self.transcriptionError = nil
        self.createdAt = Date()
        self.updatedAt = Date()
    }
}

@Model
class JournalEntry {
    // Unique id for the entry
    @Attribute(.unique)
    var id: UUID
    var text: String  // Extracted by the model from the image
    // Date written on the entry in the transcription; nil when the page
    // shows none. Never inferred or defaulted — the user can add one in
    // EntryDetailView.
    var date: Date?
    var orderInPage: Int  // Order in the page, 0-indexed
    // True when no date was detected for this entry — these entries show the
    // Needs Review badge in the list so the user can add a date whenever
    // they want. Saving any edit clears the flag.
    var needsReview: Bool
    var pages: [JournalPage] = []  // One entry can be in multiple pages

    init(text: String, date: Date?, orderInPage: Int, needsReview: Bool = false) {
        self.id = UUID()
        self.text = text
        self.date = date
        self.orderInPage = orderInPage
        self.needsReview = needsReview
    }
}
