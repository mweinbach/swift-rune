#if !RuneKitCoreOnly || RuneKitTimeline
import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Timeline live drawing, interactions and transactions")
struct TimelineInteractionTests {
    private func sequence() -> TimelineState {
        var timeline = TimelineState().withFPS(24).withPxPerFrame(4)
        let tones: [ClipTone] = [.accent, .info, .success, .warning]
        for t in 0..<8 {
            let id = "t\(t)"
            timeline.addTrack(TimelineTrack(id, "Track \(t + 1)", height: 50, tone: tones[t % 4]))
            for i in 0..<15 {
                let clip = TimelineClip("t\(t)-c\(i)", trackID: id, start: Int64(i * 40), duration: 40,
                                        label: "Clip \(t):\(i)", sourceIn: 10, sourceLength: 200, minDuration: 4)
                timeline.addClip(clip)
            }
        }
        timeline.addMarker(TimelineMarker("beat", frame: 120, label: "Beat 5"))
        timeline.addMarker(TimelineMarker("cut", frame: 240, label: "Cut"))
        return timeline
    }

    @Test("120 clips preview against one immutable snapshot, then apply one ripple")
    func dense() throws {
        var tl = sequence()
        tl.setViewportSize(Vec2(640, 180))
        tl.setSnapEnabled(false)
        #expect(tl.clips.count == 120)
        #expect(tl.visibleClipIDs().count == 20)
        #expect(tl.hitTest(158, 25) == .clipTrimEnd(trackID: "t0", clipID: "t0-c0", frame: 40))
        #expect(tl.hitTest(162, 25) == .clipTrimStart(trackID: "t0", clipID: "t0-c1", frame: 41))
        #expect(tl.hitTest(-1, 25) == .clipTrimStart(trackID: "t0", clipID: "t0-c0", frame: 0))
        #expect((1..<120).contains(tl.visibleRulerTicks().count))
        let ruler = tl.rulerShape, lanes = tl.lanesShape, overlay = tl.overlayShape
        #expect(!ruler.get().ops.isEmpty && !lanes.get().ops.isEmpty && !overlay.get().ops.isEmpty)
        let old = tl.clips
        let begin = try tl.beginDrag(.trimEnd(clipID: "t0-c2", ripple: true), anchorFrame: 120)
        guard case .begin(let id, _, _, let snapshot) = begin else {
            Issue.record("Missing begin")
            return
        }
        #expect(snapshot.count == 13)
        for (raw, delta): (Double, Int64) in [(1.2, 1), (7.7, 8), (18.2, 18)] {
            let rev = lanes.rev
            let proposed = tl.previewDrag(raw)
            let tx = try #require(proposed)
            guard case .preview(let current, let preview) = tx else {
                Issue.record("Missing preview")
                return
            }
            #expect(current == id && preview.isValid && preview.delta == delta)
            #expect(preview.primaryDiff.afterDuration == 40 + delta)
            #expect(preview.rippleDiffs.count == 12)
            let first = try #require(preview.rippleDiffs.first)
            #expect(first.clipID == "t0-c3" && first.beforeStart == 120 && first.afterStart == 120 + delta)
            #expect(tl.readoutText.get() == formatFrameDelta(delta))
            #expect(tl.clips == old && lanes.rev > rev)
        }
        guard case .commit(let current, _, let delta, let diffs) = tl.commitDrag() else {
            Issue.record("Missing commit")
            return
        }
        #expect(current == id && delta == 18 && diffs.count == 13)
        #expect(tl.clip("t0-c2")?.duration == 58)
        #expect(tl.clip("t0-c3")?.start == 138)
        #expect(tl.clip("t0-c14")?.start == 578)
        #expect(tl.commitDrag() == nil && tl.readoutText.get().isEmpty)
        let revisions = (ruler.rev, lanes.rev, overlay.rev)
        tl.setPlayhead(32)
        #expect(ruler.rev > revisions.0 && overlay.rev > revisions.2 && lanes.rev == revisions.1)
        #expect(tl.playheadText.get() == "00:00:01:08")
        let previous = overlay.rev
        tl.addMarker(TimelineMarker("new", frame: 40).tone(.danger).label("Edit"))
        #expect(overlay.rev > previous)
        tl.removeMarker("new")
        #expect(overlay.rev > previous + 1)
        let entered = tl.updateHover(80, 25)
        #expect(entered)
        #expect(tl.hoveredClip == "t0-c0" && lanes.rev > revisions.1)
        let stationary = tl.updateHover(81, 25)
        #expect(!stationary)
        #expect(tl.clearHover() && tl.hoveredClip == nil)
    }

