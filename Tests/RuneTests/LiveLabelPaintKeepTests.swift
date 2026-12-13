// crates/rune/src/runtime/paint/keep_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Retaining fixed-size live labels")
struct LiveLabelPaintKeepTests {
    private final class Values: Sendable {
        let first = LiveText("100.00 bar")
        let second = LiveText("200.00 bar")
        let wrapped = LiveText("short")
        let truncated = LiveText("ok")
        let clamped = LiveText("one")
        let rounded = LiveText("fit")
    }

    private func make(_ state: Values, scale: Float, copy: Bool) -> Runtime<Values> {
        let rt = Runtime(state: state, viewport: Vec2(320, 320), pixelScale: scale) { s, _ in
            let style = TextStyle(size: 12, weight: 400).features("'tnum' 1")
            let first: El<Values> = text("000.00 bar").key("a").size(100, 20).font(style).liveText(s.first)
            let second: El<Values> = text("000.00 bar").key("b").size(100, 20).font(style).liveText(s.second)
            let wrapped: El<Values> = text("init").key("wrapped").size(90, 60).wrap(.wrap).liveText(s.wrapped)
            let truncated: El<Values> = text("init").key("truncated").size(70, 20).truncate().liveText(s.truncated)
            let clamped: El<Values> = text("init").key("clamped").size(90, 44).maxLines(2).liveText(s.clamped)
            let rounded: El<Values> = el().size(90, 24).clipRounded(8)
                .child(text("init").key("rounded").size(90, 20).liveText(s.rounded))
            return col().sizeFull().gap(4).p(8)
                .child(first).child(second).child(wrapped).child(truncated).child(clamped).child(rounded)
        }
        rt.textSystem.smoothing = .off
        rt.setPaintKeepCopies(copy)
        rt.setPaintKeepStrict(true)
        return rt
    }

    private func shared(_ lhs: RetainedLabelDraws?, _ rhs: RetainedLabelDraws?) -> Bool {
        guard let lhs, let rhs, !lhs.draws.isEmpty else { return false }
        return lhs.draws.withUnsafeBufferPointer { a in
            rhs.draws.withUnsafeBufferPointer { $0.baseAddress == a.baseAddress }
        }
    }

    private func find(_ id: String, in node: AccessibilityNode) -> String? {
        if node.id == id { return node.value ?? node.label }
        return node.children.lazy.compactMap { find(id, in: $0) }.first
    }

    @Test(arguments: [Float(1), 1.25, 2])
    func liveLabelsChangeOnTheTickAndKeepCleanSiblings(_ scale: Float) throws {
        let state = Values()
        let rt = make(state, scale: scale, copy: true)
        let check = make(state, scale: scale, copy: false)
        let fresh = make(state, scale: scale, copy: false)
        var tick = 0
        @discardableResult
        func step(_ source: SourceLocation = #_sourceLocation) -> [RenderInstance] {
            let time = Double(tick) / 60
            tick += 1
            fresh.labelDraws.removeAll()
            fresh.paintCommands = nil
            let baseline = fresh.renderFrame(at: time)
            for target in [rt, check] {
                let frame = target.renderFrame(at: time)
                let equal = frame.instances == baseline.instances && frame.marks == baseline.marks
                #expect(equal, sourceLocation: source)
                #expect(target.paintKeepMismatches == 0, sourceLocation: source)
            }
            return baseline.instances
        }
        step()
        let ids = Dictionary(uniqueKeysWithValues: rt.flatNodes.compactMap { node in
            node.key.map { ($0, node.nodeId) }
        })
        let a = try #require(ids["a"]), b = try #require(ids["b"])
        let commits = rt.commitCount
        let initial = rt.labelDraws
        let steady = step()
        if PaintKeepSettings.process.enabled {
            for (key, id) in ids {
                let kept = shared(initial[id], rt.labelDraws[id])
                #expect(kept, "idle \(key)")
            }
        }
        #expect(find("a", in: rt.accessibilitySnapshot()) == "100.00 bar")
        #expect(state.first.set("987.65 bar"))
        let changed = step() != steady
        #expect(changed)
        #expect(find("a", in: rt.accessibilitySnapshot()) == "987.65 bar")
        #expect(!shared(initial[a], rt.labelDraws[a]))
        if PaintKeepSettings.process.enabled { #expect(shared(initial[b], rt.labelDraws[b])) }
        let updated = rt.labelDraws
        step()
        if PaintKeepSettings.process.enabled { #expect(shared(updated[a], rt.labelDraws[a])) }

        state.wrapped.set("A long live caption that wraps across several lines inside its fixed box")
        state.truncated.set("A very long single-line live ticker that overflows seventy points")
        state.clamped.set("Line one and line two and line three and line four overflowing the clamp")
        state.rounded.set("Overflowing text inside a rounded clip container")
        let changedOverflow = step()
        let overflowing = rt.labelDraws
        for id in ids.values where id != a && id != b {
            #expect(!shared(updated[id], overflowing[id]))
        }
        // A different first-frame elision path can change glyph widths and UVs
        // even when the source and every geometry input are unchanged.
        let unchangedOnNextFrame = step() == changedOverflow
        #expect(unchangedOnNextFrame)
        if PaintKeepSettings.process.enabled {
            for (key, id) in ids {
                let kept = shared(overflowing[id], rt.labelDraws[id])
                #expect(kept, "overflow \(key)")
            }
        }
        state.wrapped.set("two\nlines")
        state.truncated.set("")
        state.clamped.set("ok")
        state.rounded.set("short")
        step()
        step()
        #expect(rt.commitCount == commits)
    }
}

extension LiveLabelPaintKeepTests {
    @Test func aChangingClipExposesPreviouslyCulledGlyphs() throws {
        func make(_ copy: Bool) -> Runtime<Int> {
            let rt = Runtime(state: 0, viewport: Vec2(360, 120)) { step, _ in
                let width: Float = step == 0 ? 58 : (step == 1 ? 104 : 290)
                let label: El<Int> = text("ABCDEFGHIJKLMNOPQRSTUVWXYZ").key("long")
                    .size(288, 38).shrink(0).pl(5)
                return col().sizeFull().p(8)
                    .child(row().size(width, 64).clipRounded(6).child(label))
            }
            rt.textSystem.smoothing = .off
            rt.setPaintKeepCopies(copy)
            rt.setPaintKeepStrict(true)
            return rt
        }
        let rt = make(true), fresh = make(false)
        var oldCount = 0
        for i in 0..<3 {
            if i > 0 {
                for target in [rt, fresh] { target.update { $0 = i; $1.instant() } }
            }
            for j in 0..<2 {
                let t = Double(i) + Double(j) * 0.01
                fresh.labelDraws.removeAll()
                fresh.paintCommands = nil
                let actual = rt.renderFrame(at: t), expected = fresh.renderFrame(at: t)
                let same = actual.instances == expected.instances && actual.marks == expected.marks
                #expect(same)
                if j == 0 {
                    #expect(actual.instances.count > oldCount)
                    oldCount = actual.instances.count
                } else if PaintKeepSettings.process.enabled {
                    let node = try #require(rt.flatNodes.first { $0.key == "long" })
                    let sample = try #require(rt.labelDraws[node.nodeId])
                    #expect((sample.clippedTo == nil) == (i == 2))
                    #expect(rt.paintKeepLastKept > 0)
                }
            }
        }
    }
}
