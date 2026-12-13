import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Presented layer geometry, overlay input and occlusion")
struct RetainedHostGeometryTests {
    private func balanced(_ commands: [RenderInstance]) {
        var depth = 0
        for item in commands {
            if item.params.y == KIND_LAYER { depth += 1 }
            if item.params.y == KIND_LAYER_END { depth -= 1 }
            if depth < 0 {
                Issue.record("Retained extraction left a layer end without a matching begin")
                return
            }
        }
        #expect(depth == 0)
    }

    @Test(arguments: [false, true], [false, true])
    func fadedAncestorKeepsBalancedLayers(empty: Bool, trailing: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(320, 200), pixelScale: 1) { _, _ in
            var child: El<Void> = el().key("retained").size(80, 40)
            if !empty {
                child = child.bg(.black).child(el().key("inside").size(20, 20).bg(.white))
            }
            let spec = RetainedLayerSpec(id: 1).withTranslation(Vec2(25, 0))
            var faded: El<Void> = col().key("faded").size(160, 80).opacity(0.5)
                .child(child.retainedLayer(spec))
            if trailing { faded = faded.child(el().key("trailing").size(30, 30).bg(.black)) }
            return el().sizeFull().bg(.white).child(faded)
        }
        let first = rt.renderFrame(at: 0)
        balanced(first.instances)
        if !empty {
            let start = try #require(first.instances.firstIndex { $0.params.y == KIND_LAYER && abs($0.fill.w - 0.5) < 1e-4 })
            let end = try #require(first.instances.lastIndex { $0.params.y == KIND_LAYER_END })
            #expect(end > start + 1)
            balanced(try #require(rt.presentLayerContent(1)).instances)
        }
        rt.update(at: 0.016) { _, tx in tx.instant() }
        balanced(rt.renderFrame(at: 0.016).instances)
    }

    @Test func captureIncludesThePopulatedRangeAndAnOffscreenDrawer() throws {
        let rt = Runtime(state: (), viewport: Vec2(320, 220), pixelScale: 1) { _, _ in
            var rows: El<Void> = col().key("rows").absolute(x: 0, y: 0).size(200, 180).gap(6)
            for i in 0..<18 {
                rows = rows.child(el().key("row-\(i)").size(200, 44).shrink(0).bg(i % 2 == 0 ? .black : .white))
            }
            let list = RetainedLayerSpec(id: 10).withScroll(.vertical(.vertical(0, 960), initialY: 0))
            let drawer = RetainedLayerSpec(id: 11).withTranslation(Vec2(200, 0))
            return el().sizeFull().bg(.white)
                .child(rows.retainedLayer(list))
                .child(el().key("drawer").absolute(x: -180, y: 10).size(120, 80).bg(.black).retainedLayer(drawer))
        }
        _ = rt.renderFrame(at: 0)
        let rows = try #require(rt.presentLayerContent(10))
        #expect(rows.instances.filter { $0.rect.z == 200 && $0.rect.w == 44 }.count == 18)
        _ = try #require(rt.presentSendProperty(.scrollDelta(id: 10, delta: Vec2(0, 700))))
        let moved = try #require(rt.retainedFrame)
        #expect(moved.instances.contains { $0.rect.w == 44 && abs($0.rect.y - 150) < 1 })
        let drawer = try #require(rt.presentLayerContent(11))
        #expect(!drawer.instances.isEmpty)
        #expect(moved.instances.contains { $0.rect.x == 20 && $0.rect.z == 120 })
    }

    @Test func hoverWheelHelpAndHitRegionsUseThePresentedPosition() throws {
        let rt = Runtime(state: [Bool](), viewport: Vec2(400, 240), pixelScale: 1) { _, _ in
            let spec = RetainedLayerSpec(id: 40).withTranslation(Vec2(150, 40))
            return el().sizeFull().bg(.white)
                .child(el().key("card").absolute(x: 10, y: 10).size(100, 50).bg(.black)
                    .hit().help("Retained tip").onHoverChange { events, inside, _ in events.append(inside) }
                    .retainedLayer(spec))
        }
        _ = rt.renderFrame(at: 0)
        #expect(rt.hitRegions() == [SIMD4(160, 50, 260, 100)])
        let old = Vec2(40, 30), moved = Vec2(200, 70)
        rt.pointerMove(to: old, at: 0)
        _ = rt.renderFrame(at: 0)
        #expect(rt.state.isEmpty)
        rt.pointerMove(to: moved, at: 0)
        _ = rt.renderFrame(at: 0)
        #expect(rt.state == [true])
        let index = try #require(rt.flatNodes.firstIndex { $0.el.keyId == "card" })
        let path = rt.flatNodes[index].path
        #expect(rt.gestureStartIndex(at: old) != index)
        #expect(rt.gestureStartIndex(at: moved) == index)
        #expect(rt.helpState.hits.last?.path == path)
        #expect(rt.paintCandidates(at: moved).contains(path))
        let commits = rt.presentViewCommits()
        _ = try #require(rt.presentSendProperty(.setTranslation(id: 40, target: Vec2(200, 60), spring: nil)))
        #expect(rt.hitRegions() == [SIMD4(210, 70, 310, 120)])
        #expect(rt.overlayInteractiveRegions() == [.fromXYWH(210, 70, 100, 50)])
        #expect(rt.presentViewCommits() == commits)
    }