    @Test("Lock, overlap, media length, duration and external validation failures restore the snapshot")
    func validation() throws {
        var tl = TimelineState().withSnapConfig(SnapConfig(enabled: false))
        tl.addTrack(TimelineTrack("v1", "Video"))
        tl.addTrack(TimelineTrack("locked", "Locked", locked: true))
        tl.addClip(TimelineClip("c1", trackID: "v1", start: 10, duration: 30,
                                sourceIn: 5, sourceLength: 40, minDuration: 10))
        tl.addClip(TimelineClip("c2", trackID: "v1", start: 50, duration: 30))
        tl.addClip(TimelineClip("c-lock", trackID: "v1", start: 90, duration: 20, locked: true))
        let original = tl.clips
        let move: TimelineDragKind = .move(clipID: "c1", targetTrackID: "v1")
        let trim: TimelineDragKind = .trimEnd(clipID: "c1")
        let cases: [(TimelineDragKind, Double, TimelineRejectReason)] = [
            (move, 25, .overlapConflict(clipID: "c1", blockingClipID: "c2")),
            (move, -20, .negativeFrame(clipID: "c1", attemptedStart: -10)),
            (trim, -25, .belowMinDuration(clipID: "c1", minDuration: 10, attemptedDuration: 5)),
            (trim, 10, .beyondSourceMedia(clipID: "c1", attemptedIn: 5, attemptedEnd: 45, sourceLength: 40)),
            (.move(clipID: "c1", targetTrackID: "locked"), 5, .trackLocked("locked")),
            (.move(clipID: "c1", targetTrackID: "missing"), 5, .targetTrackMissing("missing")),
            (.trimEnd(clipID: "c2", ripple: true), 10, .clipLocked("c-lock")),
            (move, 5, .custom("exceeds editorial lock window"))
        ]
        for (kind, delta, expected) in cases {
            try tl.beginDrag(kind, anchorFrame: 20)
            tl.previewDrag(delta, validator: { $0.delta > 3 ? "exceeds editorial lock window" : nil })
            guard case .reject(_, _, let reason, let restored) = tl.commitDrag() else {
                Issue.record("Expected rejection for \(kind) with \(delta)")
                return
            }
            #expect(reason == expected && !reason.description.isEmpty)
            #expect(restored.first?.clipID == kind.clipID)
            #expect(tl.clips == original && tl.phase == .idle)
        }
        try tl.beginDrag(move, anchorFrame: 10)
        tl.previewDrag(2)
        var tx = Tx()
        let cancelled = tl.cancelInteraction(&tx)
        guard case .reject(_, _, .cancelled, _) = cancelled.first else {
            Issue.record("Missing cancellation")
            return
        }
        #expect(cancelled.count == 1 && tl.clips == original)

        try tl.beginDrag(move, anchorFrame: 10)
        tl.previewDrag(2)
        #expect(tl.trackMut("v1") { $0.locked = true })
        guard case .reject(_, _, .trackLocked("v1"), _) = tl.commitDrag() else {
            Issue.record("Lock changed between preview and commit")
            return
        }
        #expect(tl.clips == original)
        #expect(tl.trackMut("v1") { $0.locked = false })
        #expect(tl.clipMut("c1") { $0.label = "Replacement" })
        #expect(tl.clip("c1")?.label == "Replacement")
        try tl.beginDrag(move, anchorFrame: 10)
        tl.removeClip("c1")
        guard case .reject(_, _, .clipMissing("c1"), _) = tl.previewDrag(2) else {
            Issue.record("Deleting a captured clip should cancel its drag")
            return
        }
    }

