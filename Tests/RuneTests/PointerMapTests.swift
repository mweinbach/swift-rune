import Foundation
import Testing
@testable import Rune

/// Pointer positions arrive at the inverse presentation map before zoom.
/// The input geometry under test has two columns, each with two 100 pt rows.
@MainActor
@Suite
struct PointerMapTests {
    private struct Model {
        var zoom: Float = 1
        var offset: Float = 0
        var occluded = false
        var clicksA = 0
        var clicksB = 0
        var secondaryA = 0
        var middleA = 0
        var hoverA: [Bool] = []
        var drag: [Drag] = []
        var wheel: [WheelEvent] = []
    }

    private nonisolated static func panes(_ model: Model, _ cx: inout Cx<Model>) -> El<Model> {
        if model.zoom != 1 { cx.zoom(model.zoom) }
        let button: El<Model> = el().key("btn_a").size(100, 100)
            .onHoverChange { state, inside, _ in state.hoverA.append(inside) }
            .onPress { $0.clicksA += 1 }
            .onSecondaryPress { state, _, _ in state.secondaryA += 1 }
            .onMiddlePress { $0.middleA += 1 }
        let drag: El<Model> = el().key("drag_a").size(100, 100)
            .onDrag { state, event, _ in state.drag.append(event) }
        let scroll: El<Model> = col().key("scroll_b").size(200, 100)
            .scroll(ScrollSpec(stickBottom: false))
            .onWheel { state, event, _ in state.wheel.append(event); return false }
            .child(el().size(200, 600))
        return row().size(400, 200)
            .child(col().size(200, 200).child(button).child(drag))
            .child(col().size(200, 200)
                .child(el().key("btn_b").size(100, 100).onPress { $0.clicksB += 1 })
                .child(scroll))
    }

    private func runtime(scale: Float = 1, zoom: Float = 1, native: Bool = false) -> Runtime<Model> {
        let rt = Runtime(state: Model(zoom: zoom), viewport: Vec2(400 * zoom, 200 * zoom),
                         pixelScale: scale, view: Self.panes)
        rt.setWheelGlide(false)
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        return rt
    }

    @Test func defaultUsesZoomAndClearRestoresIt() {
        let rt = runtime(scale: 2, zoom: 1.5)
        #expect(!rt.hasPointerMap())
        #expect(rt.zoom() == 1.5)
        #expect(rt.windowScale() == 2)
        #expect(rt.inputScale() == 3)
        #expect(rt.mapWindowPoint(150, 90) == Vec2(100, 60))
        #expect(rt.mapPhysicalPoint(300, 180) == Vec2(100, 60))
        #expect(rt.toWindow([10, 20, 40, 50]) == [15, 30, 60, 75])
        var seen: [Vec2] = []
        rt.setPointerMap { _, point in
            seen.append(point)
            return Vec2((point.x - 100) * 2, (point.y - 60) * 2)
        }
        #expect(rt.mapPhysicalPoint(240, 160) == Vec2(40, 40))
        #expect(seen == [Vec2(120, 80)])
        #expect(rt.toWindow([10, 20, 40, 50]) == [15, 30, 60, 75])
        rt.setPointerMap { _, point in Vec2(point.x + 200, point.y) }
        #expect(rt.windowPointerDown(50, 50))
        #expect(rt.windowPointerUp(50, 50))
        _ = rt.frame(at: 0)
        #expect(rt.state.clicksB == 1)
        #expect(rt.state.clicksA == 0)
        rt.clearPointerMap()
        #expect(!rt.hasPointerMap())
        #expect(rt.mapWindowPoint(75, 75) == Vec2(50, 50))
        #expect(rt.mapPhysicalPoint(150, 150) == Vec2(50, 50))
        #expect(rt.windowPointerDown(75, 75))
        #expect(rt.windowPointerUp(75, 75))
        _ = rt.frame(at: 0)
        #expect(rt.state.clicksA == 1)
        #expect(rt.state.clicksB == 1)
    }

    @Test(arguments: [false, true])
    func identityRoutesHoverButtonsWheelAndTouch(_ native: Bool) {
        let rt = runtime(native: native)
        rt.setPointerMap { _, point in point }
        #expect(rt.hasPointerMap())
        #expect(rt.windowPointerMove(50, 50))
        _ = rt.frame(at: 0)
        #expect(rt.state.hoverA == [true])
        #expect(rt.windowPointerDown(50, 50))
        #expect(rt.windowPointerUp(50, 50))
        #expect(rt.windowSecondaryDown(50, 50))
        #expect(rt.windowSecondaryUp(50, 50))
        #expect(rt.windowButtonDown(50, 50, .middle))
        #expect(rt.windowButtonUp(50, 50, .middle))
        #expect(rt.windowWheel(250, 150, -40))
        _ = rt.frame(at: 0)
        #expect(rt.state.clicksA == 1)
        #expect(rt.state.secondaryA == 1)
        #expect(rt.state.middleA == 1)
        #expect(rt.state.wheel.count == 1)
        #expect(rt.windowTouch(1, .started, 250, 50, 0.1))
        #expect(rt.windowTouch(1, .ended, 250, 50, 0.15))
        _ = rt.frame(at: 0.16)
        #expect(rt.state.clicksB == 1)
    }

