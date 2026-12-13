import Testing
import RuneRef
@testable import Rune
#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal
#endif

@Suite("Retained loop pixel checks")
struct LoopPixelCheckTests {
    @Test func comparesPixelsOnceAndIgnoresRowPadding() {
        let kept = [UInt8](repeating: 0, count: 3 * 20)
        var full = kept
        full[0] = 2
        full[12] = 255
        full[25] = 9
        full[26] = 17
        full[51] = 3
        full[59] = 225
        func compare(_ bytes: [UInt8], rowBytes: Int = 20) -> LoopPixelDifference? {
            kept.withUnsafeBytes { a in
                bytes.withUnsafeBytes { b in
                    LoopPixelDifference.measure(kept: a, whole: b, width: 3, height: 3, rowBytes: rowBytes)
                }
            }
        }
        #expect(compare(full) == LoopPixelDifference(differing: 3, overTwo: 2, bounds: [1, 1, 3, 3]))
        #expect(compare(kept) == LoopPixelDifference())
        #expect(compare(full, rowBytes: 11) == nil)
        #expect(compare(Array(full.prefix(43))) == nil)
        let monitor = LoopPixelMonitor()
        monitor.record(LoopPixelDifference(differing: 1), rects: [])
        #expect(monitor.report.differed == 1)
        #expect(monitor.report.last?.bounds == nil)
    }

    private func step() -> (RenderFrame, RenderFrame) {
        var original = RenderFrame(
            width: 512, height: 256, srgbBlend: true, instances: [
                .init(rect: [0, 0, 512, 256], fill: [0, 0, 0, 1], params: [0, KIND_RECT, 0, 1]),
                .init(rect: [24, 30, 16, 16], fill: [1, 0, 0, 1], params: [0, KIND_RECT, 0, 1])
            ]
        )
        original.glyphPageRevisions = [1]
        original.imagePageRevisions = [1]
        original.imageDamage = .none
        var stream = InstanceStream(paint: 1, generation: UploadSerial.next(), scaleBits: Float(1).bitPattern,
                                    viewportBits: [Float(512).bitPattern, Float(256).bitPattern],
                                    textEmitKey: 0, glyphResets: 0)
        original.instanceStream = stream
        var patched = original
        patched.instances[1].fill = [1, 1, 1, 1]
        stream.recordPatch([1])
        patched.instanceStream = stream
        return (original, patched)
    }

    private func verify(_ report: LoopPixelMonitor.Report, spoil: Bool) {
        #expect(report.checked == 1)
        #expect(report.differed == (spoil ? 1 : 0))
        if spoil {
            #expect(report.last == LoopPixelDifference(differing: 256, overTwo: 256, bounds: [24, 30, 40, 46]))
        } else {
            #expect(report.last == LoopPixelDifference())
        }
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test @MainActor func comparesGLBackingsAndKeepsTheActuallyPresentedFrame() throws {
        guard !FrameDamage.wholeFrames else { return }
        for spoil in [false, true] {
            try withTestGLTarget { renderer, capture in
                let monitor = LoopPixelMonitor(spoil: spoil)
                renderer.loopPixelCheck = GLLoopPixelCheck(monitor)
                func draw(_ frame: RenderFrame) throws -> Frame {
                    try capture(frame.width, frame.height) { try renderer.draw(frame) }
                }
                let (original, patch) = step()
                let initial = try draw(original)
                _ = try draw(original)
                #expect(monitor.report.checked == 0)
                let shown = try draw(patch)
                #expect(renderer.presentedDamageRects() != nil)
                #expect(shown.rgba.elementsEqual(initial.rgba) == spoil)
                // A final frame may have no successor to drain its PBOs.
                renderer.releaseDamageCopy()
                verify(monitor.report, spoil: spoil)
                let rebuilt = try draw(patch)
                #expect(!rebuilt.rgba.elementsEqual(initial.rgba))
                #expect(renderer.presentedDamageRects() == nil)
                #expect(monitor.report.checked == 1)
            }
        }
    }
    #endif

    #if canImport(Metal) && canImport(QuartzCore)
    @Test @MainActor func comparesMetalRetainedBackingWithWholeFrame() throws {
        guard !FrameDamage.wholeFrames, let device = MTLCreateSystemDefaultDevice() else { return }
        for spoil in [false, true] {
            let monitor = LoopPixelMonitor(spoil: spoil)
            let renderer = try MetalRenderer(device: device)
            renderer.renderEngine.loopPixelCheck = MetalLoopPixelCheck(monitor)
            func draw(_ frame: RenderFrame) throws -> Frame {
                try renderer.renderEngine.renderOffscreen(frame, commandQueue: renderer.commandQueue) { dst, buffer in
                    try renderer.encodeUI(frame: frame, into: dst, commandBuffer: buffer, automaticDamage: true).get()
                }
            }
            let (original, patch) = step()
            let initial = try draw(original)
            _ = try draw(original)
            let shown = try draw(patch)
            #expect(renderer.presentedDamageRects() != nil)
            #expect(shown.rgba.elementsEqual(initial.rgba) == spoil)
            renderer.releaseDamageCopy()
            verify(monitor.report, spoil: spoil)
        }
    }
    #endif
}
