// crates/rune/tests/nested_fold_stability.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Nested timeline folds")
struct NestedFoldStabilityTests {
    private struct Session {
        var open = true
        let shells: Int
        var extraBodyHeight: Float = 0
    }

    private static func group(_ state: Session) -> El<Session> {
        let header: El<Session> = row().key("thought-head").wFull().h(28).centerY()
            .bg(.white).stickyTop(28).child(text("Thought").key("thought-title").color(.black))
        var wrap = col().key("thought-wrap").wFull().pt(6).child(header)
        if state.open {
            var body: El<Session> = col().key("thought-body").wFull()
            for index in 0..<36 {
                body = body.child(row().key("thought-body-\(index)").wFull().h(28).centerY()
                    .child(text("Reasoning step \(index) inspecting nested folds").color(.white)))
            }
            if state.extraBodyHeight > 0 {
                body = body.child(el().key("thought-extra").wFull().h(state.extraBodyHeight))
            }
            wrap = wrap.child(body)
        }
        let spring = Spring(duration: 0.2, bounce: 0)
        let thought = col().key("thought-row").wFull().foldGlide(spring).child(wrap)
        var inner = col().key("inner-rows").wFull().growth().child(thought)
        for index in 0..<state.shells {
            inner = inner.child(row().key("shell-\(index)").wFull().h(32).centerY()
                .child(text("Shell command \(index)").key("shell-text-\(index)").color(.white)))
        }
        let parent: El<Session> = row().key("group-head").wFull().h(28).centerY()
            .bg(.white).stickyTop(0).child(text("Context · steps").key("group-title").color(.black))
        return col().wFull().foldGlide(spring).child(col().key("group-wrap").wFull().child(parent).child(inner))
    }

    private func timeline(_ count: Int, scale: Float, extra: Float = 0) -> Runtime<Session> {
        Runtime(state: Session(shells: count, extraBodyHeight: extra), viewport: Vec2(420, 560), pixelScale: scale) { _, _ in
            let keys = ["history", "user", "context-group", "working"]
            let timeline: El<Session> = col().key("timeline").wFull().wholeRows().growth()
                .virtualRows(count: 4, estimatedRowHeight: 120, key: { _, index in keys[index] }) { state, index in
                    switch index {
                    case 0: el().wFull().h(1200)
                    case 1: col().wFull().h(68).bg(.white).child(text("Check nested fold animation").key("user-text").color(.black))
                    case 2: Self.group(state)
                    default: row().wFull().h(36).centerY().child(text("Working").key("working-text").color(.white))
                    }
                }
            return col().key("viewport").size(420, 560).scrollY(stickBottom: true).child(timeline)
        }
    }

    private func collapse(_ runtime: Runtime<Session>) {
        runtime.update { session, tx in
            session.open = false
            tx.keepOnScreen("thought-head")
        }
    }

