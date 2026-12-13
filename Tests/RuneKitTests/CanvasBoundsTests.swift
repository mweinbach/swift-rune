@testable import Rune
import RuneKit
import Testing

@Suite("Canvas bounds, gesture ownership and headless bindings")
struct CanvasBoundsTests {
    @Test func thresholdAndCancelRestoreUntouchedFit() {
        var gesture = ZoomPanGesture.idle
        let began = zoomPanStep(&gesture, .down(view: .fit))
        #expect(began.isEmpty)
        let held = zoomPanStep(&gesture, .moved(travel: Vec2(1, 1)))
        #expect(held.isEmpty && !gesture.isPanning)
        let dragged = zoomPanStep(&gesture, .moved(travel: Vec2(4, 0)))
        #expect(dragged == [.pan(Vec2(4, 0))])
        #expect(gesture.isPanning)
        let cancel = zoomPanStep(&gesture, .cancel)
        #expect(cancel == [.restore(.fit)])
        #expect(!gesture.isPanning)
    }

    @Test func unboundedPanZoomAndFitRect() {
        var z = ZoomPan.unbounded()
        var tx = Tx()
        z.measure(.unbounded(Vec2(800, 600)))
        #expect(z.overflows)
        #expect(!z.fitted)
        let moved = z.panBy(Vec2(5000, -3200), tx: &tx)
        #expect(moved)
        #expect(z.resolved().pan == Vec2(5000, -3200))
        let at = Vec2(240, 180)
        let world = z.screenToWorld(at)
        z.zoomAt(2.5, at: at, tx: &tx)
        let after = z.screenToWorld(at)
        #expect(abs(world.x - after.x) < 0.001)
        #expect(abs(world.y - after.y) < 0.001)
        let back = z.worldToScreen(after)
        #expect(abs(back.x - at.x) < 0.001)
        #expect(abs(back.y - at.y) < 0.001)
        z.fitRect([100, 200, 1600, 600], tx: &tx)
        #expect(z.scale == 0.5)
        #expect(z.worldToScreen(Vec2(900, 500)) == Vec2(400, 300))
        #expect(z.panLiveBinding.get() == z.resolved().pan)
    }

    @Test func boundsClampAndInvalidZoomLeaveAnUntouchedFit() {
        var z = ZoomPan()
        var tx = Tx()
        let g = ZoomPanGeom(content: Vec2(400, 400), viewport: Vec2(200, 200), minScale: 0.5, maxScale: 4)
        z.measure(g)
        #expect(z.scale == 0.5)
        #expect(!z.overflows)
        z.zoomAt(.nan, at: Vec2(100, 100), tx: &tx)
        #expect(z.fitted)
        z.zoomAt(100, at: Vec2(100, 100), tx: &tx)
        #expect(z.scale == 4)
        let moved = z.panBy(Vec2(9999, -9999), tx: &tx)
        #expect(moved)
        #expect(z.resolved().pan == Vec2(700, -700))
        #expect(g.screenToWorld(scale: 0, pan: .zero, at: .zero).x.isFinite)
        #expect(g.zoomAbout(fromScale: 0, fromPan: .zero, targetScale: .nan, anchor: .zero) == nil)
    }

    @Test func touchWheelKeepsZeroAndClampedSamples() {
        var z = ZoomPan()
        func wheel(_ dx: Float, _ dy: Float, touch: Bool, atEdge: Bool = false) -> Bool {
            var tx = Tx()
            let event = WheelEvent(dx: dx, dy: dy, phase: dx == 0 ? .began : .changed, x: 160, y: 240, touch: touch)
            let claimed = z.handleWheel(event, tx: &tx)
            if touch && atEdge { #expect(tx.liveOnlyRequested) }
            return claimed
        }
        z.measure(ZoomPanGeom(content: Vec2(784, 600), viewport: Vec2(1000, 1000)))
        #expect(!wheel(0, 0, touch: false))
        #expect(!wheel(20, 10, touch: false))
        #expect(wheel(0, 0, touch: true, atEdge: true))
        #expect(wheel(20, 10, touch: true, atEdge: true))
        #expect(z.fitted)
        z.measure(ZoomPanGeom(content: Vec2(784, 600), viewport: Vec2(320, 480), minScale: 0.5))
        #expect(!wheel(0, 0, touch: false))
        #expect(wheel(0, 0, touch: true, atEdge: true))
        #expect(z.fitted)
        #expect(wheel(1_000, 0, touch: true))
        #expect(!z.fitted)
        #expect(z.contentRect()[0] == 0)
        #expect(!wheel(10, 0, touch: false))
        #expect(wheel(10, 0, touch: true, atEdge: true))
    }

    @Test func keyDecoderAndLegacyModifiedText() {
        let cmd = Mods(cmd: true)
        #expect(decodeZoomPanKey(.init(key: .text("+"))) == .zoomIn)
        #expect(decodeZoomPanKey(.init(key: .text("-"))) == .zoomOut)
        #expect(decodeZoomPanKey(.init(key: .text("0"))) == .fit)
        #expect(decodeZoomPanKey(.init(key: .command("="), mods: cmd)) == .zoomIn)
        #expect(decodeZoomPanKey(.init(key: .text("+"), mods: Mods(alt: true))) == nil)
        #expect(decodeZoomPanKey(.init(key: .text("+"), mods: cmd)) == nil)
        var z = ZoomPan.unbounded()
        z.measure(.unbounded(Vec2(400, 400)))
        var tx = Tx()
        let pan = WheelEvent(dx: 30, dy: -20, mods: Mods(ctrl: true, alt: true), x: 200, y: 200)
        let handled = z.handleWheel(pan, tx: &tx)
        #expect(handled && z.scale == 1)
        #expect(z.resolved().pan == Vec2(30, -20))
        for mods in [Mods(ctrl: true), cmd] {
            let before = z.scale
            let wheel = z.handleWheel(.init(dy: 20, mods: mods, x: 200, y: 200), tx: &tx)
            #expect(wheel && z.scale > before)
        }
        let legacy = z.handleKey(.init(key: .text("0"), mods: cmd), tx: &tx)
        #expect(legacy && z.fitted)
    }

    @Test @MainActor func bindCustomCanvasUsesComposedLens() throws {
        struct Graph { var camera = ZoomPan.unbounded() }
        struct Model { var graph = Graph() }
        let runtime = Runtime(state: Model(), viewport: Vec2(200, 200), pixelScale: 1, systemDark: true) { s, _ in
            let lens = Headless.Lens(\Model.graph).appending(\.camera)
            s.graph.camera.measure(.unbounded(Vec2(200, 200)))
            let pane: El<Model> = el().size(200, 200).key("pane").focusable()
            return bindCanvas(pane, lens: lens, focusKey: "pane")
        }
        runtime.frame(at: 0)
        runtime.wheel(WheelEvent(dx: 15, dy: -20), at: Vec2(100, 100), now: 0.01)
        runtime.frame(at: 0.02)
        #expect(runtime.state.graph.camera.resolved().pan == Vec2(15, -20))
        runtime.pointerDown(at: Vec2(60, 60), at: 0.04)
        runtime.pointerMove(to: Vec2(160, 60), at: 0.06)
        runtime.pointerUp(at: Vec2(160, 60), at: 0.08)
        runtime.frame(at: 0.1)
        #expect(runtime.state.graph.camera.resolved().pan == Vec2(115, -20))
        let info = try #require(runtime.elements().first { $0.key == "pane" })
        #expect(info.focused)
    }
}
