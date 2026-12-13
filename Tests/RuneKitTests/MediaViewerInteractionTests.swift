#if !RuneKitCoreOnly || RuneKitMediaViewer
import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Media viewer interaction and live surfaces")
struct MediaViewerInteractionTests {
    private final class Counter {
        var views = 0
    }

    private struct App {
        var viewer: MediaViewerState
        var wipe: [Float] = []
        var playheads: [Int64] = []
        var modes: [ViewerMode] = []
        var edits = 0
        let counter = Counter()
    }

    private final class Driver {
        let rt: Runtime<App>
        var time: Double = 0

        init(_ viewer: MediaViewerState, size: Vec2 = Vec2(800, 600), readOnly: Bool = false) {
            rt = Runtime(state: App(viewer: viewer), viewport: size) { app, _ in
                app.counter.views += 1
                let body = MediaViewer(\App.viewer, primary: el().bg(.white))
                    .secondary(el().bg(.black)).ghostFrame(-1, opacity: 0.35, content: el().bg(.white))
                    .key("mv").label("Shot A/B review").readOnly(readOnly)
                    .onWipeChange { app, position, _ in app.wipe.append(position) }
                    .onModeChange { app, mode, _ in app.modes.append(mode) }
                    .onAnnotationChange { app, _ in app.edits += 1 }
                    .onPlayhead { app, frame, _ in app.playheads.append(frame) }
                    .build(app.viewer, size: size, kit: .neutral(dark: true))
                return col().sizeFull().child(body)
            }
            frame()
        }

        func frame() {
            time += 1 / 60
            _ = rt.frame(at: time)
        }

        func rect(_ key: String) throws -> [Float] {
            let node = try #require(rt.elements().first { !$0.exiting && $0.key == "mv:" + key }, "Missing \(key)")
            return node.rect
        }

