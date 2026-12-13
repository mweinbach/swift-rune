import Rune
import RuneMotion
import Testing

@MainActor
struct MirroredFiniteSlideTests {
    @Test func onlyOptedInRtlSlidesReverse() throws {
        for (dir, mirror, left): (Direction, Bool, Float) in [(.ltr, true, 0), (.rtl, true, 50), (.rtl, false, 0)] {
            let runtime = Runtime(state: 0, viewport: Vec2(100, 8)) { _, _ in
                let spec = LoopSpec.slide(period: 1, from: .zero, to: Vec2(-1, 0)).easing(.linear)
                let bar: El<Int> = el().key("bar").wFull().hFull().bg(.white)
                    .looping(spec).loopTimes(1).mirrorInRtl(mirror)
                return row().size(100, 8).dir(dir).clipSoft(0).child(bar)
            }
            func visible() throws -> [Float] {
                try #require(runtime.elements().first { $0.key == "bar" }).visible
            }
            _ = runtime.frameStep(dt: 0)
            #expect(abs(try visible()[2] - 100) < 0.05)
            _ = runtime.frameStep(dt: 0.5)
            let middle = try visible()
            #expect(abs(middle[0] - left) < 0.05)
            #expect(abs(middle[2] - 50) < 0.05)
            _ = runtime.frameStep(dt: 0.5)
            #expect(try visible()[2] < 0.05)
        }
    }
}
