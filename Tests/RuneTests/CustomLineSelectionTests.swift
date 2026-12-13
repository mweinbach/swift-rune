import Foundation
import Testing
@testable import Rune

@Suite("Custom line selection and private display geometry")
struct CustomLineSelectionTests {
    @Test(arguments: [Float(1), 1.25, 2])
    func hardBreakAddsAVisibleSelectionAtTheLogicalEnd(_ scale: Float) {
        let ascii = MeasuredLine(bytes: 0..<1, end: .hardBreak, top: 0, height: 20, baseline: 16,
                                 advance: 10, clusters: [VisualCluster(bytes: 0..<1, x: 0..<10)])
        let layout = CustomTextLayout(MeasuredText(lines: [ascii]), scale: scale)
        #expect(layout.rangeBoxes(1..<2).map(\.rect) == [SIMD4<Float>(10, 0, 5, 20) * scale])
        #expect(layout.rangeBoxes(0..<2).map(\.rect) == [SIMD4<Float>(0, 0, 15, 20) * scale])
        #expect(layout.endByte(in: "a\r\nb") == 3)
        #expect(layout.endByte(in: "a\rb") == 2)
        #expect(layout.endByte(in: "a\nb") == 2)
        #expect(layout.endByte(in: "ab") == 1)

        let rtl = MeasuredLine(bytes: 0..<4, end: .hardBreak, top: 0, height: 20, baseline: 16,
                               advance: 20, clusters: [
                                VisualCluster(bytes: 2..<4, x: 80..<90),
                                VisualCluster(bytes: 0..<2, x: 90..<100)
                               ], carets: [CaretStop(byte: 0, x: 100), CaretStop(byte: 2, x: 90), CaretStop(byte: 4, x: 80)])
        let reverse = CustomTextLayout(MeasuredText(lines: [rtl]), scale: scale)
        #expect(reverse.rangeBoxes(4..<5).map(\.rect) == [SIMD4<Float>(75, 0, 5, 20) * scale])
        #expect(reverse.rangeBoxes(0..<5).map(\.rect) == [SIMD4<Float>(75, 0, 25, 20) * scale])
        #expect(reverse.endByte(in: "a") == nil)
        #expect(reverse.endByte(in: "") == 0)
    }

    @Test(arguments: [Float(1), 1.25, 2])
    func disjointVisualRunsStaySeparateEvenAcrossSmallRealGaps(_ scale: Float) {
        let clusters = [0, 1, 4, 5, 3, 2].enumerated().map { visual, logical in
            VisualCluster(bytes: logical..<(logical + 1), x: Float(visual * 10)..<Float((visual + 1) * 10))
        }
        let mixed = MeasuredLine(bytes: 0..<6, top: 0, height: 20, baseline: 16, advance: 60, clusters: clusters)
        let layout = CustomTextLayout(MeasuredText(lines: [mixed]), scale: scale)
        #expect(layout.rangeBoxes(0..<4).map(\.rect) == [SIMD4<Float>(0, 0, 20, 20) * scale,
                                                        SIMD4<Float>(40, 0, 20, 20) * scale])
        #expect(layout.rangeBoxes(4..<6).map(\.rect) == [SIMD4<Float>(20, 0, 20, 20) * scale])
        var fine = mixed
        fine.clusters = [
            VisualCluster(bytes: 0..<1, x: 0..<10),
            VisualCluster(bytes: 4..<5, x: 10..<10.1),
            VisualCluster(bytes: 1..<2, x: 10.1..<20)
        ]
        let tiny = CustomTextLayout(MeasuredText(lines: [fine]), scale: scale)
        #expect(tiny.rangeBoxes(0..<2).count == 2)
        fine.clusters.remove(at: 1)
        let rounded = CustomTextLayout(MeasuredText(lines: [fine]), scale: scale)
        #expect(rounded.rangeBoxes(0..<2).count == 1)
    }

    @Test func customProviderDoesNotSeeSecretPlaintextOrForcedRTL() {
        final class Probe: TextMeasurer, @unchecked Sendable {
            private let lock = NSLock()
            private var calls = [String]()
            var displays: [String] { lock.withLock { calls } }
            func layout(_ request: TextMeasureRequest) -> MeasuredText? {
                lock.withLock { calls.append(request.display) }
                return nil
            }
        }
        let system = TextSystem(), probe = Probe()
        system.setMeasurer(probe)
        let style = TextStyle(size: 14)
        _ = system.layoutKeyed(retaining: nil, text: "private", style: style, maxWidth: 100,
                               pixelScale: 1, emitGlyphs: false, keep: .secret)
        _ = system.shape(text: "forced", style: RichLayoutOptions().flow(.rtl).applying(to: style, wrapping: false),
                         maxWidth: nil, pixelScale: 1)
        #expect(probe.displays.isEmpty)
        _ = system.layoutKeyed(retaining: nil, text: "••••", style: style, maxWidth: 100, pixelScale: 1,
                               emitGlyphs: false, keep: .secret, maskedDisplay: true)
        #expect(probe.displays == ["••••"])
    }
}