    @Test("Pointer slop, changing tracks, duplicate moves and mismatched releases")
    func machine() {
        var phase = TimelineInteraction.idle
        let start = stepTimelinePhase(&phase, .rulerDown(initialFrame: 10, targetFrame: 42))
        #expect(start == .one(.setPlayhead(frame: 42, liveOnly: false)))
        #expect(phase.isScrubbingPlayhead)
        let duplicate = stepTimelinePhase(&phase, .rulerMove(targetFrame: 42))
        #expect(duplicate == .none)
        let move = stepTimelinePhase(&phase, .rulerMove(targetFrame: 43))
        #expect(move == .one(.setPlayhead(frame: 43, liveOnly: true)))
        stepTimelinePhase(&phase, .bgUp)
        #expect(phase.isScrubbingPlayhead)
        let restore = stepTimelinePhase(&phase, .rulerCancel)
        #expect(restore == .one(.setPlayhead(frame: 10, liveOnly: false)) && phase == .idle)

        stepTimelinePhase(&phase, .bgDown(scrollFrame: 120, scrollY: 15))
        let small = stepTimelinePhase(&phase, .bgMove(travel: Vec2(1, 1)))
        #expect(small == .none && !phase.isPanning)
        let pan = stepTimelinePhase(&phase, .bgMove(travel: Vec2(8, 1)))
        #expect(pan == .one(.panTo(scrollFrame: 120, scrollY: 15, travel: Vec2(8, 1))))
        #expect(phase.isPanning)
        let cancel = stepTimelinePhase(&phase, .cancelInteraction)
        #expect(cancel == .one(.restoreViewport(scrollFrame: 120, scrollY: 15)))

        let kind = TimelineDragKind.move(clipID: "c", targetTrackID: "a")
        let down = TimelineEvent.clipDown(txID: 7, kind: kind, anchorFrame: 8, anchorPx: .zero, snapshot: [])
        stepTimelinePhase(&phase, down)
        let click = stepTimelinePhase(&phase, .clipUp)
        #expect(click == .one(.dragReject(txID: 7, kind: kind, reason: .cancelled, snapshot: [])))
        stepTimelinePhase(&phase, down)
        let preview = stepTimelinePhase(&phase, .clipMove(travelPx: Vec2(8, 30), rawDeltaF64: 4,
                                                        targetTrackID: "b", altBypass: true))
        #expect(preview == .one(.dragPreview(txID: 7, rawDeltaF64: 4, targetTrackID: "b", altBypass: true)))
        let commit = stepTimelinePhase(&phase, .clipUp)
        let next = TimelineDragKind.move(clipID: "c", targetTrackID: "b")
        #expect(commit == .one(.dragCommit(txID: 7, kind: next, snapshot: [], preview: nil)))
        #expect(phase == .idle)
    }