        func down(_ point: Vec2) { rt.pointerDown(at: point, at: time); frame() }
        func move(_ point: Vec2) { rt.pointerMove(to: point, at: time); frame() }
        func up(_ point: Vec2) { rt.pointerUp(at: point, at: time); frame() }
        func key(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: time)
            frame()
        }
    }

    @Test("Wipe panes meet exactly, carry full-sized overlays and restore on Escape")
    func wipe() throws {
        let d = Driver(MediaViewerState().withMode(.splitWipe), size: Vec2(1_000, 700))
        let rt = d.rt
        func node(_ n: AccessibilityNode) -> AccessibilityNode? {
            if n.id == "mv" { return n }
            for child in n.children {
                if let found = node(child) { return found }
            }
            return nil
        }
        let accessibility = try #require(node(rt.accessibilitySnapshot()))
        #expect(accessibility.role == .group && accessibility.label == "Shot A/B review")
        let a = try d.rect("wipe-clip-a"), b = try d.rect("wipe-clip-b")
        #expect(abs(a[2] - 500) < 1 && abs(b[2] - 500) < 1)
        #expect(abs(a[0] + a[2] - b[0]) < 1)
        #expect(try d.rect("shared-annotations")[2] == 1_000)
        let handle = try #require(rt.state.viewer.layout.wipeHandle)
        let end = Vec2(750, handle.y)
        d.down(handle)
        d.move(end)
        d.up(end)
        #expect(abs(rt.state.viewer.wipePosition - 0.75) < 0.01)
        #expect(rt.state.wipe.last == 0.75)
        let moved = try d.rect("wipe-clip-b")
        #expect(abs(moved[0] - 750) < 1)
        #expect(try d.rect("secondary-annotations")[2] == 1_000)
        d.time += 0.5
        d.down(end)
        d.move(Vec2(200, handle.y))
        #expect(abs(rt.state.viewer.wipePosition - 0.2) < 0.02)
        d.key(.escape)
        #expect(abs(rt.state.viewer.wipePosition - 0.75) < 0.01)
        #expect(rt.state.viewer.interaction == .idle)
    }

    @Test("Letterboxed zoomed drawing, 4K export, erasure, undo, redo and shortcuts")
    func drawing() throws {
        var viewer = MediaViewerState().withAspect(.hd16x9).withTool(.pen).withGhost(.symmetric(2))
        viewer.setZoom(2)
        let d = Driver(viewer)
        let rt = d.rt
        rt.checkLiveOnly(false)
        let primary = rt.state.viewer.surfaces.primary
        let before = primary.rev
        d.down(Vec2(200, 300))
        let builds = rt.state.counter.views
        d.move(Vec2(400, 300))
        d.move(Vec2(600, 300))
        #expect(rt.state.counter.views == builds)
        #expect(primary.rev > before)
        d.up(Vec2(600, 300))
        #expect(rt.state.edits == 1)
        let stroke = try #require(rt.state.viewer.annotations.first)
        guard case .freehand(let points) = stroke.kind else {
            Issue.record("Expected a freehand stroke")
            return
        }
        let first = try #require(points.first), last = try #require(points.last)
        #expect(first == NormPoint(0.375, 0.5) && last == NormPoint(0.625, 0.5))
        #expect(mediaToExportPx(first, size: Vec2(3_840, 2_160)) == Vec2(1_440, 1_080))
        #expect(mediaToExportPx(last, size: Vec2(3_840, 2_160)) == Vec2(2_400, 1_080))
        rt.state.viewer.setTool(.eraser)
        rt.state.viewer.setEraseMode(.wholeStroke)
        d.frame()
        d.down(Vec2(400, 280))
        d.move(Vec2(400, 320))
        d.up(Vec2(400, 320))
        #expect(rt.state.viewer.annotations.isEmpty)
        #expect(rt.state.edits == 2)
        d.key(.command("z"), Mods(cmd: true))
        #expect(rt.state.viewer.annotations == [stroke])
        d.key(.command("z"), Mods(shift: true, cmd: true))
        #expect(rt.state.viewer.annotations.isEmpty)
        d.key(.arrowRight)
        d.key(.arrowRight, Mods(shift: true))
        #expect(rt.state.viewer.playhead == 11)
        #expect(rt.state.playheads == [1, 11])
        d.key(.text("2"))
        #expect(rt.state.viewer.mode == .twoUp)
        #expect(rt.state.modes == [.twoUp])
        #expect(try d.rect("primary-stage")[2] > 0)
        #expect(try d.rect("secondary-stage")[2] > 0)
        #expect(rt.state.viewer.ghostConfig.enabled)
        d.key(.text("g"))
        #expect(!rt.state.viewer.ghostConfig.enabled)
        #expect(rt.lastAnnouncement?.text == "Frame ghosting disabled")
    }

    @Test("Pure gesture effects retain the pan anchor, eraser history and stroke identity")
    func machine() {
        var phase = MediaViewerInteraction.idle
        let start = Vec2(0.1, -0.2)
        stepMediaViewerPhase(&phase, .panDown(anchorPx: Vec2(12, 20), startPan: start, slot: .secondary))
        let move = stepMediaViewerPhase(&phase, .panMove(currentPx: Vec2(32, 12)))
        #expect(move.array == [.panFromStart(startPan: start, deltaPx: Vec2(20, -8), slot: .secondary)])
        stepMediaViewerPhase(&phase, .wipeUp)
        #expect(phase.isPanning)
        let cancel = stepMediaViewerPhase(&phase, .cancelInteraction)
        #expect(cancel.array == [.restorePan(pan: start)])
        let a = NormPoint(0.1, 0.2), b = NormPoint(0.8, 0.5)
        let first = stepMediaViewerPhase(&phase, .eraseDown(slot: .primary, at: a))
        #expect(first.array == [.eraseSegment(slot: .primary, from: a, to: a)])
        phase = .erasing(slot: .primary, lastMedia: a, erasedAny: true)
        let erase = stepMediaViewerPhase(&phase, .eraseMove(at: b))
        #expect(erase.array == [.eraseSegment(slot: .primary, from: a, to: b)])
        let end = stepMediaViewerPhase(&phase, .eraseUp)
        #expect(end.array == [.finishErase(erasedAny: true)])
        stepMediaViewerPhase(&phase, .drawDown(slot: .shared, strokeID: 42))
        stepMediaViewerPhase(&phase, .drawMove)
        #expect(phase == .drawing(slot: .shared, strokeID: 42))
        let draw = stepMediaViewerPhase(&phase, .drawUp)
        #expect(draw.array == [.commitStroke])
        #expect(phase == .idle)
    }

    @Test("Hover shape, eraser preview and frame tint update without remounting the drawing")
    func surfaces() {
        var viewer = MediaViewerState(mode: .splitWipe)
        viewer.setViewportSize(Vec2(640, 360))
        viewer.setPlayhead(1)
        let ghost = GhostConfig.symmetric(2).withRange(before: 3, after: 1)
            .withTints(before: .black, after: .white).withOpacityRange(maxOpacity: 0.2, minOpacity: 0.8)
        viewer.setGhostConfig(ghost)
        let line = AnnotationStroke(id: 5, frame: 0, kind: .line(start: NormPoint(0, 0), end: NormPoint(1, 1)),
                                    color: Color.white.alpha(0.5)).opacity(0.5)
        viewer.addAnnotation(line)
        #expect(viewer.surfaces.primary.get().ops.isEmpty)
        #expect(viewer.surfaces.secondary.get().ops.isEmpty)
        let stroke = viewer.surfaces.shared.get()
        #expect(stroke.ops.count == 1)
        if case .stroke(_, _, _, _, let ink) = stroke.ops.first {
            #expect(abs(ink.a - 0.2) < 0.0001)
            #expect(ink.r == 0)
        } else {
            Issue.record("Missing tinted line")
        }
        let chrome = viewer.surfaces.chrome.get()
        let hovered = viewer.updateHover(Vec2(320, 180))
        #expect(hovered && viewer.wipeHovered)
        #expect(viewer.surfaces.chrome.get() != chrome)
        viewer.setTool(.eraser)
        _ = viewer.updateHover(Vec2(120, 180))
        #expect(!viewer.wipeHovered)
        #expect(viewer.surfaces.shared.get().ops.count == 3)
        _ = viewer.clearHover()
        #expect(viewer.surfaces.shared.get() == stroke)
        viewer.setMode(.twoUp)
        #expect(viewer.surfaces.shared.get().ops.isEmpty)
        #expect(viewer.surfaces.primary.get().ops.count == 1)
        #expect(viewer.surfaces.secondary.get().ops.count == 1)
        viewer.setSecondaryFrameOffset(4)
        #expect(viewer.surfaces.secondary.get().ops.isEmpty)
    }

    @Test("Variable pen pressure produces independent widths while uniform samples form one path")
    func pressure() {
        var viewer = MediaViewerState()
        viewer.setViewportSize(Vec2(640, 360))
        let points = [NormPoint(0.2, 0.5, pressure: 0.1), NormPoint(0.4, 0.5, pressure: 0.4),
                      NormPoint(0.8, 0.5, pressure: 1)]
        let item = AnnotationStroke(id: 1, frame: 0, kind: .freehand(points), color: .white, strokeWidth: 0.05)
        viewer.addAnnotation(item)
        let widths = viewer.surfaces.primary.get().ops.compactMap { op -> Float? in
            if case .stroke(_, _, let w, _, _) = op { return w }
            return nil
        }
        #expect(widths.count == 2)
        #expect((widths.first ?? 0) < (widths.last ?? 0))
        viewer.clearAllAnnotations()
        var uniform = item
        uniform.kind = .freehand(points.map { NormPoint($0.x, $0.y, pressure: 0.75) })
        viewer.addAnnotation(uniform)
        #expect(viewer.surfaces.primary.get().ops.count == 1)
    }

    @Test("Camera limits, horizontal divider, non-finite inputs and monotone IDs")
    func sanitation() throws {
        let aspect = AspectRatio.fromDimensions(3_840, 2_160)
        let layout = computeViewerLayout(viewport: Vec2(640, 360), aspect: aspect, mode: .splitWipe,
                                         wipePosition: 0.25, wipeOrientation: .horizontal)
        let divider = try #require(layout.wipeDivider)
        #expect(divider.start == Vec2(0, 90) && divider.end == Vec2(640, 90))
        #expect(hitTestWipeHandle(Vec2(42, 97), layout: layout, hitSlop: .nan))
        #expect(!hitTestWipeHandle(Vec2(.infinity, 90), layout: layout))
        #expect(!computeViewerLayout(viewport: .zero, mode: .splitWipe).hitTestWipeHandle(.zero))
        #expect(screenToWipePosition(Vec2(.nan, -4), stage: layout.primary.stage, orientation: .vertical) == 0.5)
        let camera = clampCamera(ViewerCamera(zoom: 20, pan: Vec2(0.75, -0.75)), minZoom: 1, maxZoom: 2)
        #expect(camera == ViewerCamera(zoom: 2, pan: Vec2(0.25, -0.25)))
        let point = screenToMediaClamped(Vec2(-20, 420), stage: layout.primary.stage, camera: .fit, pressure: .infinity)
        #expect(point == NormPoint(0, 1))
        var viewer = MediaViewerState()
        viewer.setBrushWidth(2)
        viewer.setBrushOpacity(-1)
        viewer.setEraserRadius(0)
        viewer.setTwoUpGap(-1)
        #expect(viewer.brushWidth == 0.25 && viewer.brushOpacity == 0)
        #expect(viewer.eraserRadius == 0.002 && viewer.twoUpGap == DEFAULT_TWO_UP_GAP)
        viewer.addAnnotation(AnnotationStroke(id: .max, frame: 0, kind: .freehand([]), color: .white))
        let first = viewer.allocateAnnotationID(), second = viewer.allocateAnnotationID()
        #expect(first == .max && second == .max)
    }

    @Test("Read-only navigation and Alt-drag leave the pen history unchanged")
    func readOnlyAndAlt() {
        var state = MediaViewerState(tool: .pen)
        state.setViewportSize(Vec2(800, 450))
        state.setZoom(2)
        let point = Vec2(100, 120)
        var drag = Drag(window: point, local: point, delta: .zero, startLocal: point, size: Vec2(800, 450),
                        mods: Mods(alt: true), phase: .down)
        state.handleDrag(drag, readOnly: false)
        #expect(state.phase.isPanning)
        drag.phase = .move
        drag.local = Vec2(150, 170)
        state.handleDrag(drag, readOnly: false)
        #expect(state.camera.pan != .zero)
        state.cancelInteraction()
        #expect(state.camera.pan == .zero)
        #expect(state.activeStroke == nil)
        let d = Driver(state, readOnly: true)
        d.down(point)
        d.move(Vec2(220, 240))
        d.up(Vec2(220, 240))
        #expect(d.rt.state.viewer.annotations.isEmpty)
        #expect(d.rt.state.edits == 0)
    }
}
#endif