    // With zero shells the inner disclosure is the final child and both
    // closing rows end at the held header. Only one may cut the hidden body.
    @Test(arguments: [4, 0], [Float(1), 1.25, 1.5, 2])
    func nestedCollapse(shells: Int, scale: Float) throws {
        for hz in [60.0, 120.0] {
            let run = MotionGateRun(timeline(shells, scale: scale), hz: hz)
            run.idle(0.15)
            run.step()
            func find(_ key: String, in elements: [ElementInfo]) throws -> ElementInfo {
                try #require(elements.first { !$0.exiting && $0.key == key })
            }
            let base = run.rt.elements()
            let pinned = ["working"] + (0..<shells).map { "shell-\($0)" }
            let rows = try pinned.map { try find($0, in: base) }
            for (index, item) in rows.enumerated() {
                #expect(item.visible[3] >= (index == 0 ? 36 : 32) - 0.5 / scale)
            }
            let head = try find("thought-head", in: base)
            #expect(head.stuck > 400)
            #expect(abs(head.rect[1] - 28) * scale < 0.5)
            var previous = head.rect[1]
            var settled = false
            run.act("collapse thought", collapse)
            let frames = Int((hz * 0.9).rounded())
            for frame in 0..<frames {
                let live = run.rt.elements()
                for (index, key) in pinned.enumerated() {
                    let row = try find(key, in: live)
                    #expect(abs(row.rect[1] - rows[index].rect[1]) * scale < 0.5, "\(key) frame \(frame) at \(hz) Hz")
                    #expect(row.visible[3] >= (index == 0 ? 36 : 32) - 0.5 / scale)
                }
                let current = try find("thought-head", in: live)
                #expect(current.rect[1] >= max(28, previous) - 0.5 / scale, "frame \(frame) at \(hz) Hz")
                #expect(current.visible[3] >= 28 - 0.51 / scale)
                previous = current.rect[1]
                for item in live where item.key?.hasPrefix("thought-body-") == true && item.visible[3] * scale >= 0.5 {
                    #expect((previous - item.visible[1]) * scale < 0.5, "frame \(frame) at \(hz) Hz, \(item.key ?? "")")
                }
                if !run.rt.isAnimating && frame > 5 { settled = true }
                if frame + 1 < frames { run.step() }
            }
            #expect(settled)
            let bad: Set<String> = ["pixel-jitter", "pinned-tail-jitter", "fold-header-overlap", "scroll-fight",
                                    "jump", "reversal", "overshoot", "excursion", "ink-overlap"]
            let keys = ["viewport", "working", "shell-", "thought-head", "thought-body", "group-head"]
            let issues = run.finish().filter { finding in
                bad.contains(finding.kind) && keys.contains { finding.element.contains($0) }
            }
            #expect(issues.isEmpty)
        }
    }

    @Test(arguments: [Float(1), 2, 3], [Float(0), 40])
    func givingWayWithAFractionalHeightHasNoPostSettleJump(extra: Float, scrollUp: Float) throws {
        for hz in [60.0, 120.0] {
            let runtime = timeline(4, scale: 1.25, extra: extra)
            if scrollUp > 0 {
                _ = runtime.frame(at: 0)
                runtime.update { _, tx in tx.scrollToInstant("viewport", x: 0, y: 1942 + extra - scrollUp) }
                for _ in 0..<6 { _ = runtime.frame(at: runtime.currentTime + 1 / hz) }
            }
            let run = MotionGateRun(runtime, hz: hz)
            run.idle(0.15)
            run.step()
            let elements = runtime.elements()
            let head = try #require(elements.first { !$0.exiting && $0.key == "thought-head" })
            #expect(head.stuck > 400)
            let base = try #require(elements.first { !$0.exiting && $0.key == "working" }).rect[1]
            run.act("collapse thought", collapse)
            var settled: Int?
            for frame in 0..<Int((hz * 1.2).rounded()) {
                if scrollUp == 0 {
                    let working = try #require(runtime.elements().first { !$0.exiting && $0.key == "working" })
                    #expect(abs(working.rect[1] - base) * 1.25 < 0.5, "frame \(frame) at \(hz) Hz")
                }
                if frame > 5 && !runtime.isAnimating {
                    settled = run.rec.frames - 1
                    break
                }
                run.step()
            }
            let landing = try #require(settled)
            try #require(landing >= 5)
            for _ in 0..<30 { run.step() }
            let bad: Set<String> = ["pixel-jitter", "pinned-tail-jitter", "fold-header-overlap", "scroll-fight",
                                    "jump", "reversal", "overshoot", "excursion", "ink-overlap"]
            let keys = ["viewport", "user", "working", "shell-", "thought-head", "thought-body", "group-head"]
            let issues = run.finish().filter { finding in
                bad.contains(finding.kind) && keys.contains { finding.element.contains($0) }
            }
            #expect(issues.isEmpty)
            for suffix in ["/user", "/group-head", "/thought-head"] {
                try checkPaint(run.rec, suffix: suffix, landing: landing, text: false)
            }
            for suffix in ["/user-text", "/group-title", "/thought-title", "/shell-text-0", "/working-text"] {
                try checkPaint(run.rec, suffix: suffix, landing: landing, text: true)
            }
        }
    }

