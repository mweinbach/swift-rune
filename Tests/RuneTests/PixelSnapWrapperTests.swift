import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Pixel snapping through empty scale wrappers")
struct PixelSnapWrapperTests {
    private typealias Edges = SIMD4<Float>

    private func snapped(_ points: Edges, dpi: Float) -> Edges {
        let grid = (points * (dpi * 64)).rounded(.toNearestOrAwayFromZero) / 64
        return (grid + 0.5).rounded(.down)
    }

    private func paint(_ rt: Runtime<Int>, at time: Double, software: Bool) throws -> Edges {
        let rect: Edges
        if software {
            let scene = rt.frame(at: time)
            rect = try #require(scene.primitives.first { $0.kind == .roundedRect && $0.fill.w > 0 }).rect
        } else {
            let frame = rt.renderFrame(at: time)
            rect = try #require(frame.instances.first { $0.params.y == KIND_RECT && $0.fill.w > 0 }).rect
        }
        return Edges(rect.x, rect.y, rect.x + rect.z, rect.y + rect.w)
    }

    @Test(arguments: [false, true], [Float(1), 1.25, 1.5, 2])
    func emptyScaledWrapperPaintsAndHitsDescendants(software: Bool, dpi: Float) throws {
        for mode in 0...2 {
            let zoom = Live(Float(1))
            let offset = mode == 1 ? Vec2(14.1, 9.2) : .zero
            let pan = Live(offset)
            let rt = Runtime(state: 0, viewport: Vec2(320, 240), pixelScale: dpi) { _, _ in
                var wrapper: El<Int> = el().key("wrap").absolute(x: 20, y: 16).pixelSnap()
                wrapper = mode == 2 ? wrapper.scale(0.5) : wrapper.liveScale(zoom)
                if mode == 1 { wrapper = wrapper.liveOffset(pan) }
                let child: El<Int> = el().key("child").absolute(x: 40.2, y: 20.2).size(100, 60)
                    .bg(.white).onPress { $0 += 1 }
                return el().size(320, 240).child(wrapper.child(child))
            }
            var edges = try paint(rt, at: 0, software: software)
            if mode != 2 {
                zoom.set(0.5)
                for step in 1...24 {
                    edges = try paint(rt, at: Double(step) / 60, software: software)
                }
            }
            let wrapper = try #require(rt.elements().first { $0.key == "wrap" })
            #expect(wrapper.rect[2] == 0 && wrapper.rect[3] == 0)
            let child = try #require(rt.elements().first { $0.key == "child" })
            let x: Float = 20 + offset.x + 40.2 * 0.5
            let y: Float = 16 + offset.y + 20.2 * 0.5
            let target: [Float] = [x, y, 50, 30]
            for index in 0..<4 {
                #expect(abs(child.rect[index] - target[index]) <= 1 / Float(32))
            }
            #expect(edges == snapped(Edges(x, y, x + 50, y + 30), dpi: dpi))
            for (idx, position) in [Vec2(x + 25, y + 15), Vec2(135 + offset.x, 81 + offset.y)].enumerated() {
                let time = 0.5 + Double(idx) * 0.1
                rt.pointerMove(to: position, at: time)
                rt.pointerDown(at: position, at: time)
                rt.pointerUp(at: position, at: time)
                _ = try paint(rt, at: time, software: software)
                #expect(rt.state == 1)
            }
        }
    }

    @Test(arguments: [false, true], [Float(1), 1.5, 2])
    func oneZeroAxisPreservesExplicitPivot(software: Bool, dpi: Float) throws {
        let cases: [(Vec2, Vec2)] = [
            (Vec2(0, 80), Vec2(0.5, 0.5)), (Vec2(0, 80), Vec2(0, 1)),
            (Vec2(0, 1), Vec2(0.5, 0.5)), (Vec2(80, 0), Vec2(0.5, 0.5)),
            (Vec2(80, 0), Vec2(1, 0)), (Vec2(1, 0), Vec2(0.5, 0.5)),
            (Vec2(120, 80), Vec2(0.5, 0.5))
        ]
        for (size, origin) in cases {
            let rt = Runtime(state: 0, viewport: Vec2(240, 200), pixelScale: dpi) { _, _ in
                el().size(240, 200).child(el().absolute(x: 20, y: 20)
                    .size(size.x, size.y).origin(origin.x, origin.y).scale(0.5).pixelSnap()
                    .child(el().absolute(x: 30.2, y: 24.3).size(80, 40).bg(.white)))
            }
            let edges = try paint(rt, at: 0, software: software)
            let x = 20 + size.x * origin.x
            let y = 20 + size.y * origin.y
            let pivot = Edges(x, y, x, y)
            let expected = pivot + (Edges(50.2, 44.3, 130.2, 84.3) - pivot) * 0.5
            #expect(edges == snapped(expected, dpi: dpi))
        }
    }

    @Test(arguments: [false, true])
    func zoomGlidesThenSnapsAcrossEmptyWrapper(software: Bool) throws {
        let zoom = Live(Float(1))
        let rt = Runtime(state: 0, viewport: Vec2(320, 240), pixelScale: 1.5) { _, _ in
            el().size(320, 240).child(el().absolute(x: 20, y: 16).pixelSnap().liveScale(zoom)
                .child(el().absolute(x: 40.2, y: 20.2).size(100, 60).bg(.white)))
        }
        var edges = try paint(rt, at: 0, software: software)
        var fractional = 0
        for step in 1...60 {
            if step <= 30 { zoom.set(1 - 0.5 * (Float(step) / 30)) }
            edges = try paint(rt, at: Double(step) / 120, software: software)
            if (6...30).contains(step) && edges != edges.rounded(.toNearestOrAwayFromZero) { fractional += 1 }
        }
        #expect(fractional > 10)
        #expect(edges == edges.rounded(.toNearestOrAwayFromZero))
        #expect(edges.z - edges.x == 75 && edges.w - edges.y == 45)
    }
}