    @Test("Bounded frame math, zoom anchors and keyboard decoding")
    func arithmetic() {
        for ppf in [0.05, 0.5, 4, 120] {
            for frame: Int64 in [0, 25, 1_000, 400_000] {
                let x = frameToX(Double(frame), scrollFrame: 25, pxPerFrame: ppf)
                #expect(xToFrame(x, scrollFrame: 25, pxPerFrame: ppf) == frame)
            }
        }
        #expect(frameToX(.nan, scrollFrame: 0, pxPerFrame: 1) == 0)
        #expect(xToFrameF64(.nan, scrollFrame: 2, pxPerFrame: 0) == 2)
        #expect(visibleFrameRange(scrollFrame: 4, pxPerFrame: 0, viewportWidth: 80) == 0...0)
        #expect(visibleFrameRange(scrollFrame: 40, pxPerFrame: 2, viewportWidth: 80, overscanPx: 8) == 36...84)
        #expect(computeRulerTicks(scrollFrame: 1, pxPerFrame: 10, viewportWidth: 100_000).count == 512)
        #expect(computeRulerTicks(scrollFrame: 1, pxPerFrame: 10, viewportWidth: .nan).isEmpty)
        let zoom = zoomAroundX(scrollFrame: 25, pxPerFrame: 4, factor: 2, anchorX: 40)
        #expect(zoom.scrollFrame == 30 && zoom.pxPerFrame == 8)
        let invalid = zoomAroundX(scrollFrame: .nan, pxPerFrame: -1, factor: .infinity,
                                  anchorX: .nan, minPxPerFrame: -3, maxPxPerFrame: 0)
        #expect(invalid.scrollFrame == 0 && invalid.pxPerFrame == 0.01)
        let clip = TimelineClip("clip", trackID: "t", start: 1, duration: 2).minDuration(9).sourceIn(-4)
        #expect(clip.duration == 9 && clip.sourceIn == 0)
        #expect(SnapConfig().thresholdPx(-1).thresholdPx(.nan).thresholdPx == 0)
        let target = SnapCandidate(frame: .max, source: .playhead)
        #expect(findBestSnap([(Double(Int64.max), -1)], candidates: [target], pxPerFrame: 1)?.delta == .max)
        #expect(decodeTimelineKey(KeyEvent(key: .text("+"), mods: .none)) == .zoomIn)
        #expect(decodeTimelineKey(KeyEvent(key: .text("0"), mods: .none)) == .fit)
        #expect(decodeTimelineKey(KeyEvent(key: .arrowRight, mods: Mods(shift: true))) == .stepFrames(10))
        #expect(decodeTimelineKey(KeyEvent(key: .arrowLeft, mods: .none)) == .stepFrames(-1))
        #expect(decodeTimelineKey(KeyEvent(key: .arrowRight, mods: Mods(alt: true))) == nil)
        #expect(decodeTimelineKey(KeyEvent(key: .escape, mods: .none)) == .escape)
        #expect(decodeTimelineKey(KeyEvent(key: .text("S"), mods: .none)) == .toggleSnap)
    }

    private final class Counter { var views = 0 }
    private struct App {
        var timeline: TimelineState
        var events: [TimelineDragTransaction] = []
        var playheads: [Int64] = []
        let counter = Counter()
    }

    private final class Driver {
        let rt: Runtime<App>
        var time: Double = 0

        init(_ tl: TimelineState, readOnly: Bool = false) {
            rt = Runtime(state: App(timeline: tl), viewport: Vec2(960, 300)) { app, _ in
                app.counter.views += 1
                let body = Timeline(\App.timeline).key("seq").label("Master sequence").readOnly(readOnly)
                    .headerWidth(180).rulerHeight(28)
                    .onTransaction { app, event, _ in app.events.append(event) }
                    .onPlayhead { app, frame, _ in app.playheads.append(frame) }
                    .build(app.timeline, size: Vec2(960, 300), kit: .neutral(dark: true))
                return col().sizeFull().child(body)
            }
            rt.checkLiveOnly(false)
            frame()
        }

        func frame() {
            time += 1 / 60
            _ = rt.frame(at: time)
        }

