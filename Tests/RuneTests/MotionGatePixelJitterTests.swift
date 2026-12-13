import Testing
import RuneMotion
@testable import Rune

@Suite("Device pixel stability during motion")
@MainActor
struct MotionGatePixelJitterTests {
    private typealias Paint = MotionGatePaint
    private typealias Probe = MotionGateGlyphProbe
    private typealias Flags = MotionGateSnapFlags

    private func record(
        shifts: [Float], role: String = "text", flags: UInt8 = 0, change: (inout Paint, Float) -> Void
    ) -> MotionGateRecording {
        let rec = MotionGateRecording(size: (400, 200), hz: 60)
        let t = MotionGateTrack(path: "root/label", role: role)
        if role == "text" { t.text = "Hello" }
        let rect: [Float] = [8, 4, 60, 24]
        let edges = SIMD4<Float>(16, 8, 136, 56)
        let ink = Probe(bounds: SIMD4(16, 8, 88, 36), origins: [SIMD2(16, 8), SIMD2(40, 8), SIMD2(72, 8)])
        let snap = MotionGateSnap(rect: rect, vis: rect, op: 1, scale: 1, flags: flags)
        for (k, dx) in shifts.enumerated() {
            var paint = Paint(exactPx: edges, boxPx: edges, glyphPx: ink)
            paint.colors[Paint.cText] = .white
            change(&paint, dx)
            t.frames.append((k, snap))
            t.paint.append(paint)
        }
        rec.tracks = [t]
        rec.frames = shifts.count
        rec.instant = shifts.map { _ in false }
        return rec
    }

    private func findings(_ rec: MotionGateRecording, loops: Set<Int> = []) -> [MotionGateFinding] {
        var issues: [MotionGateFinding] = []
        MotionGatePixelJitter.check(rec, loops: loops, out: &issues)
        return issues
    }

    private func exact(_ values: [Float], flags: UInt8 = 0) -> MotionGateRecording {
        record(shifts: values, flags: flags) { paint, dx in
            paint.exactPx?.x += dx
            paint.exactPx?.z += dx
        }
    }

    @Test func stationaryInkIsMeasuredInPixelsAndDriftIsCumulative() throws {
        func ink(_ values: [Float], role: String = "text", interior: Bool) -> [MotionGateFinding] {
            let rec = record(shifts: values, role: role) { paint, d in
                if interior { paint.glyphPx?.origins[1].x += d }
                else { paint.glyphPx?.bounds.y += d }
            }
            return findings(rec)
        }
        #expect(motionGateRule("pixel-jitter") == 0.25)
        for interior in [false, true] {
            let onePixel = try #require(ink([0, 0, 1, 0, 1, 0], interior: interior).first)
            #expect(onePixel.frame == 2)
            #expect(ink([0, 0, 0.15, 0], interior: interior).isEmpty)
            #expect(ink([0, 0.25], interior: interior).count == 1)
            #expect(ink([0, 1.0005], interior: interior).count == 1)
            #expect(ink([0, 1.002], interior: interior).count == 1)
            #expect(ink([0, 0.249], role: "icon", interior: interior).isEmpty)
            #expect(ink([0, 0.25], role: "icon", interior: interior).count == 1)
            let drift = try #require(ink([0, 0.18, 0.36], interior: interior).first)
            #expect(drift.frame == 2 && drift.detail.contains("drifted"))
            #expect(drift.detail.contains("interior") == interior)
        }
        let r = record(shifts: [0, 0, 2, 0]) { p, x in p.boxPx?.x += x }
        let first = try #require(findings(r).first)
        #expect(first.frame == 2 && first.detail.hasPrefix("box x0"))
        #expect(first.detail.hasSuffix("(and 1 later frames)"))
    }

