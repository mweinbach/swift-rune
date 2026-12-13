#if canImport(CRuneOffscreenGL) || canImport(Metal)
import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("GPU-scrolled virtual rows and refill boundaries", .serialized)
struct RetainedVirtualPoseGPUTests {
    private final class Document {
        var views = 0
        let count: Int
        init(_ count: Int) { self.count = count }
    }

    private func list(_ scale: Float, count: Int, retained: Bool) -> Runtime<Document> {
        Runtime(state: Document(count), viewport: Vec2(260, 220), pixelScale: scale) { document, _ in
            document.views += 1
            let rows: El<Document> = col().key("bands").wFull().gap(4).growth().virtualRows(
                document.count, 36, key: { _, i in "band-\(i)" }
            ) { _, i in
                let height: Float = [32, 44, 28][i % 3]
                let bg = i.isMultiple(of: 2) ? Color(r: 0.2, g: 0.34, b: 0.54) : Color(r: 0.25, g: 0.44, b: 0.36)
                let label = String(format: "fn band_%04d() { wrap_line(%d); }", i, i)
                return el().size(184, height).bg(bg).clipX().clipY()
                    .child(el().absolute(x: 6 + Float(i % 4) * 10, y: 4)
                        .size(36, height - 4).bg(Color(r: 0.88, g: 0.36, b: 0.32)))
                    .child(text(label).font(TextStyle(size: 12, weight: 400)).color(.white))
            }
            let spec = RetainedLayerSpec(id: 1).withScroll(.vertical(.vertical(0, 0), initialY: 0))
            let scroll: El<Document> = col().key("code-scroller").absolute(x: 20, y: 20).size(200, 160)
                .bg(Color(r: 0.12, g: 0.16, b: 0.23)).border(2, Color(r: 0.84, g: 0.66, b: 0.24))
                .scroll().child(rows)
            return el().sizeFull().bg(Color(r: 0.06, g: 0.08, b: 0.11)).child(retained ? scroll.retainedLayer(spec) : scroll)
        }
    }

    private func wheel(_ runtime: Runtime<Document>, _ dy: Float, at time: Double, began: Bool = false) {
        runtime.wheelEvent(WheelEvent(dy: dy, precise: true, notch: false, phase: began ? .began : .changed,
                                      x: 100, y: 100), now: time)
    }

    private func scrollY(_ runtime: Runtime<Document>) -> Double {
        runtime.scrollOffset64(forKey: "code-scroller").y
    }

    private func driver(_ gpu: OffscreenGPURenderer) -> any PoseRenderer {
        #if canImport(Metal)
        gpu.metal
        #else
        gpu.gl
        #endif
    }

    private func arm(_ runtime: Runtime<Document>, _ gpu: OffscreenGPURenderer, at now: Double) throws -> [UInt8] {
        let bridge = try #require(runtime.presentBridge)
        let renderer = driver(gpu)
        bridge.requestLazyPoseArm()
        let frame = runtime.retainedHostFrame(renderer, at: now, refreshHz: 120) { runtime.renderFrame(at: now) }
        let image = try gpu.renderOffscreen(frame)
        runtime.submittedWithoutClock()
        try #require(bridge.armedPoseLayer?.virtualWindow != nil)
        try #require(renderer.isPoseArmed())
        return image.rgba
    }

    private func pose(_ runtime: Runtime<Document>, _ gpu: OffscreenGPURenderer, at now: Double) throws -> [UInt8] {
        let renderer = driver(gpu)
        let writes = renderer.pose16BWrites()
        let before = try #require(gpu.uploadFastPathSnapshot())
        let frame = runtime.retainedHostFrame(renderer, at: now, refreshHz: 120) {
            Issue.record("Admitted scroll pose entered ordinary painting")
            return runtime.renderFrame(at: now)
        }
        try #require(runtime.presentPoseState().pendingPlan != nil)
        let image = try gpu.renderOffscreen(frame)
        runtime.submittedWithoutClock()
        let after = try #require(gpu.uploadFastPathSnapshot())
        #expect(before.writeCalls == after.writeCalls)
        #expect(before.uploadedBytes == after.uploadedBytes)
        #expect(renderer.pose16BWrites() == writes + 1)
        return image.rgba
    }

