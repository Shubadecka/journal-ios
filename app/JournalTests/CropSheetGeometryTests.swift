import CoreGraphics
import Foundation
import Testing

@testable import Journal

// Tests for CropSheet's pure geometry functions: aspect fitting, drag/move
// clamping, corner resizing with a minimum side, and the container→pixel
// conversion applied when the user commits a crop.
@Suite
struct CropSheetGeometryTests {
    @Test("fittedFrame aspect-fits the image centered in the container")
    func fittedFrameAspectFits() {
        let fitted = CropSheet.fittedFrame(
            imageSize: CGSize(width: 100, height: 200),
            container: CGSize(width: 100, height: 100))

        #expect(fitted == CGRect(x: 25, y: 0, width: 50, height: 100))
    }

    @Test("fittedFrame is empty for zero image or container")
    func fittedFrameEmptyForZeroSizes() {
        #expect(CropSheet.fittedFrame(imageSize: .zero, container: CGSize(width: 100, height: 100)) == .zero)
        #expect(CropSheet.fittedFrame(imageSize: CGSize(width: 10, height: 10), container: .zero) == .zero)
    }

    @Test("initial crop rect is a centered square clamped to the fitted frame")
    func initialCropRectIsCenteredSquare() {
        let fitted = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = CropSheet.initialCropRect(for: fitted)

        #expect(rect == CGRect(x: 70, y: 70, width: 60, height: 60))
    }

    @Test("initial crop rect shrinks inside a frame smaller than the default side")
    func initialCropRectClampsToSmallFrame() {
        let fitted = CGRect(x: 0, y: 0, width: 50, height: 40)
        let rect = CropSheet.initialCropRect(for: fitted)

        #expect(rect == CGRect(x: 5, y: 0, width: 40, height: 40))
    }

    @Test("move translation is clamped to the image bounds")
    func movedRectClampsToBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = CGRect(x: 10, y: 10, width: 50, height: 50)

        let movedLeft = CropSheet.moved(rect, by: CGSize(width: -30, height: -30), in: bounds)
        #expect(movedLeft == CGRect(x: 0, y: 0, width: 50, height: 50))

        let movedRight = CropSheet.moved(rect, by: CGSize(width: 300, height: 300), in: bounds)
        #expect(movedRight == CGRect(x: 150, y: 150, width: 50, height: 50))
    }

    @Test("resizing a corner moves only that corner, keeping the opposite fixed")
    func resizingTopRightKeepsOppositeCornerFixed() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let start = CGRect(x: 10, y: 10, width: 80, height: 60)

        let resized = CropSheet.resized(
            start, corner: .topRight, by: CGSize(width: 10, height: 0),
            in: bounds, minSide: CropSheet.minSide)

        // Right edge moves right by 10; left/top/bottom edges unchanged.
        #expect(resized == CGRect(x: 10, y: 10, width: 90, height: 60))
    }

    @Test("resized corner never crosses the fixed corner")
    func resizedCornerCannotCrossFixed() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let start = CGRect(x: 10, y: 10, width: 80, height: 60)

        // Drag the top-right corner far past the fixed top-left corner:
        // the dragged edge stops at fixed + minSide — it never crosses.
        let resized = CropSheet.resized(
            start, corner: .topRight, by: CGSize(width: -100, height: 0),
            in: bounds, minSide: CropSheet.minSide)

        #expect(resized == CGRect(x: 10, y: 10, width: 40, height: 60))
    }

    @Test("pixelRect scales container coordinates to pixels and clamps to the image")
    func pixelRectConvertsAndClamps() {
        let fitted = CGRect(x: 0, y: 0, width: 100, height: 50)
        let cropRect = CGRect(x: 10, y: 10, width: 20, height: 10)

        let pixel = CropSheet.pixelRect(
            from: cropRect, fitted: fitted, imageWidth: 200, imageHeight: 100)

        #expect(pixel == CGRect(x: 20, y: 20, width: 40, height: 20))
    }

    @Test("pixelRect clamps a selection extending past the image edges")
    func pixelRectClampsToImageBounds() {
        let fitted = CGRect(x: 0, y: 0, width: 100, height: 50)
        let cropRect = CGRect(x: 80, y: 40, width: 40, height: 20)

        let pixel = CropSheet.pixelRect(
            from: cropRect, fitted: fitted, imageWidth: 200, imageHeight: 100)

        #expect(pixel == CGRect(x: 160, y: 80, width: 40, height: 20))
    }

    @Test("pixelRect is empty for an empty fitted frame")
    func pixelRectEmptyForEmptyFrame() {
        let pixel = CropSheet.pixelRect(
            from: CGRect(x: 10, y: 10, width: 20, height: 10),
            fitted: .zero, imageWidth: 200, imageHeight: 100)

        #expect(pixel == .zero)
    }
}
