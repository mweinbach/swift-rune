import Foundation
import Testing
@testable import Rune

@Suite("Multi-resolution tray and app icons")
struct TrayIconResizeTests {
    private func strike(_ w: UInt32, _ h: UInt32, color: UInt8 = 1) -> TrayIcon {
        .rgba(w, h, [UInt8](repeating: color, count: Int(w * h * 4)))
    }

    @Test func selectSmallestCoveringOrLargestAndHonorPointSizes() {
        let base = strike(8, 4).template()
        let icon = base.withRepresentation(strike(32, 32).withRepresentation(strike(16, 12)))
            .withRGBA(8, 8, Data(repeating: 5, count: 256))
        #expect(icon.isValid && icon.isTemplate && icon.bitmapCount == 4)
        #expect(icon.bitmap(width: 8, height: 4).height == 4)
        #expect(icon.bitmap(width: 8, height: 5).height == 8)
        #expect(icon.bitmap(width: 14, height: 10).height == 12)
        #expect(icon.bitmap(width: 40, height: 5).height == 32)
        #expect(icon.resolvedPointSize(thickness: 22)?.0 == 44)
        #expect(icon.pointSize(16, 10).resolvedPointSize(thickness: 22)?.1 == 10)
        #expect(icon.pointSize(-0.0, 5) == icon.pointSize(0, 5))
        #expect(icon.pointSize(.nan, 5) == icon.pointSize(-Float.nan, 5))
        for bad in [Float.nan, .infinity, 0, -1] { #expect(!icon.pointSize(bad, 4).isValid) }
        #expect(!base.withRGBA(2, 2, [0, 1, 2]).isValid)
        #expect(!TrayIcon.rgba(UInt32.max, UInt32.max, Data()).isValid)
        #expect(!TrayIcon.rgba(0, 1, Data()).isValid)
    }

    @Test func areaAndBilinearFilteringKeepTransparentPixelsOutOfVisibleColors() {
        let pixels = Data([0, 255, 0, 255, 255, 0, 0, 0])
        let down = IconResize.rgba(pixels, width: 2, height: 1, toWidth: 1, height: 1)
        #expect(Array(down) == [0, 255, 0, 128])
        let up = IconResize.rgba(pixels, width: 2, height: 1, toWidth: 4, height: 1)
        #expect(Array(up) == [0, 255, 0, 255, 0, 255, 0, 191, 0, 255, 0, 64, 0, 0, 0, 0])
        #expect(IconResize.rgba(pixels, width: 2, height: 1, toWidth: 2, height: 1) == pixels)
        #expect(IconResize.rgba(Data(), width: 3, height: 1, toWidth: 2, height: 2) == Data(count: 16))
        #expect(IconResize.rgba(pixels, width: 2, height: 1, toWidth: 0, height: 1).isEmpty)
    }

    @Test func sharingIntegerReductionsProducesSameStrikesAsIndependentResizes() throws {
        for (w, h) in [(64, 64), (96, 72), (43, 61), (3, 4)] {
            let bytes = Data((0..<(w * h * 4)).map { UInt8(truncatingIfNeeded: $0 * 197) })
            let icon = try #require(AppIcon(width: w, height: h, rgba: bytes))
            let (small, big) = IconResize.pair(bytes, width: w, height: h, small: 13, big: 28)
            #expect(small == icon.resized(width: 13, height: 13)?.rgba)
            #expect(big == icon.resized(width: 28, height: 28)?.rgba)
        }
    }

    @Test func pngLoadPreservesAspectRatioAndRejectsInvalidInput() throws {
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGNg+M/w/z8DAwMAD/kC/nlhB4sAAAAASUVORK5CYII="))
        let original = try TrayIcon.fromPNG(png)
        #expect(original.width == 2 && original.height == 1 && original.isValid)
        let icon = try TrayIcon.fromPNGResized(png, sizePx: 5)
        #expect(icon.width == 5 && icon.height == 3)
        #expect(try TrayIcon.fromPNGResized(png, sizePx: 2) == original)
        #expect(throws: TrayError.backend("tray icon dimensions must be non-zero")) {
            try TrayIcon.fromPNGResized(png, sizePx: 0)
        }
        #expect(throws: TrayError.backend("tray icon target size 8193 exceeds maximum side 8192")) {
            try TrayIcon.fromPNGResized(png, sizePx: 8193)
        }
        var oversized = png
        oversized.replaceSubrange(16..<20, with: [0, 0, 32, 1])
        #expect(throws: TrayError.backend("tray icon dimensions 8193x1 exceed maximum side 8192")) {
            try TrayIcon.fromPNG(oversized)
        }
        #expect(throws: TrayError.self) { try TrayIcon.fromPNG(Data([1, 2, 3])) }
    }
}
