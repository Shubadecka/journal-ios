import SwiftUI

// Pop-up page image with pinch zoom (clamped to 1×–8×); the frame grows with
// the zoom so ScrollView pans naturally when zoomed in and can't drift at 1×.
struct ZoomablePageImageView: View {
    let page: JournalPage
    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    @State private var decodeFailed = false
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        Group {
            if let cgImage = image {
                zoomableImage(cgImage)
            } else if decodeFailed {
                Text("Preview unavailable")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Close") {
                    dismiss()
                }
            }
        }
        .task {
            // Decode once, not per render.
            if let decoded = pageThumbnail(from: page.imageData, maxPixelSize: 2400) {
                image = decoded
            } else {
                decodeFailed = true
            }
        }
    }

    private func zoomableImage(_ cgImage: CGImage) -> some View {
        GeometryReader { geo in
            let fit = min(geo.size.width / CGFloat(cgImage.width),
                          geo.size.height / CGFloat(cgImage.height))
            ScrollView([.horizontal, .vertical]) {
                Image(decorative: cgImage, scale: 1)
                    .resizable()
                    .frame(width: CGFloat(cgImage.width) * fit * zoom * pinch,
                           height: CGFloat(cgImage.height) * fit * zoom * pinch)
                    .gesture(
                        MagnifyGesture()
                            .updating($pinch) { value, state, _ in
                                state = value.magnification
                            }
                            .onEnded { value in
                                zoom = min(max(zoom * value.magnification, 1), 8)
                            })
            }
        }
    }
}
