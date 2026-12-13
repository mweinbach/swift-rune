// crates/rune/src/runtime/paint/cycle_fast_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("In-place opacity paint")
struct OpacityStepTests {
    private let dt = 1.0 / 60
    private let size = Vec2(300, 180)

    /// Compare every command with an independent ordinary paint. A fallback
    /// must preserve the old frame, clock and paint count until that paint.
    private func compare<State>(_ fast: Runtime<State>, _ reference: Runtime<State>,
                                startingAt start: Double, steps: Int = 35,
                                minimum: Int = 15, shouldFinish: Bool = true,
                                source: SourceLocation = #_sourceLocation) {
        var frame = fast.renderFrame(at: start)
        _ = reference.renderFrame(at: start)
        var hits = 0
        var finished = false
        var reason: LoopStepRefusal?
        var now = start
        for _ in 0..<steps {
            let before = frame.instances
            let paints = fast.paintCount
            let commits = fast.viewCommitCount
            let result = fast.loopStep(frame: &frame, dt: dt, serial: fast.cyclePaintInfo().paint, commit: commits)
            #expect(fast.paintCount == paints, sourceLocation: source)
            #expect(fast.viewCommitCount == commits, sourceLocation: source)
            switch result {
            case .failure(let error):
                if reason == nil { reason = error }
                #expect(fast.currentTime == now, sourceLocation: source)
                let same = frame.instances == before
                #expect(same, sourceLocation: source)
                if hits > 0 { finished = true }
                frame = fast.renderFrame(at: now + dt)
            case .success(let indices):
                hits += 1
                #expect(!indices.isEmpty, sourceLocation: source)
                #expect(indices == Set(indices).sorted(), sourceLocation: source)
                #expect(fast.currentTime == now + dt, sourceLocation: source)
                for i in before.indices where before[i] != frame.instances[i] {
                    #expect(indices.contains(UInt32(i)), sourceLocation: source)
                }
            }
            now += dt
            let ordinary = reference.renderFrame(at: now)
            let equal = frame.instances == ordinary.instances
            if !equal {
                let diff = zip(frame.instances, ordinary.instances).first { $0 != $1 }
                Issue.record("Different commands at \(now) with \(result) \(String(describing: diff))", sourceLocation: source)
                break
            }
            #expect(frame.marks == ordinary.marks, sourceLocation: source)
            let opacities = fast.elements().map(\.opacity)
            #expect(opacities == reference.elements().map(\.opacity), sourceLocation: source)
            for element in fast.elements() {
                #expect(fast.hitGeometryByPath[element.path]?.opacity ==
                        reference.hitGeometryByPath[element.path]?.opacity, sourceLocation: source)
            }
        }
        #expect(hits >= minimum, "First refusal \(String(describing: reason))", sourceLocation: source)
        if shouldFinish { #expect(finished, sourceLocation: source) }
    }

    private func panel() -> Runtime<Float> {
        let rt = Runtime<Float>(state: 0.2, viewport: size) { opacity, _ in
            col().sizeFull().child(
                row().key("panel").size(180, 60).gap(8).opacity(opacity)
                    .bg(Color(r: 0.15, g: 0.25, b: 0.45))
                    .child(el().key("child").size(30, 30).bg(.white).hit())
                    .child(el().size(40, 30).bg(.black)))
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0) { value, tx in
            value = 1
            tx.motionCurve(Curve.linear(0.4))
        }
        return rt
    }

    @Test func isolatedLayerAndChildHits() {
        let fast = panel()
        compare(fast, panel(), startingAt: dt)
        #expect(fast.element(byKey: "child")?.opacity == 1)
    }

    @Test func leafBoxesAndGlyphs() {
        func fixture() -> Runtime<Float> {
            let rt = Runtime<Float>(state: 0.25, viewport: size) { opacity, _ in
                col().sizeFull().gap(8)
                    .child(el().key("badge").size(90, 28).opacity(opacity).bg(Color(r: 0.2, g: 0.5, b: 0.85)))
                    .child(el().key("white").size(90, 28).opacity(opacity).bg(.white))
                    .child(text("fading label").key("label").opacity(opacity))
            }
            _ = rt.renderFrame(at: 0)
            rt.update(at: 0) { value, tx in
                value = 0.9
                tx.motionCurve(Curve.tween(duration: 0.35, easing: .easeOut))
            }
            return rt
        }
        compare(fixture(), fixture(), startingAt: dt, steps: 45, minimum: 10)
    }

    private func tween() -> Runtime<Void> {
        let leaf = Tween<Float>.linear(from: 0.2, to: 0.9, duration: 0.4)
        let panel = Tween<Float>.linear(from: 0.3, to: 0.95, duration: 0.4)
        return Runtime(state: (), viewport: size) { _, _ in
            col().sizeFull().gap(8)
                .child(el().key("leaf").size(100, 24).bg(.white).liveOpacity(leaf.binding))
                .child(row().key("panel").size(140, 32).gap(6).bg(.black).liveOpacity(panel.binding)
                    .child(el().size(20, 20).bg(.white))
                    .child(el().size(20, 20).bg(.white)))
        }
    }