    private func assertPixels(_ got: [UInt8], _ want: [UInt8], at scale: Float, step: Int) {
        guard got != want else { return }
        var different = 0, maximum = 0
        for i in 0..<min(got.count, want.count) where got[i] != want[i] {
            different += 1
            maximum = max(maximum, abs(Int(got[i]) - Int(want[i])))
        }
        Issue.record("Scale \(scale) step \(step) has \(different) changed channels and max difference \(maximum)")
    }

    @Test(arguments: [Float(1), 1.5, 2])
    func refillAndReverse(_ scale: Float) throws {
        let runtime = list(scale, count: 300, retained: true)
        let plain = list(scale, count: 300, retained: false)
        let gpu = try OffscreenGPURenderer(), oracle = try OffscreenGPURenderer()
        runtime.setPaintKeepStrict(true)
        // Swift's indexed lists build overscan over bounded cold-start passes.
        // Never arm from a viewport that still has unmeasured pending rows.
        for list in [runtime, plain] {
            for _ in 0..<8 {
                _ = list.renderFrame(at: 0)
                guard list.virtualFill.isFilling else { break }
                #expect(list.presentBridge?.contents.first?.virtualWindow == nil)
            }
            try #require(!list.virtualFill.isFilling)
            #expect(list.state.views == 1)
        }
        let first = try arm(runtime, gpu, at: 0)
        let expected = try oracle.renderOffscreen(oracle.frame(plain, at: 0))
        assertPixels(first, expected.rgba, at: scale, step: -1)
        let initialViews = runtime.state.views
        let gesture: [Float] = [-12, -12, -12, -32, -12, -12, -44, -10, 14, -16, 48, 10, -12]
        var poses = 0, refills = 0
        for (step, dy) in gesture.enumerated() {
            let time = Double(step + 1) / 120
            let before = scrollY(runtime)
            wheel(runtime, dy, at: time, began: step == 0)
            wheel(plain, dy, at: time, began: step == 0)
            #expect(abs(scrollY(runtime) - (before - Double(dy))) < 0.0001)
            let image: [UInt8]
            if (try? runtime.canPoseOnlyFrame()) != nil {
                poses += 1
                image = try pose(runtime, gpu, at: time)
            } else {
                refills += 1
                #expect(runtime.presentBridge?.wantsLazyPoseArm == true)
                for _ in 0..<8 {
                    _ = runtime.renderFrame(at: time)
                    if !runtime.isAnimating && !runtime.hasPendingCommit { break }
                }
                #expect(runtime.paintKeepMismatches == 0)
                image = try arm(runtime, gpu, at: time)
            }
            let reference = try oracle.renderOffscreen(oracle.frame(plain, at: time))
            #expect(abs(scrollY(runtime) - scrollY(plain)) < 0.0001)
            assertPixels(image, reference.rgba, at: scale, step: step)
        }
        #expect(poses >= 9)
        #expect(refills >= 2)
        #expect(runtime.state.views == initialViews)
    }

    @Test func scrolledSceneOriginDoesNotDoubleTranslate() throws {
        let runtime = list(1, count: 400, retained: true)
        let plain = list(1, count: 400, retained: false)
        for list in [runtime, plain] {
            _ = list.renderFrame(at: 0)
            list.update(at: 0) { _, tx in tx.scrollToInstant("code-scroller", x: 0, y: 6_400) }
            for i in 1...16 { _ = list.renderFrame(at: Double(i) / 120) }
        }
        let gpu = try OffscreenGPURenderer(), oracle = try OffscreenGPURenderer()
        #expect(runtime.flatNodes.contains { $0.virtualWindowSnapOriginY >= 4_096 })
        _ = try arm(runtime, gpu, at: 0.2)
        wheel(runtime, -16, at: 0.21, began: true)
        try runtime.canPoseOnlyFrame()
        let image = try pose(runtime, gpu, at: 0.21)
        wheel(plain, -Float(scrollY(runtime) - scrollY(plain)), at: 0.21, began: true)
        let reference = try oracle.renderOffscreen(oracle.frame(plain, at: 0.21))
        assertPixels(image, reference.rgba, at: 1, step: 0)
    }
}
#endif
