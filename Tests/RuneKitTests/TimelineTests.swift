#if !RuneKitCoreOnly || RuneKitTimeline
import Foundation
import Testing
@testable import RuneKit
import Rune

@Suite("Timeline frame math and virtualized editing")
struct TimelineTests {
    @Test func exposedDefaultsMatchStateAndControls() {
        let state = TimelineState()
        let clip = TimelineClip("item", trackID: "v", start: 0, duration: 0)
        #expect(TimelineDefaults.fps == 24 && state.fps == TimelineDefaults.fps)
        #expect(TimelineDefaults.pxPerFrame == 8 && state.pxPerFrame == TimelineDefaults.pxPerFrame)
        #expect(state.viewport.minPxPerFrame == TimelineDefaults.minPxPerFrame)
        #expect(state.viewport.maxPxPerFrame == TimelineDefaults.maxPxPerFrame)
        #expect(state.snapConfig.thresholdPx == TimelineDefaults.snapThresholdPx)
        #expect(TimelineTrack("v", "Video").height == TimelineDefaults.trackHeight)
        #expect(TimelineDefaults.headerWidth == 180 && TimelineDefaults.rulerHeight == 28)
        #expect(state.trimHandlePx == TimelineDefaults.trimHandlePx)
        #expect(clip.minDuration == TimelineDefaults.minClipDuration && clip.duration == 1)
    }