    @Test func liveTweenAndExternalWake() {
        compare(tween(), tween(), startingAt: 0)
        let rt = tween()
        var frame = rt.renderFrame(at: 0)
        rt.liveLane.waker.notify()
        let result = rt.loopStep(frame: &frame, dt: dt)
        #expect(result == .failure(LoopStepRefusal("a live value")))
        #expect(rt.liveLane.waker.isVisiblePending)
        #expect(rt.livePending)
        #expect(rt.currentTime == 0)
    }

    @Test func liveSpringAndDirectRetarget() {
        func fixture(_ smooth: Bool) -> Runtime<Void> {
            let alpha = Live<Float>(0.3)
            let rt = Runtime(state: (), viewport: size) { _, _ in
                col().sizeFull().child(el().size(90, 24).key("leaf").bg(.white)
                    .liveOpacity(smooth ? alpha.smooth(.smooth) : alpha.binding))
            }
            var frame = rt.renderFrame(at: 0)
            alpha.set(0.8)
            let result = rt.loopStep(frame: &frame, dt: dt)
            #expect(result == .failure(LoopStepRefusal("a live value")))
            #expect(rt.livePending)
            return rt
        }
        compare(fixture(true), fixture(true), startingAt: dt, steps: 20, minimum: 10, shouldFinish: false)
        let direct = fixture(false)
        _ = direct.renderFrame(at: dt)
        #expect(direct.element(byKey: "leaf")?.opacity == 0.8)
    }

    @Test func staleCommandsDoNotAdvanceTracks() throws {
        let rt = panel()
        var frame = rt.renderFrame(at: dt)
        let index = try #require(frame.instances.firstIndex { $0.params.y == KIND_LAYER })
        let before = frame.instances[index]
        frame.instances[index].rect.x += 1
        let refused = rt.loopStep(frame: &frame, dt: dt)
        #expect(refused == .failure(LoopStepRefusal("a slot moved")))
        #expect(rt.currentTime == dt)
        frame.instances[index] = before
        let changed = try rt.loopStep(frame: &frame, dt: dt).get()
        #expect(changed == [UInt32(index)])
        #expect(rt.currentTime == 2 * dt)
    }

    @Test func otherTracksRaisedChildrenAndVisibilityObserversRequirePaint() {
        for scenario in 0...2 {
            let rt = Runtime<Float>(state: 0.2, viewport: size) { value, _ in
                var item: El<Float> = el().key("leaf").size(90, 24).bg(.white)
                switch scenario {
                case 0: item = item.offset(value * 100, 0)
                case 1: item = item.opacity(value).child(el().size(30, 24).bg(.black).raise())
                default: item = item.opacity(value).onVisible { _, _, _ in }
                }
                return col().sizeFull().child(item)
            }
            _ = rt.renderFrame(at: 0)
            rt.update(at: 0) { value, tx in
                value = 0.9
                tx.motionCurve(Curve.linear(0.3))
            }
            var frame = rt.renderFrame(at: dt)
            let result = rt.loopStep(frame: &frame, dt: dt)
            #expect(result == .failure(LoopStepRefusal("motion: a track")), "scenario \(scenario)")
            #expect(rt.currentTime == dt)
        }
    }

    @Test func explicitTweenAlongsideRotatingGlyph() {
        func fixture() -> Runtime<Float> {
            let spinner = SVGIcon(viewBox: 16, paths: ["M 8 2 A 6 6 0 1 1 2 8"], strokeWidth: 2)
            let rt = Runtime<Float>(state: 0.25, viewport: size) { opacity, _ in
                col().sizeFull().gap(6)
                    .child(el().key("badge").size(90, 28).bg(.white).opacity(opacity)
                        .opacityMotion(Curve.linear(0.3)))
                    .child(icon(spinner, size: 16).key("spinner").size(24, 24)
                        .color(.white).looping(.rotation(period: 1)))
            }
            _ = rt.renderFrame(at: 0)
            rt.update(at: 0) { value, _ in value = 0.9 }
            return rt
        }
        let fast = fixture()
        compare(fast, fixture(), startingAt: dt, steps: 23, minimum: 15)
        #expect(fast.element(byKey: "badge")?.opacity == 0.9)
    }

    @Test func liveTextChangeCannotBeLostToATween() {
        let textValue = LiveText("init")
        let alpha = Tween<Float>.linear(from: 0.2, to: 0.9, duration: 0.4)
        let rt = Runtime(state: (), viewport: size) { _, _ in
            col().sizeFull()
                .child(el().key("a").size(80, 30).bg(.white).liveOpacity(alpha.binding))
                .child(text("init").key("content").liveText(textValue))
        }
        var frame = rt.renderFrame(at: 0)
        textValue.set("changed")
        let result = rt.loopStep(frame: &frame, dt: dt)
        #expect(result == .failure(LoopStepRefusal("a live value")))
        #expect(rt.liveLane.waker.isVisiblePending)
        _ = rt.renderFrame(at: dt)
        #expect(rt.element(byKey: "content")?.text == "changed")
    }
}