    @Test func rotatedPressDragAndWheel() throws {
        let rt = runtime()
        rt.setPointerMap { _, p in Vec2(p.y, 200 - p.x) }
        #expect(rt.windowPointerMove(150, 50))
        #expect(rt.windowPointerDown(150, 50))
        #expect(rt.windowPointerUp(150, 50))
        _ = rt.frame(at: 0)
        #expect(rt.state.clicksA == 1)
        #expect(rt.state.clicksB == 0)
        #expect(rt.windowPointerDown(50, 50))
        #expect(rt.windowPointerMove(50, 70))
        #expect(rt.windowPointerUp(50, 70))
        _ = rt.frame(at: 0)
        #expect(rt.state.drag.first?.phase == .down)
        #expect(rt.state.drag.first?.window == Vec2(50, 150))
        #expect(rt.state.drag.contains { $0.phase == .move && $0.window == Vec2(70, 150) })
        #expect(rt.state.drag.last?.phase == .up)
        #expect(rt.state.drag.last?.isCancelled == false)
        #expect(rt.state.drag.last?.window == Vec2(70, 150))
        #expect(rt.windowWheel(50, 250, -50))
        _ = rt.frame(at: 0)
        #expect(rt.state.wheel.count == 1)
        let wheel = try #require(rt.state.wheel.first)
        #expect(wheel.x == 50)
        #expect(wheel.y == 50)
    }

    /// A 2 by 1 plane, rotated around Y at z = -3. Screen focal length is 200 pt.
    private static func project(_ p: Vec2, yaw: Float) -> Vec2 {
        let local = p.x / 200 - 1
        let depth = 3 + local * sin(yaw)
        return Vec2(200 + 200 * local * cos(yaw) / depth, 100 + (p.y - 100) / depth)
    }

    private static func intersect(_ p: Vec2, yaw: Float) -> Vec2? {
        let x = (p.x - 200) / 200
        let divisor = cos(yaw) - x * sin(yaw)
        guard abs(divisor) > 1e-6 else { return nil }
        let depth = 3 * cos(yaw) / divisor
        guard depth > 0 else { return nil }
        let u = x * depth / cos(yaw)
        let v = (p.y - 100) * depth / 200
        guard abs(u) <= 1 && abs(v) <= 0.5 else { return nil }
        return Vec2((u + 1) * 200, (v + 0.5) * 200)
    }

    @Test func perspectiveHoverClickWheelAndStateDependentOcclusion() throws {
        let rt = runtime()
        let yaw: Float = 0.55
        rt.setPointerMap { state, point in
            if state.occluded { return nil }
            return Self.intersect(Vec2(point.x - state.offset, point.y), yaw: yaw)
        }
        let b = Self.project(Vec2(250, 50), yaw: yaw)
        #expect(abs(b.x - 250) > 1)
        rt.windowPointerMove(to: b)
        let mapped = try #require(rt.pointer())
        #expect(abs(mapped.x - 250) < 0.5 && abs(mapped.y - 50) < 0.5)
        #expect(rt.windowPointerDown(b.x, b.y))
        #expect(rt.windowPointerUp(b.x, b.y))
        _ = rt.frame(at: 0)
        #expect(rt.state.clicksB == 1)
        #expect(rt.state.clicksA == 0)
        let a = Self.project(Vec2(50, 50), yaw: yaw)
        #expect(rt.windowPointerMove(to: a))
        _ = rt.frame(at: 0)
        #expect(rt.state.hoverA == [true])
        #expect(rt.windowPointerMove(2, 2))
        #expect(rt.pointer() == nil)
        #expect(!rt.windowPointerMove(3, 3))
        _ = rt.frame(at: 0)
        #expect(rt.state.hoverA == [true, false])
        let scroll = Self.project(Vec2(300, 150), yaw: yaw)
        #expect(rt.windowWheel(scroll.x, scroll.y, -80))
        _ = rt.frame(at: 0)
        let wheel = try #require(rt.state.wheel.first)
        #expect(abs(wheel.x - 100) < 0.5 && abs(wheel.y - 50) < 0.5)
        #expect(!rt.windowWheel(2, 2, -80))
        #expect(!rt.windowPointerDown(2, 2))
        #expect(!rt.windowPointerUp(2, 2))
        _ = rt.frame(at: 0)
        #expect(rt.state.wheel.count == 1)
        #expect(rt.state.clicksB == 1 && rt.state.clicksA == 0)
        #expect(rt.windowPointerMove(to: a))
        _ = rt.frame(at: 0)
        rt.state.occluded = true
        #expect(rt.windowPointerMove(to: a))
        #expect(rt.pointer() == nil)
        _ = rt.frame(at: 0)
        #expect(rt.state.hoverA == [true, false, true, false])
        rt.state.occluded = false
        rt.state.offset = 12
        #expect(rt.windowPointerDown(a.x + 12, a.y))
        #expect(rt.windowPointerUp(a.x + 12, a.y))
        _ = rt.frame(at: 0)
        #expect(rt.state.clicksA == 1)
    }

