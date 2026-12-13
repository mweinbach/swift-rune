import Testing
@testable import Rune

@Suite
@MainActor
struct PointerMoveRoutingTests {
    private struct Model {
        var path: [String] = []
        var samples: [PointerPress] = []
        var shield = false
    }

    @Test(arguments: [false, true])
    func reportsTopBranchOnceInPaintOrder(native: Bool) {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 160), pixelScale: 2) { _, _ in
            el().size(200, 160)
                .onPointerMove { state, _, _ in state.path.append("root") }
                .child(el().size(140, 130).absolute(x: 0, y: 0)
                    .onPointerMove { state, _, _ in state.path.append("under") })
                .child(el().size(60, 40).absolute(x: 40, y: 40).scale(2)
                    .onPointerMove { state, event, _ in
                        state.path.append("front")
                        state.samples.append(event)
                    })
                // Decoration alone does not intercept a lower hit.
                .child(el().size(100, 120).bg(.white).absolute(x: 0, y: 0))
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        #expect(rt.layoutObservers.hasPointerMove)
        #expect(rt.observePointer(at: Vec2(70, 60), mods: Mods(shift: true), at: 1))
        #expect(rt.state.path == ["root", "front"])
        let sample = rt.state.samples.first
        #expect(sample?.local == Vec2(30, 20))
        #expect(sample?.elementSize == Vec2(60, 40))
        #expect(sample?.window == Vec2(70, 60))
        #expect(sample?.mods == Mods(shift: true))
        #expect(!rt.observePointer(at: Vec2(70, 60), at: 2))
        #expect(rt.observePointer(at: Vec2(4, 4), at: 3))
        #expect(rt.state.path == ["root", "front", "root", "under"])
    }

    @Test(arguments: [false, true])
    func unrelatedHandlersAndObservationStayQuietBehindAHit(native: Bool) {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 160), pixelScale: 1) { state, _ in
            let shield: El<Model> = el().size(120, 80).absolute(x: 0, y: 0)
            return el().size(200, 160)
                .child(el().size(160, 100).absolute(x: 0, y: 0)
                    .onPointerMove { state, _, _ in state.path.append("under") })
                .child(state.shield ? shield.onMiddlePress { _ in } : shield)
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        #expect(rt.observePointer(at: Vec2(4, 4), at: 1))
        #expect(rt.state.path == ["under"])
        rt.state.shield = true
        rt.invalidate()
        if native { _ = rt.renderFrame(at: 2) } else { _ = rt.frame(at: 2) }
        rt.pointerMove(to: Vec2(20, 40), at: 3)
        #expect(!rt.observePointer(at: Vec2(21, 41), at: 4))
        #expect(rt.state.path == ["under"])
    }

    @Test func overflowChildDoesNotExpandTheParentMoveReceiver() {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 160), pixelScale: 1) { _, _ in
            el().size(200, 160)
                .child(el().size(32, 32)
                    .onPointerMove { state, _, _ in state.path.append("parent") }
                    .child(el().size(24, 24).absolute(x: 48, y: 8)
                        .onPointerMove { state, _, _ in state.path.append("child") }))
        }
        _ = rt.frame(at: 0)
        rt.pointerMove(to: Vec2(50, 12), at: 1)
        #expect(rt.state.path == ["child"])
    }

    @Test(arguments: [false, true])
    func dormantHandlerKeepsNoMoveRoleAndDenseHoverEdgesWake(native: Bool) {
        let rt = Runtime(state: Model(), viewport: Vec2(320, 320), pixelScale: 1) { _, _ in
            var root: El<Model> = el().size(320, 320)
            for i in 0..<256 {
                let x = Float(i % 16) * 20
                let y = Float(i / 16) * 20
                root = root.child(el().size(10, 10).absolute(x: x, y: y).hover(.white))
            }
            return root.child(el().size(80, 80).inert().onPointerMove { state, _, _ in
                state.path.append("inert")
            })
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        #expect(!rt.layoutObservers.hasPointerMove)
        #expect(rt.observePointer(at: Vec2(305, 305), at: 1))
        #expect(!rt.observePointer(at: Vec2(306, 306), at: 2))
        #expect(rt.observePointer(at: Vec2(316, 316), at: 3))
        #expect(!rt.observePointer(at: Vec2(317, 316), at: 4))
        #expect(rt.state.path.isEmpty)
    }
}
