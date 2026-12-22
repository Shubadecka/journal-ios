import SwiftUI
import SwiftData
import FoundationModels

struct SettingsView: View {
    @AppStorage("transcriptionReviewPass") private var reviewPass = true
    @Query private var pages: [JournalPage]
    @Query private var entries: [JournalEntry]

    // Same gate TranscriptionService enforces before every pass.
    private var engineAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    var body: some View {
        Form {
            Section("Transcription engine") {
                LabeledContent("Apple Intelligence") {
                    Text(engineAvailable ? "Available" : "Unavailable")
                        .foregroundStyle(engineAvailable ? Color.secondary : Color.red)
                }
                Text("All transcription runs on-device; nothing leaves your device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Toggle("Review pass", isOn: $reviewPass)
                Text("Runs a second Apple Intelligence pass that checks the draft transcription against the photo. Slower, more accurate.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Library") {
                LabeledContent("Pages", value: "\(pages.count)")
                LabeledContent("Entries", value: "\(entries.count)")
                LabeledContent("Flagged for review",
                               value: "\(entries.filter(\.needsReview).count)")
            }

            Section("Version") {
                LabeledContent("Journal", value: appVersion)
            }

            Section("About") {
                Text("""
                Journal transcribes and segments handwriting entirely \
                on-device with Apple Intelligence. No external services \
                or models are used.
                """)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(nil)
            }
        }
        .navigationTitle("Settings")
    }
}