    @Test func exactLayoutSpikeCanHoldForThreeFramesButNotFour() throws {
        for hold in 0...5 {
            let spike: [Float] = [0, 0] + Array(repeating: 1, count: hold + 1) + [0]
            let r = exact(spike)
            if hold <= 3 {
                let first = try #require(findings(r).first)
                #expect(first.frame == 2 && first.detail.hasPrefix("exact rect x0"))
                r.inputs = [(spike.count - 1, "event:data")]
                #expect(findings(r).count == 1)
                r.inputs = [(spike.count - 1, "press")]
                #expect(findings(r).isEmpty)
            } else {
                #expect(findings(r).isEmpty)
            }
        }
        #expect(findings(exact([0, 0.25, 0])).count == 1)
        #expect(findings(exact([0, 1, 2, 3, 4, 5])).isEmpty)
        #expect(findings(exact([0, 1, 0], flags: Flags.scrolling)).isEmpty)
        #expect(findings(exact([0, 1, 0]), loops: [0]).isEmpty)
    }

    private func trajectory(_ deltas: [Float], input: Int? = nil, reset: Int? = nil) -> [MotionGateFinding] {
        var positions: [Float] = [0]
        for delta in deltas { positions.append((positions.last ?? 0) + delta) }
        let rec = exact(positions)
        if let input { rec.inputs = [(input, "toggle")] }
        if let reset { rec.instant[reset] = true }
        return findings(rec)
    }

    @Test func smoothDirectionalRetargetsAllowOneTurnPerAxis() {
        #expect(trajectory([3, 0.5, -1.2, 2.64, 6.48, 10], input: 3).isEmpty)
        #expect(trajectory([-10, -8, -1.2, 2.64, 6.48], input: 2, reset: 2).isEmpty)
        #expect(trajectory([0, 0.55, -0.44, -3.28, -6.78], input: 2).isEmpty)
        #expect(trajectory([0, -1, 1, 0]).map(\.frame) == [2])
        #expect(trajectory([0, 1, -1, 0], input: 2).map(\.frame) == [2])
        #expect(trajectory([0, -1, 1, -1, 1, 0], input: 2).map(\.frame) == [2])
        #expect(trajectory([5, 5, -1, 7, 5]).map(\.frame) == [3])
        #expect(trajectory([5, 2, -1.2, 2.64, 6.48, 8, 8, -1, 9, 8], input: 2).map(\.frame) == [8])
        // A held initial step is a spike at its departure. Continuous
        // movement followed by two still frames clears the input allowance.
        #expect(trajectory([5, 0, 0, -1, 3, 5], input: 1).map(\.frame) == [1])
        #expect(trajectory([5, 5, 0, 0, -1, 3, 5], input: 2).map(\.frame) == [5])
    }

    @Test func interruptedSidebarSpringsDoNotJitterAtSixtyOrOneHundredTwentyHz() {
        for (hz, scale): (Double, Float) in [(60, 2), (120, 2), (120, 1)] {
            let rt = Runtime<Bool>(state: true, viewport: Vec2(800, 240), pixelScale: scale) { open, _ in
                let sidebar = Spring(duration: 0.4, bounce: 0)
                let heading = Spring(duration: 0.2, bounce: 0)
                let icons: El<Bool> = row().key("header-icons").h(40).pl(open ? 12 : 100).motion(heading)
                    .child(el().key("icon-a").size(20, 20).bg(.white))
                    .child(el().key("icon-b").size(20, 20).bg(.white))
                    .child(text("Title").key("header-title").color(.white))
                return row().key("split").sizeFull().motion(sidebar)
                    .child(el().key("sidebar").w(open ? 276 : 0).hFull().bg(.white).motion(sidebar))
                    .child(col().key("main").grow().hFull().motion(sidebar).child(icons))
            }
            let run = MotionGateRun(rt, hz: hz)
            run.idle(0.5)
            run.step()
            for toggle in 0..<4 {
                run.act("toggle sidebar") { $0.update { open, _ in open.toggle() } }
                if toggle < 3 { run.play(0.08) }
            }
            run.play(0.6)
            let jitter = run.finish().filter { $0.kind == "pixel-jitter" }
            #expect(jitter.isEmpty, "hz \(hz), scale \(scale), \(jitter)")
        }
    }