    @Test func offPlaneReleaseSuppressesClickAndReentryRestoresIt() {
        let rt = runtime()
        rt.setPointerMap { state, point in
            !state.occluded && (0...400).contains(point.x) && (0...200).contains(point.y) ? point : nil
        }
        #expect(rt.windowPointerMove(50, 50))
        #expect(rt.windowPointerDown(50, 50))
        #expect(rt.pressing())
        #expect(rt.windowPointerMove(-20, 50))
        #expect(!rt.windowPointerMove(-25, 50))
        #expect(rt.pressing())
        #expect(rt.windowPointerUp(-25, 50))
        _ = rt.frame(at: 0)
        #expect(!rt.pressing() && !rt.pointerCaptured)
        #expect(rt.pointer() == nil)
        #expect(rt.state.clicksA == 0)
        #expect(rt.windowPointerMove(50, 50))
        #expect(rt.windowPointerDown(50, 50))
        rt.state.occluded = true
        #expect(rt.windowPointerUp(50, 50))
        _ = rt.frame(at: 0)
        #expect(!rt.pressing())
        #expect(rt.pointer() == nil)
        #expect(rt.state.clicksA == 0)
        rt.state.occluded = false
        #expect(rt.windowPointerMove(50, 50))
        #expect(rt.windowPointerDown(50, 50))
        #expect(rt.windowPointerMove(-20, 50))
        #expect(rt.windowPointerMove(50, 50))
        #expect(rt.windowPointerUp(50, 50))
        _ = rt.frame(at: 0)
        #expect(!rt.pressing())
        #expect(rt.state.clicksA == 1)
    }

    @Test func releaseFinalizesDragCancelAbortsItAndTouchMissCancelsTap() {
        let rt = runtime()
        rt.setPointerMap { _, point in point.x >= 0 && point.y >= 0 ? point : nil }
        #expect(rt.windowPointerDown(40, 150))
        #expect(rt.windowPointerMove(60, 150))
        #expect(rt.windowPointerMove(-10, 150))
        #expect(rt.windowPointerMove(80, 150))
        #expect(rt.windowPointerMove(-10, 150))
        #expect(rt.windowPointerUp(-10, 150))
        _ = rt.frame(at: 0)
        #expect(!rt.pressing() && !rt.pointerCaptured)
        #expect(rt.pointer() == nil)
        #expect(rt.state.drag.first?.window == Vec2(40, 150))
        #expect(rt.state.drag.contains { $0.phase == .move && $0.window == Vec2(80, 150) })
        #expect(rt.state.drag.last?.phase == .up)
        #expect(rt.state.drag.last?.isCancelled == false)
        #expect(rt.state.drag.last?.window == Vec2(80, 150))
        rt.state.drag.removeAll()
        #expect(rt.windowPointerDown(40, 150))
        #expect(rt.windowPointerMove(65, 150))
        #expect(rt.windowPointerMove(-10, 150))
        rt.cancelPointer()
        _ = rt.frame(at: 0)
        #expect(!rt.pressing())
        #expect(rt.state.drag.last?.phase == .up)
        #expect(rt.state.drag.last?.isCancelled == true)
        #expect(rt.windowSecondaryDown(50, 50))
        #expect(rt.windowPointerMove(-10, 50))
        #expect(rt.windowSecondaryUp(-10, 50))
        _ = rt.frame(at: 0)
        #expect(!rt.pointerCaptured && rt.pointer() == nil)
        #expect(rt.state.secondaryA == 0)
        #expect(!rt.windowTouch(10, .started, -5, 50, 0.1))
        #expect(!rt.touching())
        #expect(rt.windowTouch(11, .started, 50, 50, 0.2))
        #expect(rt.touching())
        #expect(!rt.windowTouch(11, .moved, -5, 50, 0.22))
        #expect(rt.touching())
        #expect(rt.windowTouch(11, .ended, -5, 50, 0.25))
        _ = rt.frame(at: 0.26)
        #expect(!rt.touching() && !rt.pressing())
        #expect(rt.state.clicksA == 0)
        #expect(rt.windowPointerDown(150, 50))
        rt.windowPointerMove(-5, 50)
        #expect(rt.pointer() == nil)
        #expect(rt.windowPointerUp(-5, 50))
        #expect(!rt.pointerCaptured)
        #expect(!rt.windowPointerUp(-5, 50))
    }