    @Test func zoomAndQuantization() {
        #expect(quantizeFrame(.nan) == 0)
        #expect(quantizeFrame(-1.5) == 0)
        #expect(quantizeFrame(12.5) == 13)
        #expect(quantizeDelta(-12.5) == -13)
        #expect(quantizeFrame(Double.greatestFiniteMagnitude) == Int64.max)
        #expect(formatTimecode(24 * 62 + 4) == "00:01:02:04")
        #expect(formatFrameDelta(12) == "Δ +12f")
        var state = TimelineState()
        state.setScrollFrame(200)
        for factor in [1.5, 2.0, 0.25, 0.1, 1.5, 10] {
            let anchor = state.xToFrameF64(241.75)
            state.zoomAroundX(factor, anchorX: 241.75)
            if state.scrollFrame > 0 { #expect(abs(state.frameToX(anchor) - 241.75) < 0.001) }
        }
        state.setViewportSize(Vec2(900_000, 300))
        #expect(state.visibleRulerTicks().count <= 512)
        state.setScrollFrame(Double.greatestFiniteMagnitude)
        #expect(state.visibleFrameRange().upperBound == .max)
    }

    @Test func invariantSnapAndModifierBypass() throws {
        for scale in [0.25, 2, 10, 40] {
            let targets = [SnapCandidate(frame: 200, source: .marker("m")), SnapCandidate(frame: 200, source: .playhead)]
            let snap = findBestSnap([(200 + 8 / scale, 150)], candidates: targets, pxPerFrame: scale)
            #expect(snap?.match.source == .playhead)
            #expect(snap?.delta == 50)
            #expect(findBestSnap([(200 + 12.5 / scale, 150)], candidates: targets, pxPerFrame: scale) == nil)
        }
        var state = TimelineState(pxPerFrame: 4, snapConfig: SnapConfig(snapToGrid: false))
        state.addTrack(TimelineTrack("v", "Video"))
        state.addClip(TimelineClip("a", trackID: "v", start: 20, duration: 40))
        state.addMarker(TimelineMarker("m", frame: 100))
        try state.beginDrag(.move(clipID: "a", targetTrackID: "v"), anchorFrame: 40)
        state.previewDrag(38)
        #expect(state.activePreview?.primaryDiff.afterEnd == 100)
        #expect(state.activeDeltaReadout == "Δ +40f")
        state.previewDrag(38, altBypass: true)
        #expect(state.activePreview?.snap == nil)
        #expect(state.activePreview?.delta == 38)
        #expect(state.clip("a")?.start == 20)
        state.commitDrag()
        #expect(state.clip("a")?.start == 58)
        #expect(state.commitDrag() == nil)
    }

    @Test func rippleValidationAndRollback() throws {
        var state = TimelineState(snapConfig: SnapConfig(enabled: false))
        for id in ["v", "a", "locked"] {
            state.addTrack(TimelineTrack(id, id, locked: id == "locked"))
            state.addClip(TimelineClip(id, trackID: id, start: 40, duration: 20))
        }
        state.addClip(TimelineClip("head", trackID: "v", start: 0, duration: 40, sourceLength: 45))
        state.rippleScope = .allUnlockedTracks
        let before = state.clips
        try state.beginDrag(.trimEnd(clipID: "head", ripple: true), anchorFrame: 40)
        state.previewDrag(6)
        #expect(state.activePreview?.isValid == false)
        state.commitDrag()
        #expect(state.clips == before)
        try state.beginDrag(.trimEnd(clipID: "head"), anchorFrame: 40)
        state.previewDrag(2)
        #expect(state.activePreview?.rejection == .overlapConflict(clipID: "head", blockingClipID: "v"))
        state.commitDrag()
        #expect(state.clips == before)
        try state.beginDrag(.trimStart(clipID: "head", ripple: true), anchorFrame: 0)
        state.previewDrag(5, validator: { _ in "blocked" })
        #expect(state.activePreview?.rejection == .custom("blocked"))
        state.previewDrag(5)
        #expect(state.activePreview?.rippleDiffs.count == 2)
        #expect(state.clips == before)
        state.commitDrag()
        #expect(state.clip("head")?.sourceIn == 5)
        #expect(state.clip("head")?.duration == 35)
        #expect(state.clip("a")?.start == 35)
        #expect(state.clip("v")?.start == 35)
        #expect(state.clip("locked")?.start == 40)
    }

    struct App {
        var timeline = TimelineState(pxPerFrame: 5, snapConfig: SnapConfig(enabled: false))
        var events: [TimelineDragTransaction] = []
    }

    @Test func runtimeRendersVisibleLanesAndCommitsOneDrag() throws {
        var app = App()
        for lane in 0..<12 {
            app.timeline.addTrack(TimelineTrack("v\(lane)", "Video \(lane)", height: 40))
            for i in 0..<10 {
                app.timeline.addClip(TimelineClip("\(lane)-\(i)", trackID: "v\(lane)", start: Int64(i * 80), duration: 40))
            }
        }
        app.timeline.setViewportSize(Vec2(400, 80))
        #expect(app.timeline.visibleClipIDs() == ["0-0", "0-1", "1-0", "1-1"])
        #expect(app.timeline.hitTest(2, 4) == .clipTrimStart(trackID: "v0", clipID: "0-0", frame: 0))
        #expect(app.timeline.hitTest(198, 4) == .clipTrimEnd(trackID: "v0", clipID: "0-0", frame: 40))
        let rt = Runtime(state: app, viewport: Vec2(580, 108)) { s, _ in
            Timeline(\App.timeline).onTransaction { s, item, _ in s.events.append(item) }
                .build(s.timeline, size: Vec2(580, 108), kit: Kit.neutral(dark: true))
        }
        rt.frame(at: 0)
        let elements = rt.elements()
        #expect(elements.count < 45)
        #expect(elements.contains { $0.key == "timeline:header:v1" })
        #expect(!elements.contains { $0.key == "timeline:header:v2" })
        let lane = try #require(elements.first { $0.key == "timeline:lanes" }?.rect)
        let start = Vec2(lane[0] + 100, lane[1] + 20)
        let end = Vec2(start.x + 40, start.y)
        rt.pointerDown(at: start, at: 0.01)
        rt.pointerMove(to: end, at: 0.02)
        #expect(rt.state.timeline.activePreview?.delta == 8)
        #expect(rt.state.timeline.clip("0-0")?.start == 0)
        rt.pointerUp(at: end, at: 0.03)
        #expect(rt.state.timeline.clip("0-0")?.start == 8)
        #expect(rt.state.events.count == 3)
    }

    @Test func optionWheelPreservesPan() {
        var tx = Tx()
        var stage = StageZoom()
        stage.measure(size: Vec2(400, 300), natural: Vec2(1600, 1200), grows: false)
        let ctrlAlt = WheelEvent(dx: 30, dy: -20, mods: Mods(ctrl: true, alt: true), x: 200, y: 150)
        #expect(!stage.handleWheel(ctrlAlt, tx: &tx))
        stage.zoomBy(2, tx: &tx)
        #expect(stage.handleWheel(ctrlAlt, tx: &tx))
        #expect(stage.zoom == 2)
        #expect(stage.pan == Vec2(30, -20))
        var image = ImageZoom()
        _ = image.measure(window: Vec2(800, 600), natural: Vec2(1600, 1200))
        image.follow(ZoomView(scale: 2), tx: &tx)
        #expect(image.handleWheel(ctrlAlt, tx: &tx))
        #expect(image.view == ZoomView(scale: 2, x: 30, y: -20))
    }
}
#endif
