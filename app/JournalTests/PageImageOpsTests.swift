import CoreImage
import Foundation
import Testing

@testable import Journal

// Tests for PageImageOps: the 90° clockwise rotation (dimension swap and
// pixel mapping), crop rect clamping, and JPEG encoding. Uses images drawn
// with explicit rects in drawing coordinates (origin bottom-left, the
// CGContext convention), so "top"/"left" below mean what the user sees in
// the upright image.
@Suite
struct PageImageOpsTests {
    private let red: (UInt8, UInt8, UInt8) = (255, 0, 0)
    private let blue: (UInt8, UInt8, UInt8) = (0, 0, 255)

    private func makeImage(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        draw(context)
        return context.makeImage()
    }

    private func fill(_ context: CGContext, _ rect: CGRect, _ color: (UInt8, UInt8, UInt8)) {
        context.setFillColor(
            red: CGFloat(color.0) / 255,
            green: CGFloat(color.1) / 255,
            blue: CGFloat(color.2) / 255,
            alpha: 1)
        context.fill(rect)
    }

    // Reads pixels top-down (first buffer row = top image row).
    private func pixels(of image: CGImage) -> (buffer: [UInt8], width: Int, height: Int, bytesPerRow: Int)? {
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let byteCount = image.width * image.height * 4
        return (
            buffer: Array(UnsafeBufferPointer(start: bytes, count: byteCount)),
            width: image.width,
            height: image.height,
            bytesPerRow: image.width * 4)
    }

    private func isColor(
        _ pixels: (buffer: [UInt8], width: Int, height: Int, bytesPerRow: Int),
        _ x: Int, _ y: Int, _ rgb: (UInt8, UInt8, UInt8)
    ) -> Bool {
        let offset = y * pixels.bytesPerRow + x * 4
        return pixels.buffer[offset] == rgb.0
            && pixels.buffer[offset + 1] == rgb.1
            && pixels.buffer[offset + 2] == rgb.2
    }

    @Test("pixel reader maps the first buffer row to the top of the drawn image")
    func pixelReaderMatchesDrawingCoordinates() throws {
        // Top half red (drawing rect y = height/2 .. height), bottom half blue.
        let image = try #require(makeImage(width: 4, height: 4) { context in
            fill(context, CGRect(x: 0, y: 2, width: 4, height: 2), red)
            fill(context, CGRect(x: 0, y: 0, width: 4, height: 2), blue)
        })
        let read = try #require(pixels(of: image))

        #expect(isColor(read, 0, 0, red))
        #expect(isColor(read, 3, 1, red))
        #expect(isColor(read, 0, 3, blue))
    }

    @Test("rotated90CW swaps dimensions and maps the upright left half to the top half")
    func rotated90CWMapsPixels() throws {
        // Upright 4×2 page: left half red, right half blue. A clockwise
        // rotation sends the left edge to the top edge, so the rotated
        // image (2×4) must read red on top, blue on bottom.
        let source = try #require(makeImage(width: 4, height: 2) { context in
            fill(context, CGRect(x: 0, y: 0, width: 2, height: 2), red)
            fill(context, CGRect(x: 2, y: 0, width: 2, height: 2), blue)
        })

        let rotated = try #require(PageImageOps.rotated90CW(source))
        #expect(rotated.width == source.height)
        #expect(rotated.height == source.width)

        let read = try #require(pixels(of: rotated))
        #expect(isColor(read, 0, 0, red))
        #expect(isColor(read, 1, 0, red))
        #expect(isColor(read, 0, 3, blue))
        #expect(isColor(read, 1, 3, blue))
    }

    @Test("cropped returns an intersection-clamped sub-image")
    func croppedClampsToBounds() throws {
        let source = try #require(makeImage(width: 4, height: 4) { context in
            fill(context, CGRect(x: 0, y: 0, width: 4, height: 4), red)
        })

        let interior = try #require(PageImageOps.cropped(source, to: CGRect(x: 1, y: 1, width: 2, height: 2)))
        #expect(interior.width == 2)
        #expect(interior.height == 2)

        // Extends past the right/bottom edges: clamped, not failed.
        let clamped = try #require(PageImageOps.cropped(source, to: CGRect(x: 3, y: 3, width: 4, height: 4)))
        #expect(clamped.width == 1)
        #expect(clamped.height == 1)

        // Entirely outside the image: empty intersection → nil.
        #expect(PageImageOps.cropped(source, to: CGRect(x: 10, y: 10, width: 2, height: 2)) == nil)
    }

    @Test("jpegData encodes to a JPEG stream")
    func jpegDataProducesJPEG() throws {
        let source = try #require(makeImage(width: 4, height: 4) { context in
            fill(context, CGRect(x: 0, y: 0, width: 4, height: 4), red)
        })
        let jpeg = try #require(PageImageOps.jpegData(from: source))

        // JPEG magic bytes: FF D8.
        #expect(jpeg.first == 0xFF)
        #expect(jpeg.dropFirst().first == 0xD8)
    }

    @Test("enhance keeps the image extent and renders")
    func enhancePreservesExtentAndRenders() throws {
        let source = try #require(makeImage(width: 8, height: 8) { context in
            fill(context, CGRect(x: 0, y: 0, width: 8, height: 8), red)
        })
        let original = CIImage(cgImage: source)
        let enhanced = PageImageOps.enhance(original)
        #expect(enhanced.extent == original.extent)
        let rendered = CIContext().createCGImage(enhanced, from: enhanced.extent)
        #expect(rendered != nil)
    }
}