    @Test func selectableTextDragReleasesOutside() {
        let rt = Runtime(state: (), viewport: Vec2(200, 100)) { _, _ in
            col().size(200, 100).child(text("hello selectable world").selectable(true))
        }
        rt.setPointerMap { _, point in point.x >= 0 && point.y >= 0 ? point : nil }
        _ = rt.frame(at: 0)
        #expect(rt.windowPointerDown(6, 10))
        #expect(rt.windowPointerMove(40, 10))
        #expect(rt.windowPointerMove(-10, 10))
        #expect(rt.windowPointerUp(-10, 10))
        _ = rt.frame(at: 0)
        #expect(!rt.pointerCaptured)
        #expect(rt.pointer() == nil)
    }

    @Test func finiteCoordinatesAndScalesRequired() {
        let rt = runtime()
        var calls = 0
        rt.setPointerMap { _, point in
            calls += 1
            switch point.x {
            case 1: return Vec2(.nan, point.y)
            case 2: return Vec2(point.x, .infinity)
            case 3: return Vec2(-.infinity, point.y)
            default: return point
            }
        }
        #expect(rt.windowPointerMove(50, 50))
        _ = rt.frame(at: 0)
        #expect(calls == 1)
        for value: Float in [.nan, .infinity, -.infinity] {
            #expect(rt.mapWindowPoint(value, 10) == nil)
            #expect(rt.mapWindowPoint(10, value) == nil)
            #expect(rt.mapPhysicalPoint(Double(value), 10) == nil)
            #expect(!rt.windowWheel(250, 150, value))
            #expect(!rt.windowWheelXY(250, 150, value, -10))
        }
        #expect(rt.mapPhysicalPoint(1e300, 10) == nil)
        #expect(rt.windowPointerMove(.nan, 50))
        #expect(rt.pointer() == nil)
        #expect(calls == 1)
        #expect(rt.windowPointerMove(50, 50))
        #expect(rt.pointer() == Vec2(50, 50))
        #expect(rt.mapWindowPoint(1, 50) == nil)
        #expect(rt.mapWindowPoint(2, 50) == nil)
        #expect(rt.mapWindowPoint(3, 50) == nil)
        #expect(rt.windowPointerMove(1, 50))
        #expect(rt.pointer() == nil)
        _ = rt.frame(at: 0)
        #expect(rt.state.wheel.isEmpty)
        rt.setViewport(Vec2(400, 200), pixelScale: 0)
        #expect(rt.mapPhysicalPoint(100, 100) == nil)
        rt.clearPointerMap()
        #expect(rt.mapPhysicalPoint(100, 100) == nil)
        rt.setViewport(Vec2(400, 200), pixelScale: .nan)
        #expect(rt.mapPhysicalPoint(100, 100) == nil)
        rt.setViewport(Vec2(400, 200), pixelScale: 2)
        #expect(rt.mapPhysicalPoint(100, 100) == Vec2(50, 50))
    }

    @Test func buildersInstallMapsWithoutChangingViewSpaceEntryPoints() {
        let app = App(title: "mapped", size: Vec2(400, 200), state: Model(), view: Self.panes)
            .mapPointer { _, point in point.x >= 100 ? Vec2(point.x - 100, point.y) : nil }
        let rt = app.headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.hasPointerMap())
        #expect(rt.mapWindowPoint(50, 50) == nil)
        #expect(rt.mapWindowPoint(150, 50) == Vec2(50, 50))
        #expect(rt.windowPointerDown(150, 50))
        #expect(rt.windowPointerUp(150, 50))
        rt.pointerDown(at: Vec2(50, 50), at: 0.1)
        rt.pointerUp(at: Vec2(50, 50), at: 0.12)
        _ = rt.frame(at: 0.15)
        #expect(rt.state.clicksA == 2)
        let overlay = OverlaySpec(name: "hud", size: Vec2(200, 100), edge: .top, margin: 0,
                                  makeState: { Model() }, view: Self.panes)
            .mapPointer { _, p in Vec2(p.x / 2, p.y / 2) }
        #expect(overlay.pointerMap?(Model(), Vec2(40, 50)) == Vec2(20, 25))
    }
}
