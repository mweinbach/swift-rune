import Testing
import Rune

/// Non-decoder APIs remain available to an application importing only Rune,
/// including when SwiftPM builds the package without the DesktopMedia trait.
@Suite("Pixel and surface APIs independent of desktop decoding")
struct MediaDefaultParityTests {
    @Test func publicPlacementAndCaptureColor() throws {
        let pixels = Pixels()
        let styled: El<Void> = el().size(64, 48).pixelsFit(pixels, .fill)
            .surfaceAnchor(.start, .end).surfaceUnscaled(true)
        #expect(styled.surfacePlace == SurfacePlace(anchor: (.start, .end), unscaled: true))
        let placement = try #require(SurfaceFit.fit.placement(
            .anchored(.start, .center), elementSize: [64, 48], imageSize: (32, 16)
        ))
        #expect(placement.rect == [0, 8, 64, 32])
        #expect(placement.crop == [0, 0, 1, 1])
        let color = captureColorInfo(.rgba8Unorm, srgbBlend: true)
        #expect(color == SurfaceColorInfo(matrix: .bt709, transfer: .srgb, gamut: .srgb))
    }

    @Test func nativeSurfaceAndValueBudgets() {
        let video: El<Void> = el().size(64, 48).nativeSurface(NativeSurface(), .fit)
        #expect(video.surfacePlace == .centered)
        #expect(MemoryLayout<El<Void>>.stride <= 512)
        #expect(MemoryLayout<Tx>.stride <= 1048)
    }
}
