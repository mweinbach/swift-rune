// crates/rune/src/runtime/tests/loop_step_cycle.rs
#if !os(WASI)
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Decorative opacity cycles")
struct CyclePatchTests {
    private static func cycle(_ fps: Float = 20) -> LoopSpec {
        .cycle(Cycle(period: 1, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], fps: fps))
    }

    private static let mono = SVGIcon(viewBox: 16, paths: ["M2 2 L14 14"], strokeWidth: 2)
    private static let painted = SVGIcon(viewBox: 16, body: """
        <rect width="16" height="16" fill="blue"/>
        <circle cx="8" cy="8" r="4" fill="red"/>
        """)
    private static let pulse = SVGIcon(viewBox: 16, body: """
        <circle cx="8" cy="8" r="4" fill="currentColor">
          <animate attributeName="opacity" values="0.2;1;0.2" dur="1s" repeatCount="indefinite"/>
        </circle>
        """)

    private func runtime(_ root: El<Void>) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(400, 300)) { _, _ in root }
    }

    private func compare(_ root: El<Void>, start: Double = 0, steps: Int = 22, dt: Double = 0.05,
                         source: SourceLocation = #_sourceLocation) {
        let fast = runtime(root), full = runtime(root)
        var frame = fast.renderFrame(at: start)
        _ = full.renderFrame(at: start)
        let info = fast.cyclePaintInfo(), paints = fast.paintCount
        var now = start
        for _ in 0..<steps {
            let old = frame.instances
            let result = fast.loopStep(frame: &frame, dt: dt, serial: info.paint, commit: fast.viewCommitCount)
            guard case .success(let indices) = result else {
                Issue.record("At \(now) fast step refused with \(result)", sourceLocation: source)
                return
            }
            #expect(indices == info.indices, sourceLocation: source)
            #expect(!indices.isEmpty, sourceLocation: source)
            #expect(fast.paintCount == paints, sourceLocation: source)
            for i in old.indices where frame.instances[i] != old[i] {
                #expect(indices.contains(UInt32(i)), sourceLocation: source)
            }
            now += dt
            let ordinary = full.renderFrame(at: now)
            let delta = LoopStepCheck.compare(frame.instances, ordinary.instances)
            guard delta.worst <= 1e-5 else {
                let pair = zip(frame.instances, ordinary.instances).first { $0 != $1 }
                Issue.record("At \(now) max difference \(delta.worst), \(frame.instances.count) vs \(ordinary.instances.count) instances. \(String(describing: pair))", sourceLocation: source)
                return
            }
            let actual = fast.elements(), expected = full.elements()
            #expect(actual.count == expected.count, sourceLocation: source)
            for (a, b) in zip(actual, expected) {
                #expect(a.path == b.path, sourceLocation: source)
                #expect(abs(a.opacity - b.opacity) <= 1e-6, sourceLocation: source)
                let ah = fast.hitGeometryByPath[a.path]?.opacity ?? -1
                let bh = full.hitGeometryByPath[a.path]?.opacity ?? -1
                #expect(abs(ah - bh) <= 1e-6, sourceLocation: source)
            }
        }
    }

    private func badge(_ fps: Float) -> El<Void> {
        el().key("dot").size(16, 16).bg(.white).a11yHidden()
            .child(text("!").key("glyph").color(.black)).looping(Self.cycle(fps))
    }

    @Test func groupedBadgeKeepsItsLayerAtPeak() {
        for fps: Float in [20, Cycle.DISPLAY_RATE] {
            let root: El<Void> = row().key("root").size(160, 60).child(badge(fps))
            let rt = runtime(root)
            let frame = rt.renderFrame(at: 0.5)
            let slots = frame.instances.indices.filter { frame.instances[$0].params.y == KIND_LAYER }
            #expect(slots.count == 1)
            #expect(rt.cyclePaintInfo().indices == slots.map(UInt32.init))
            compare(root)
            compare(root, start: 0.5)
        }
    }

    @Test func foldedGroupUnderStaticOpacity() {
        let inner: El<Void> = el().key("badge").size(16, 16).a11yHidden()
            .child(text("!").key("glyph").color(.white)).looping(Self.cycle())
        for opacity: Float in [0.5, 1] {
            let root: El<Void> = el().size(80, 40).child(el().size(16, 16).opacity(opacity).child(inner))
            let rt = runtime(root)
            let first = rt.renderFrame(at: 0)
            #expect(first.instances.count == 1)
            #expect(rt.cyclePaintInfo().indices == [0])
            compare(root)
        }
    }

    @Test func pillWithNestedContent() {
        let pill: El<Void> = row().key("pill").p(4).gap(4).rounded(8).bg(.black).border(1, .white)
            .a11yHidden().child(icon(Self.mono, size: 12).color(.white))
            .child(el().child(text("LIVE").color(.white).opacity(0.6))).looping(Self.cycle())
        compare(el().size(200, 60).child(pill))
    }

    @Test func leafAndMultiCommandCycles() {
        func leaf(_ e: El<Void>, dimmed: Bool = false, source: SourceLocation = #_sourceLocation) {
            let v = e.key("leaf").a11yHidden().looping(Self.cycle())
            compare(el().size(120, 40).child(dimmed ? el().size(48, 20).opacity(0.5).child(v) : v), source: source)
        }
        leaf(text("!").color(.white))
        leaf(text("LIVE").color(.white))
        leaf(text("Hi").size(48, 20).bg(.black).color(.white))
        leaf(text("!").color(.white), dimmed: true)
        leaf(icon(Self.mono, size: 16).size(20, 20).bg(.black).color(.white))
        leaf(icon(Self.painted, size: 16))
        leaf(el().size(16, 16).bg(.white).border(1, .black))
        leaf(el().size(24, 20).opacity(0.65).borderGradient(width: 2, top: .white, bottom: .black))
        leaf(el().size(24, 20).bg(.white).dashedBorder(2, .black))
        leaf(el().size(24, 20).gradient(.black, .white).border(2, .black))
    }

    @Test func simultaneousGradientAndBorderAtOpacityPeak() {
        let leaf: El<Void> = el().key("leaf").size(48, 40).gradient(.black, .white)
            .border(1, .white).a11yHidden().looping(Self.cycle())
        // Both commands start at 1 in params.w. Only the border tracks opacity.
        compare(leaf, start: 0.5)
    }

    @Test func refusalReasonsAreAtomic() {
        func refuse(_ child: El<Void>, _ reason: String, source: SourceLocation = #_sourceLocation) {
            let rt = runtime(el().size(20, 20).bg(.white).a11yHidden().looping(Self.cycle()).child(child))
            var frame = rt.renderFrame(at: 0)
            let old = frame.instances
            let result = rt.loopStep(frame: &frame, dt: 0.06)
            #expect(result == .failure(LoopStepRefusal(reason)), sourceLocation: source)
            #expect(rt.currentTime == 0, sourceLocation: source)
            #expect(old == frame.instances, sourceLocation: source)
        }
        refuse(el().size(8, 8).bg(.black).a11yHidden().looping(Self.cycle()), "a cycle with a nested loop")
        refuse(icon(Self.mono, size: 12).looping(.rotation(period: 1)), "a cycle with a nested loop")
        refuse(icon(Self.pulse, size: 12), "a cycle with a nested loop")
        refuse(el().size(8, 8).focusable(true), "a cycle that takes input")
        refuse(el().size(8, 8).hit(), "a cycle that takes input")
        refuse(text("!").selectable(true), "a cycle that takes input")
        refuse(el().size(8, 8).bg(.black).cache(), "a cycle in a layer")
        refuse(el().size(8, 8).bg(.black).blur(2), "a cycle in a layer")
        refuse(el().size(8, 8).bg(.black).rotate(0.5), "a cycle in a layer")
        refuse(el().size(8, 8).bg(.black).raise(), "a cycle with a lifted child")
        refuse(el().size(8, 8).bg(.black).opacity(0.003), "a cycle that shows or hides a child")
    }
    @Test func siblingGroupsAndAnimatedIconShareOneStep() {
        let root: El<Void> = row().size(260, 40)
            .child(badge(20).key("left"))
            .child(icon(Self.pulse, size: 16).color(.black))
            .child(badge(20).key("right"))
        compare(root, dt: 1.0 / 30)
    }

    @Test func checkedFramesIncludeCopiedDescendants() throws {
        let rt = runtime(row().size(200, 80).child(badge(20)))
        rt.loopCheck = LoopStepCheck()
        var frame = rt.renderFrame(at: 0)
        for _ in 0..<20 {
            let result = rt.loopStep(frame: &frame, dt: 0.05)
            #expect(result == .failure(LoopStepRefusal("checked against an ordinary frame")))
            frame = rt.renderFrame(at: rt.currentTime + 0.05)
            let checked = try #require(rt.loopChecked())
            #expect(checked.worst <= 1e-6)
        }
    }

    private func peer(_ key: String, spin: Bool) -> El<Void> {
        if spin { return icon(Self.mono, size: 16).key(key).color(.white).looping(.rotation(period: 1)) }
        return el().key(key).size(16, 16).bg(.white).a11yHidden().looping(Self.cycle())
    }

    private func far(_ spin: Bool) -> El<Void> {
        col().key("scroll").size(200, 120).scroll()
            .child(el().size(200, 2000).shrink(0)).child(peer("far", spin: spin))
    }

    @Test func offscreenLoopsSleepAndResumeOnScroll() throws {
        for spin in [false, true] {
            let idle = runtime(far(spin))
            var quiet = idle.renderFrame(at: 0)
            #expect(!idle.isAnimating)
            #expect(idle.nextWakeDeadline(after: 0) == nil)
            #expect(idle.loopStep(frame: &quiet, dt: 0.05) == .failure(LoopStepRefusal("no loop")))
            let root: El<Void> = col().size(400, 300).child(peer("top", spin: spin)).child(far(spin))
            let rt = runtime(root), ordinary = runtime(root)
            var frame = rt.renderFrame(at: 0)
            _ = ordinary.renderFrame(at: 0)
            let first = try rt.loopStep(frame: &frame, dt: 0.05).get()
            #expect(first.count == 1)
            let full = ordinary.renderFrame(at: 0.05)
            #expect(LoopStepCheck.compare(frame.instances, full.instances).worst <= 1e-6)
            for app in [rt, ordinary] {
                app.update(at: 0.05) { _, tx in tx.scrollToInstant("scroll", x: 0, y: 2000) }
            }
            for n in 2...12 {
                frame = rt.renderFrame(at: Double(n) * 0.05)
                _ = ordinary.renderFrame(at: Double(n) * 0.05)
            }
            let second = try rt.loopStep(frame: &frame, dt: 0.05).get()
            #expect(second.count == 2)
            let after = ordinary.renderFrame(at: rt.currentTime)
            #expect(LoopStepCheck.compare(frame.instances, after.instances).worst <= 1e-6)
        }
    }

    @Test func visibleBlockerDeterminesRefusal() {
        let root: El<Void> = col().size(400, 300).child(peer("top", spin: false))
            .child(peer("blurred", spin: false).blur(2)).child(far(false))
        let rt = runtime(root)
        var frame = rt.renderFrame(at: 0)
        #expect(rt.loopStep(frame: &frame, dt: 0.05) == .failure(LoopStepRefusal("a cycle in a layer")))
    }

    @Test func inaccessibleAndInvalidStops() {
        let zero = Cycle(period: 1, stops: [(0, 0.2), (0.5, 0), (1, 1)], fps: 20)
        let base: El<Void> = el().size(20, 20).bg(.white).child(text("!"))
        for (root, reason) in [(base.looping(Self.cycle()), "a cycle screen readers see"),
                               (base.a11yHidden().looping(.cycle(zero)), "a cycle paint didn't record")] {
            let rt = runtime(root)
            var frame = rt.renderFrame(at: 0)
            #expect(rt.loopStep(frame: &frame, dt: 0.05) == .failure(LoopStepRefusal(reason)))
        }
    }
}
#endif