    @Test func glyphOriginsIncludeThePhaseBakedIntoTheMask() throws {
        let raw = RenderInstance(rect: SIMD4(30, 428, 12, 14), params: SIMD4(0, KIND_GLYPH, 0, 1))
        let fix = (index: 0, normUV: SIMD4<Float>(0.5, 0.25, 0.75, 0.5), texW: Float(12),
                   texH: Float(14), page: UInt16(1), forceScaled: false)
        var next = raw
        next.rect.y += 1
        let a = MotionGatePixelProbe(exact: .zero, box: .zero, instances: [raw], glyphs: [fix][...],
                                     icon: false, masks: [SIMD3(0.5, 0.25, 1): 0.75])
        let b = MotionGatePixelProbe(exact: .zero, box: .zero, instances: [next], glyphs: [fix][...],
                                     icon: false, masks: [SIMD3(0.5, 0.25, 2): 0.75])
        let first = try #require(a.glyph)
        let last = try #require(b.glyph)
        #expect(first.bounds.y == 428.75)
        #expect(first.bounds.w == 442.75)
        #expect(last.origins[0].y - first.origins[0].y == 0.25)
    }

    private func checkPaint(_ recording: MotionGateRecording, suffix: String, landing: Int, text: Bool) throws {
        let key = "/@" + suffix.dropFirst()
        let track = try #require(recording.tracks.first { $0.path.hasSuffix(key) }, "Missing \(key)")
        func sample(_ frame: Int) throws -> (y: Float, exact: Float, origins: [Float]) {
            let paint = try #require(track.paintAt(frame))
            let exact = try #require(paint.exactPx).y
            if text {
                let glyphs = try #require(paint.glyphPx)
                try #require(!glyphs.origins.isEmpty)
                return (glyphs.bounds.y, exact, glyphs.origins.map(\.y))
            }
            return (try #require(paint.boxPx).y, exact, [])
        }
        let rest = try sample(landing)
        var prior: (y: Float, exact: Float)?
        for frame in (landing - 5)..<recording.frames {
            let value = try sample(frame)
            #expect(value.origins.count == rest.origins.count)
            if let prior {
                let error = abs((value.y - prior.y) - (value.exact - prior.exact))
                // During motion glyphs may round to any of four phase bins.
                #expect(error < (text ? 0.30 : 0.10), "\(suffix) frame \(frame), settled at \(landing)")
            }
            if frame >= landing || abs(value.exact - rest.exact) < 0.05 {
                let tolerance: Float = frame >= landing ? 0.0001 : 0.10
                #expect(abs(value.y - rest.y) < tolerance, "\(suffix) frame \(frame), settled at \(landing)")
                let maxError = zip(value.origins, rest.origins).map { abs($0 - $1) }.max() ?? 0
                #expect(maxError < tolerance, "\(suffix) frame \(frame), settled at \(landing)")
            }
            prior = (value.y, value.exact)
        }
    }

    @Test(arguments: [4, 0], [Float(1), 1.25, 1.5, 2])
    func strictPaintReplay(shells: Int, scale: Float) {
        let runtime = timeline(shells, scale: scale)
        runtime.setPaintKeepStrict(true)
        _ = runtime.renderFrame(at: 0)
        for _ in 0..<6 {
            _ = runtime.renderFrame(at: runtime.currentTime + 1 / 60)
            #expect(runtime.paintKeepMismatches == 0)
        }
        collapse(runtime)
        for index in 0..<60 {
            _ = runtime.renderFrame(at: runtime.currentTime + (index == 0 ? 0 : 1 / 60))
            #expect(runtime.paintKeepMismatches == 0)
        }
        let moving = runtime.isAnimating
        #expect(!moving)
    }
}
