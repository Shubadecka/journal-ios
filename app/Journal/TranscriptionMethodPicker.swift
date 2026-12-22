import SwiftUI

// The engine chooser shown before pages are enqueued (Transcribe All) or a
// page is re-transcribed. Pure presentation: the host decides what each
// choice means via onChoose and owns every dismissal — the picker only
// closes itself on Cancel.
struct TranscriptionMethodPicker: View {
    var title: String = "Choose a transcription method"
    // Shown above the options when the action is destructive (Re-transcribe
    // deletes and recreates the page's entries).
    var warning: String? = nil
    let onChoose: (TranscriptionMethod) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text(title)
                .font(.headline)

            if let warning = warning {
                Text(warning)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            ForEach(TranscriptionMethod.allCases) { method in
                Button {
                    onChoose(method)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(method.displayName)
                            .font(.body.weight(.semibold))
                        Text(method.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .frame(minWidth: 320, idealWidth: 440)
    }
}