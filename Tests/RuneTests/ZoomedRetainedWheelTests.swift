import Testing
@testable import Rune
import RuneMotion

@MainActor
@Suite("Wheel glides at a fractional view zoom")
struct ZoomedRetainedWheelTests {
    private func makeRuntime() -> Runtime<Void> {
        let runtime = Runtime(state: (), viewport: Vec2(240, 200), pixelScale: 1) { _, cx in
            cx.zoom(1.25)
            let cards: [El<Void>] = (0..<24).map { i in
                el().key("zr-\(i)").size(140, 28).bg(i.isMultiple(of: 2) ? .white : .black)
            }
            let columns: [El<Void>] = (0..<20).map { i in
                el().key("zc-\(i)").size(40, 24).bg(i.isMultiple(of: 2) ? .white : .black)
            }
            let spec = RetainedLayerSpec(id: 14).withScroll(.vertical(.vertical(0, 720), initialY: 0))
            return el().sizeFull().bg(.black)
                .child(col().key("zoom-scroll").absolute(x: 8, y: 8).size(160, 100)
                    .scroll(stickBottom: false).children(cards).retainedLayer(spec))
                .child(row().key("zoom-scroll-x").absolute(x: 8, y: 116).size(160, 32)
                    .scrollX().children(columns))
        }
        runtime.setWheelGlide(true)
        _ = runtime.renderFrame(at: 0)
        for _ in 0..<16 { _ = runtime.renderFrame(at: runtime.currentTime + FrameClock.resumeStep) }
        return runtime
    }

    @Test func presentationAndBothScrollAxesShareOneDevicePixelGrid() throws {
        let pose = makeRuntime()
        let reference = makeRuntime()
        #expect(pose.inputScale() == 1.25)
        #expect(reference.inputScale() == 1.25)
        let size = SIMD2<UInt32>(240, 200)
        _ = try pose.presentArmPoseHeadless(size)
        let notch = WheelEvent(dy: -37, precise: false, notch: true, x: 80, y: 50)
        pose.wheelEvent(notch, now: pose.currentTime)
        reference.wheelEvent(notch, now: reference.currentTime)
        var samples = 0
        for _ in 0..<64 {
            _ = try pose.presentStepPoseHeadless(size)
            samples += 1
            _ = reference.renderFrame(at: reference.currentTime + FrameClock.resumeStep)
            let position = try #require(pose.scrollOffsetF64(forKey: "zoom-scroll")).y
            let normal = try #require(reference.scrollOffsetF64(forKey: "zoom-scroll")).y
            let presented = try #require(pose.presentLatestFrame()?.layer(14)).scrollOffset.y
            #expect(abs(position - normal) <= 0.0001)
            #expect(abs(position - Double(presented)) <= 0.0001)
            if !pose.retainedPresentAnimating { break }
        }
        #expect(samples > 1)
        #expect(!pose.retainedPresentAnimating)
        let target = (37.0 * 1.25).rounded() / 1.25
        for runtime in [pose, reference] {
            let y = try #require(runtime.scrollOffsetF64(forKey: "zoom-scroll")).y
            #expect(abs(y - target) < 0.00001)
        }
        reference.wheelEvent(WheelEvent(dx: -37, dy: 0, precise: false, notch: true, x: 80, y: 130),
                             now: reference.currentTime)
        for _ in 0..<64 { _ = reference.renderFrame(at: reference.currentTime + FrameClock.resumeStep) }
        let x = try #require(reference.scrollOffsetF64(forKey: "zoom-scroll-x")).x
        #expect(abs(x - target) < 0.00001)
    }
}
