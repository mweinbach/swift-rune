import Testing
import RuneMotion
@testable import Rune

@Suite struct RigidWheelSnapTests {
    @Test func retryRetainsTheCurrentWheelSnapUntilTheNextFrame() {
        var g = PixelSnap.Glides()
        let size = SIMD2<Float>(300, 300)
        let scroll = NodeId(1), sibling = NodeId(2)
        g.beginFrame(t: 0, size: size)
        for id in [scroll, sibling] {
            _ = g.rigidGlide(id, raw: .zero, movingHint: .init())
        }
        g.snapRigidY(scroll)
        g.beginFrame(t: 1 / 60, size: size)
        let frame = g.frame
        let raw = SIMD2<Float>(0, -133.3333)
        let first = g.rigidGlide(scroll, raw: raw, movingHint: .init())
        #expect(!first.gliding.any)
        #expect(g.anySnappedYThisFrame() && g.snappedYThisFrame(scroll))
        #expect(!g.snappedYThisFrame(sibling))
        g.easing = true
        g.retrying = true
        g.beginFrame(t: 1 / 60, size: size)
        g.retrying = false
        #expect(!g.isEasing)
        #expect(g.frame == frame)
        #expect(g.anySnappedYThisFrame() && g.snappedYThisFrame(scroll))
        let second = g.rigidGlide(scroll, raw: raw, movingHint: .init())
        #expect(!second.gliding.y && g.snappedYThisFrame(scroll))
        g.beginFrame(t: 2 / 60, size: size)
        #expect(!g.anySnappedYThisFrame())
        #expect(!g.snappedYThisFrame(scroll))
    }

    @Test func movingInsteadOfSnappingDoesNotSuppressDescendantGlides() {
        var g = PixelSnap.Glides()
        g.beginFrame(t: 0, size: .init(300, 300))
        _ = g.rigidGlide(NodeId(1), raw: .zero, movingHint: .init())
        g.snapRigidY(NodeId(1))
        let result = g.rigidGlide(NodeId(1), raw: .init(0, 0.25), movingHint: .init(false, true))
        #expect(result.gliding.y)
        #expect(!g.anySnappedYThisFrame())
    }
}