    @Test func zoomedOverlayRegionsUseTheDrawnClipAndExcludeInvisibleOrInertControls() {
        let rt = Runtime(state: (), viewport: Vec2(300, 180), pixelScale: 2) { _, cx in
            cx.zoom(2)
            return el().sizeFull()
                .child(el().absolute(x: 10, y: 12).size(50, 35).clip()
                    .child(el().absolute(x: 20, y: 10).size(40, 40).hit()))
                .child(el().absolute(x: 70, y: 10).size(10, 12).opacity(0).hit())
                .child(el().absolute(x: 90, y: 10).size(10, 12).hit().inert())
        }
        _ = rt.frame(at: 0)
        #expect(rt.hitRegions() == [SIMD4(30, 22, 60, 47)])
        #expect(rt.overlayInteractiveRegions() == [.fromXYWH(60, 44, 60, 50)])
    }

    @MainActor @Test func inCanvasRegionsApplyZoomOnlyOnce() throws {
        var options = OverlayOptions()
        options.input = .regions
        let spec = OverlaySpec(name: "zoom", size: Vec2(200, 80), edge: .top, margin: 0, align: .center,
                               options: options, makeState: { () }) { _, cx in
            cx.zoom(2)
            return el().sizeFull().child(el().absolute(x: 5, y: 4).size(20, 15).hit())
        }
        let canvas = InCanvasManager(size: Vec2(800, 600), scale: 1, dark: false, waker: Waker {})
        let handle = OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true)
        let id = canvas.addOverlay(handle)
        handle.show()
        canvas.drainAll()
        try canvas.stepAll(at: 0, srgbBlend: true, gpu: false)
        canvas.markPresented()
        #expect(canvas.hitTest(Vec2(311, 10))?.id == id)
        #expect(canvas.hitTest(Vec2(360, 25)) == nil)
        handle.hide()
        canvas.drainAll()
    }

    private struct DragModel {
        var mounted = true
        var local: Vec2?
    }

    @Test func duplicateFallbackKeepsLocalDragCoordinatesAndRestReleasesResources() throws {
        let rt = Runtime(state: DragModel(), viewport: Vec2(360, 220), pixelScale: 1) { state, _ in
            var root: El<DragModel> = el().sizeFull().bg(.white)
                .child(el().key("spinner").absolute(x: 260, y: 10).size(20, 20).bg(.white).rotate(0.5))
            guard state.mounted else { return root }
            root = root.child(el().key("first").absolute(x: 10, y: 20).size(80, 40).bg(.black)
                .onDrag { state, drag, _ in if drag.phase == .down { state.local = drag.local } }
                .retainedLayer(RetainedLayerSpec(id: 90).withTranslation(Vec2(100, 0))))
            root = root.child(el().key("duplicate").absolute(x: 10, y: 90).size(50, 30).bg(.black)
                .retainedLayer(RetainedLayerSpec(id: 90)))
            return root.child(el().key("corners").absolute(x: 10, y: 140).size(40, 20)
                .bg(.white).clipCorners(Corners(4, 8, 4, 8)).retainedLayer(RetainedLayerSpec(id: 91)))
        }
        _ = rt.renderFrame(at: 0)
        let feedback = rt.presentDrainFeedback()
        #expect(feedback.contains(.layerFallback(.init(layer: 90, reason: .stickyOverlap))))
        #expect(feedback.contains(.layerFallback(.init(layer: 91, reason: .nonRectangularClip))))
        #expect(rt.presentLayerContent(90)?.instances.count == 1)
        rt.pointerDown(at: Vec2(130, 35), at: 0)
        rt.pointerUp(at: Vec2(130, 35), at: 0)
        #expect(rt.state.local == Vec2(20, 15))
        rt.update(at: 0) { state, tx in state.mounted = false; tx.instant() }
        _ = rt.renderFrame(at: 0)
        rt.rest()
        #expect(!rt.presentHasActiveExecutor())
    }
}