    @Test func gapsAndExplicitIntentResetTheDetector() {
        for flags in [Flags.exiting, Flags.live, Flags.virtual] {
            #expect(findings(exact([0, 1, 0], flags: flags)).isEmpty)
        }
        let rec = exact([0, 1, 0])
        let t = rec.tracks[0]
        for reason in 0...12 {
            let fresh = exact([0, 1, 0])
            let track = fresh.tracks[0]
            switch reason {
            case 0: fresh.instant[1] = true
            case 1: track.paint[1]?.instant = true
            case 2: fresh.loads = [0]
            case 3: track.paint[1]?.intent = MotionIntent.jiggle.rawValue
            case 4: track.frames[1].1.op = 0.01
            case 5: track.frames[1].1.scale = 1.2
            case 6: track.frames[1].1.vis = [0, 0, 0, 0]
            case 7: track.words = [(1, "changed")]
            case 8: track.edits = [(1, "edited")]
            case 9: track.paint[1]?.exactPx = nil
            case 10: track.role = "textbox"
            case 11: track.frames[2].0 = 3
            default: fresh.start = 1
            }
            #expect(findings(fresh).isEmpty, "suppression \(reason)")
        }
        let parent = MotionGateTrack(path: "root")
        parent.frames = t.frames
        parent.frames[1].1.scale = 0.98
        t.parent = rec.tracks.count
        rec.tracks.append(parent)
        #expect(findings(rec).isEmpty)
    }

    @Test func realDrawCapturesOnlyDirectGlyphsAndCatchesMovedInk() throws {
        for scale: Float in [1, 1.5, 2] {
            let rt = Runtime<Void>(state: (), viewport: Vec2(400, 200), pixelScale: scale) { _, _ in
                col().key("holder").sizeFull()
                    .child(text("Steady label").key("label").color(.white))
                    .child(el().key("card").size(80, 24).bg(.white))
            }
            let run = MotionGateRun(rt, hz: 60)
            run.stepN(5)
            let label = try #require(run.rec.tracks.first { $0.path == rt.element(byKey: "label")?.path })
            let card = try #require(run.rec.tracks.first { $0.path == rt.element(byKey: "card")?.path })
            let holder = try #require(run.rec.tracks.first { $0.path == rt.element(byKey: "holder")?.path })
            let ink = try #require(label.paintAt(2)?.glyphPx)
            #expect(ink.origins.count > 3)
            #expect(holder.paintAt(2)?.glyphPx == nil && card.paintAt(2)?.glyphPx == nil)
            #expect(card.paintAt(2)?.boxPx?.z == 80 * scale)
            #expect(motionGateCheck(run.rec).allSatisfy { $0.kind != "pixel-jitter" })
            label.paint[2]?.glyphPx?.origins[1].x += 2
            card.paint[2]?.boxPx?.z += 0.5
            let issues = motionGateCheck(run.rec).filter { $0.kind == "pixel-jitter" }
            #expect(issues.count == 2)
            #expect(issues.allSatisfy { $0.frame == 2 })
        }
    }

    @Test func pressReleaseOnAFractionalOriginDoesNotReportGlyphJitter() throws {
        for scale: Float in [1, 1.5, 2] {
            for smooth in [true, false] {
                let rt = Runtime<Void>(state: (), viewport: Vec2(400, 200), pixelScale: scale) { _, _ in
                    var button: El<Void> = row().key("btn").size(80, 32).center()
                        .pressScale(0.98).onPress { _, _ in }.child(text("Save").color(.white))
                    if smooth {
                        button = button.absolute(x: 80.4, y: 104.5)
                            .pressMotion(Anim<Float>(curve: .tween(duration: 0.2, easing: .easeIn)),
                                         Anim<Float>(curve: .tween(duration: 0.16, easing: .easeOut)))
                    }
                    return col().sizeFull().child(button)
                }
                let run = MotionGateRun(rt, hz: 120)
                run.step()
                let p = try #require(rt.find("btn"))
                run.act("press") { $0.pointerDown(at: p, at: $0.currentTime) }
                run.play(0.4)
                run.act("release") { $0.pointerUp(at: p, at: $0.currentTime) }
                run.play(1)
                #expect(run.rec.tracks.contains { $0.paint.contains { $0?.glyphPx != nil } })
                let jitter = run.finish().filter { $0.kind == "pixel-jitter" }
                #expect(jitter.isEmpty, "scale \(scale) smooth \(smooth) \(jitter)")
            }
        }
    }
}