        func down(_ x: Float, _ y: Float, mods: Mods = .none) {
            rt.pointerDown(at: Vec2(x, y), mods: mods, at: time)
            frame()
        }
        func move(_ x: Float, _ y: Float, mods: Mods = .none) {
            rt.pointerMove(to: Vec2(x, y), mods: mods, at: time)
            frame()
        }
        func up(_ x: Float, _ y: Float, mods: Mods = .none) {
            rt.pointerUp(at: Vec2(x, y), mods: mods, at: time)
            frame()
        }
        func key(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: time)
            frame()
        }
    }

    @Test("Real pointer motion, local zoom, Alt bypass and Shift ripple commit")
    func runtime() throws {
        var tl = sequence()
        tl.removeClip("t1-c1")
        tl.removeClip("t1-c2")
        tl.setSnapConfig(SnapConfig(thresholdPx: 10, snapToGrid: false))
        let d = Driver(tl)
        let rt = d.rt
        var nodes: [AccessibilityNode] = []
        func visit(_ node: AccessibilityNode) {
            nodes.append(node)
            for child in node.children { visit(child) }
        }
        visit(rt.accessibilitySnapshot())
        let root = try #require(nodes.first { $0.id == "seq" })
        #expect(root.role == .group && root.label == "Master sequence")
        #expect(nodes.contains { $0.id == trackHeaderElKey("seq", "t0") })
        #expect(!nodes.contains { $0.id == trackHeaderElKey("seq", "t7") })
        #expect(nodes.count < 40)
        #expect(rt.state.timeline.viewport.viewportSize == Vec2(780, 272))
        rt.state.timeline.setScrollFrame(30)
        d.frame()
        let pinned = rt.state.timeline.xToFrameF64(240)
        rt.wheel(WheelEvent(dx: 0, dy: 24, mods: Mods(ctrl: true)), at: Vec2(420, 120), now: d.time)
        d.frame()
        #expect(rt.state.timeline.pxPerFrame > 4)
        #expect(abs(rt.state.timeline.frameToX(pinned) - 240) < 0.01)
        rt.state.timeline.setScrollFrame(0)
        rt.state.timeline.setPxPerFrame(4)
        d.frame()
        d.down(260, 103)
        let builds = rt.state.counter.views
        d.move(574, 103)
        #expect(rt.state.counter.views == builds)
        #expect(rt.state.timeline.clip("t1-c0")?.start == 0)
        #expect(rt.state.timeline.readoutText.get() == "Δ +80f")
        #expect(rt.state.timeline.activePreview?.snap?.source == .marker("beat"))
        d.up(574, 103)
        #expect(rt.state.timeline.clip("t1-c0")?.start == 80)
        d.down(580, 103)
        d.move(572, 103, mods: Mods(alt: true))
        #expect(rt.state.timeline.activePreview?.altBypass == true)
        d.up(572, 103, mods: Mods(alt: true))
        #expect(rt.state.timeline.clip("t1-c0")?.start == 78)
        rt.state.events.removeAll()
        rt.state.timeline.setSnapEnabled(false)
        d.down(338, 53, mods: Mods(shift: true))
        d.move(378, 53)
        #expect(rt.state.timeline.activePreview?.kind == .trimEnd(clipID: "t0-c0", ripple: true))
        #expect(rt.state.timeline.clip("t0-c0")?.duration == 40)
        d.up(378, 53)
        let commits = rt.state.events.filter { if case .commit = $0 { true } else { false } }
        #expect(commits.count == 1)
        #expect(rt.state.timeline.clip("t0-c0")?.duration == 50)
        #expect(rt.state.timeline.clip("t0-c1")?.start == 50)
        #expect(rt.state.timeline.clip("t0-c14")?.start == 570)
        #expect(rt.state.timeline.readoutText.get().isEmpty)
    }

    @Test("Scrubbing and panning remain available in read-only mode")
    func readOnly() throws {
        let d = Driver(sequence(), readOnly: true)
        let rt = d.rt
        d.down(220, 12)
        #expect(rt.state.timeline.playhead == 10)
        let before = rt.state.counter.views
        d.move(300, 12)
        #expect(rt.state.timeline.playhead == 30 && rt.state.counter.views == before)
        #expect(rt.state.timeline.playheadText.get() == "00:00:01:06")
        d.up(300, 12)
        d.key(.arrowRight, Mods(shift: true))
        d.key(.end)
        d.key(.home)
        #expect(rt.state.playheads == [10, 30, 40, 600, 0])
        d.key(.text("s"))
        #expect(rt.lastAnnouncement?.text == "Timeline snapping disabled")
        d.down(300, 70)
        d.move(260, 40)
        #expect(rt.state.timeline.scrollFrame == 10 && rt.state.timeline.scrollY == 30)
        d.key(.escape)
        #expect(rt.state.timeline.scrollFrame == 0 && rt.state.timeline.scrollY == 0)
        #expect(rt.state.timeline.interaction == .idle && rt.state.events.isEmpty)
        #expect(rt.state.timeline.selectedClips.isEmpty)
        #expect(rt.state.timeline.clip("t0-c0")?.start == 0)
    }
}
#endif
