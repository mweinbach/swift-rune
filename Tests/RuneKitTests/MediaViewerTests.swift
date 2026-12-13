#if !RuneKitCoreOnly || RuneKitMediaViewer
import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Media viewer geometry, compare and drawing")
struct MediaViewerTests {
    @Test func aspectFitAndExportPreserveSourceGeometry() {
        let bounds = MediaRect(0, 0, 800, 600)
        let fit = fitAspectRect(bounds, aspect: .hd16x9)
        #expect(fit == MediaRect(0, 75, 800, 450))
        #expect(letterboxBars(bounds, fitted: fit) == [MediaRect(0, 0, 800, 75), MediaRect(0, 525, 800, 75)])
        #expect(fitAspectRect(bounds, aspect: .academy) == bounds)
        #expect(AspectRatio(.nan, 0) == .hd16x9)
        let size = Vec2(3840, 2160)
        let point = NormPoint(0.25, 0.75)
        let exported = mediaToExportPx(point, size: size)
        #expect(exported == Vec2(960, 1620))
        #expect(exportPxToMedia(exported, size: size) == point)
    }

    @Test func sharedCameraPreservesCursorAcrossPanes() throws {
        var viewer = MediaViewerState(mode: .twoUp)
        viewer.setViewportSize(Vec2(1000, 600))
        let right = try #require(viewer.layout.secondary)
        #expect(viewer.layout.pane(at: Vec2(500, 300)) == nil)
        let anchor = Vec2(right.stage.center.x + 100, right.stage.center.y - 25)
        let before = try #require(viewer.screenToMedia(anchor))
        #expect(before.slot == .secondary)
        viewer.zoomAt(2, at: anchor)
        let roundtrip = viewer.mediaToScreen(before.point, slot: before.slot)
        #expect(abs(roundtrip.x - anchor.x) < 0.001)
        #expect(abs(roundtrip.y - anchor.y) < 0.001)
        let left = viewer.mediaToScreen(before.point)
        #expect(abs(anchor.x - left.x - right.outer.x) < 0.001)
        viewer.panBy(Vec2(50_000, -50_000))
        #expect(viewer.camera.pan == Vec2(-0.25, 0.25))
        viewer.setZoom(1)
        #expect(viewer.camera == .fit)
        viewer.secondaryFrameOffset = -5
        viewer.stepPlayhead(4)
        #expect(viewer.secondaryFrame == 0)
        viewer.stepPlayhead(7)
        #expect(viewer.secondaryFrame == 6)
    }

    @Test func holdsAndGhostsCompositeFromFarthestToActive() throws {
        let config = GhostConfig.symmetric(3)
        #expect(evaluateGhostVisibility(10, hold: 2, currentFrame: 12, config: config)?.kind == .held(age: 2))
        let near = try #require(evaluateGhostVisibility(10, hold: 2, currentFrame: 13, config: config))
        #expect(near.kind == .before(distance: 1))
        #expect(near.opacityScale == 0.55)
        let far = try #require(evaluateGhostVisibility(10, hold: 2, currentFrame: 15, config: config))
        #expect(abs(far.opacityScale - 0.15) < 0.0001)
        #expect(evaluateGhostVisibility(10, hold: 2, currentFrame: 16, config: config) == nil)
        let strokes = [10, 11, 7, 9, 4].map {
            AnnotationStroke(id: UInt64($0), frame: Int64($0), kind: .freehand([]), color: .white)
        }
        let visible = visibleAnnotationsForFrame(strokes, currentFrame: 10, config: config)
        #expect(visible.map { $0.0.frame } == [7, 9, 11, 10])
    }

    @Test func eraseSplitsFreehandWithoutAffectingOtherSlotsOrFrames() {
        let points = (0...10).map { NormPoint(0.1 + 0.08 * Float($0), 0.5) }
        var strokes = [
            AnnotationStroke(id: 1, frame: 5, kind: .freehand(points), color: .white),
            AnnotationStroke(id: 2, frame: 6, kind: .freehand(points), color: .white),
            AnnotationStroke(id: 3, frame: 5, kind: .freehand(points), color: .white, slot: .secondary)
        ]
        var id: UInt64 = 4
        eraseAnnotationsAlongSegment(&strokes, frame: 5, slot: .primary, from: Vec2(0.5, 0.45),
            to: Vec2(0.5, 0.55), radius: 0.03, aspect: .hd16x9, mode: .segment, nextID: &id)
        #expect(strokes.map(\.id) == [1, 4, 2, 3])
        #expect(strokes.first?.kind == .freehand(Array(points.prefix(5))))
        #expect(strokes.dropFirst().first?.kind == .freehand(Array(points.suffix(5))))
    }

    struct App {
        var viewer = MediaViewerState(mode: .splitWipe)
        var edits = 0
    }

    @Test func dragWipeAndDrawWithUndo() throws {
        let size = Vec2(800, 600)
        let rt = Runtime(state: App(), viewport: size) { s, _ in
            MediaViewer(\App.viewer, primary: el().bg(.white)).secondary(el().bg(.black))
                .onAnnotationChange { s, _ in s.edits += 1 }
                .build(s.viewer, size: size, kit: Kit.neutral(dark: true))
        }
        rt.frame(at: 0)
        rt.pointerDown(at: Vec2(400, 300), at: 0.01)
        rt.pointerMove(to: Vec2(600, 300), at: 0.02)
        rt.pointerUp(at: Vec2(600, 300), at: 0.03)
        #expect(rt.state.viewer.wipePosition == 0.75)
        #expect(rt.state.viewer.layout.secondary?.clip == MediaRect(600, 75, 200, 450))
        rt.state.viewer.tool = .line
        rt.frame(at: 0.04)
        rt.pointerDown(at: Vec2(200, 300), at: 0.5)
        rt.pointerMove(to: Vec2(400, 300), at: 0.6)
        #expect(rt.state.viewer.annotations.isEmpty)
        rt.pointerUp(at: Vec2(400, 300), at: 0.7)
        let stroke = try #require(rt.state.viewer.annotations.first)
        #expect(stroke.kind == .line(start: NormPoint(0.25, 0.5), end: NormPoint(0.5, 0.5)))
        #expect(rt.state.edits == 1)
        var viewer = rt.state.viewer
        viewer.undo()
        #expect(viewer.annotations.isEmpty)
        viewer.redo()
        #expect(viewer.annotations == [stroke])
        viewer.tool = .eraser
        let point = Vec2(300, 300)
        let down = Drag(window: point, local: point, delta: .zero, startLocal: point, size: size, phase: .down)
        viewer.handleDrag(down, readOnly: false)
        #expect(viewer.annotations.isEmpty)
        viewer.cancelInteraction()
        #expect(viewer.annotations == [stroke])
    }
}
#endif
