import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Ports `crates/rune-kit/src/controls/number_field/scrub_tests.rs` (upstream fdb9e7c4f).
@Suite("Sync3355 Kit NumberField scrubbing")
struct Sync3355KitNumberFieldScrubTests {
    private static func spec(
        min: Double? = nil, max: Double? = nil, step: Double = 1.0, decimals: UInt8? = nil
    ) -> NumberFieldSpec {
        NumberFieldSpec.normalized(
            min: min, max: max, step: step, pageStep: nil, decimals: decimals, fixedDecimals: false, allowEmpty: true
        )
    }

    private static func ctx(_ spec: NumberFieldSpec, rate: Float, value: Double?, text: String) -> NumberScrubContext {
        NumberScrubContext(spec: spec, rate: rate, currentValue: value, currentText: text)
    }

    // MARK: machine

    @Test("dead zone focuses on click; cancelled or vertical pending presses do nothing")
    func machineDeadZone() {
        let c = Self.ctx(Self.spec(decimals: 0), rate: numberDefaultScrubRate, value: 10, text: "10")
        var s = NumberScrubState.idle
        #expect(stepNumberScrub(&s, .down(point: Vec2(50, 20)), c).isEmpty)
        #expect(stepNumberScrub(&s, .move(point: Vec2(52.5, 20.5), shift: false, alt: false), c).isEmpty)
        #expect(stepNumberScrub(&s, .up(point: Vec2(52.5, 20.5), cancelled: false, escaped: false), c) == [.focusInput])
        #expect(s == .idle)

        #expect(stepNumberScrub(&s, .down(point: Vec2(50, 20)), c).isEmpty)
        #expect(stepNumberScrub(&s, .up(point: Vec2(50, 20), cancelled: true, escaped: false), c).isEmpty)
        #expect(s == .idle)

        #expect(stepNumberScrub(&s, .down(point: Vec2(50, 20)), c).isEmpty)
        #expect(stepNumberScrub(&s, .move(point: Vec2(50, 35), shift: false, alt: false), c).isEmpty)
        #expect(stepNumberScrub(&s, .up(point: Vec2(50, 35), cancelled: false, escaped: false), c).isEmpty)
        #expect(s == .idle)
    }

    @Test("modifiers integrate incrementally without jumps; Grip ends lost releases")
    func machineModifiersAndLostRelease() {
        let c = Self.ctx(Self.spec(min: -100, max: 100), rate: 4, value: 10, text: "10")
        var s = NumberScrubState.idle
        _ = stepNumberScrub(&s, .down(point: Vec2(100, 10)), c)
        #expect(stepNumberScrub(&s, .move(point: Vec2(108, 10), shift: false, alt: false), c) == [.began(10), .changed(12)])
        #expect(stepNumberScrub(&s, .move(point: Vec2(112, 10), shift: true, alt: false), c) == [.changed(22)])
        #expect(stepNumberScrub(&s, .move(point: Vec2(120, 10), shift: false, alt: true), c) == [.changed(22.2)])
        #expect(stepNumberScrub(&s, .move(point: Vec2(124, 10), shift: false, alt: false), c) == [.changed(23.2)])
        #expect(stepNumberScrub(&s, .pointerMoved(point: Vec2(130, 10)), c).isEmpty)
        #expect(stepNumberScrub(&s, .pointerMoved(point: Vec2(131, 10)), c) == [.ended(23.2)])
        #expect(s == .idle)
    }

    @Test("Escape cancels and restores an empty starting value")
    func machineEscapeRestoresEmpty() {
        let c = Self.ctx(Self.spec(min: 0, max: 50, decimals: 0), rate: 4, value: nil, text: "")
        var s = NumberScrubState.idle
        _ = stepNumberScrub(&s, .down(point: Vec2(40, 10)), c)
        #expect(stepNumberScrub(&s, .move(point: Vec2(56, 10), shift: false, alt: false), c) == [.began(0), .changed(4)])
        #expect(
            stepNumberScrub(&s, .up(point: Vec2(56, 10), cancelled: true, escaped: true), c)
                == [.cancelled(startNumeric: 0, restoreValue: nil, restoreText: "", changed: true)]
        )
        #expect(s == .idle)
    }

    @Test("non-escape cancellation of an active scrub ends and keeps the value")
    func machineCancelledWithoutEscapeEnds() {
        let c = Self.ctx(Self.spec(), rate: 4, value: 1, text: "1")
        var s = NumberScrubState.idle
        _ = stepNumberScrub(&s, .down(point: Vec2(0, 0)), c)
        _ = stepNumberScrub(&s, .move(point: Vec2(8, 0), shift: false, alt: false), c)
        #expect(stepNumberScrub(&s, .up(point: Vec2(8, 0), cancelled: true, escaped: false), c) == [.ended(3)])
    }

    @Test("scrub rate normalises non-finite and non-positive values")
    func rateNormalisation() {
        #expect(normalizeNumberScrubRate(.nan) == numberDefaultScrubRate)
        #expect(normalizeNumberScrubRate(0) == numberDefaultScrubRate)
        #expect(normalizeNumberScrubRate(-2) == numberDefaultScrubRate)
        #expect(normalizeNumberScrubRate(7) == 7)
    }

    // MARK: runtime

    struct S {
        var nf: NumberFieldState
        var events: [String] = []
        var changes: [Double?] = []
        var commits: [Double?] = []
    }

    private static func rect<St>(_ rt: Runtime<St>, suffix: String) -> [Float]? {
        rt.elements().first { $0.path.hasSuffix(suffix) }?.rect
    }

    @Test("prefix scrub clamps, rounds to decimals, and reports one lifecycle without focusing")
    func prefixScrubLifecycle() throws {
        let rt = Runtime(state: S(nf: NumberFieldState(0.0)), viewport: Vec2(320, 120), systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return col().p(20).child(
                NumberField<S>(key: "x-field", s.nf, \.nf)
                    .label("X")
                    .prefix("X")
                    .step(0.1)
                    .range(-1.0...1.0)
                    .decimals(1)
                    .scrub()
                    .scrubRate(5)
                    .onScrub { s, v, phase, _ in s.events.append("\(v):\(phase)") }
                    .build(k, cx: cx)
            )
        }
        rt.frame(at: 0)
        let r = try #require(Self.rect(rt, suffix: "/@prefix"))
        let p = Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
        rt.pointerMove(to: p, at: 0)
        rt.pointerDown(at: p, at: 0)
        rt.pointerMove(to: Vec2(p.x + 15, p.y + 60), at: 0.01)
        rt.frame(at: 0.01)
        #expect(rt.state.nf.value == 0.3)
        #expect(rt.state.nf.text == "0.3")

        rt.pointerMove(to: Vec2(p.x + 200, p.y + 60), at: 0.02)
        rt.frame(at: 0.02)
        #expect(rt.state.nf.value == 1.0)
        let atMax = rt.state.events.count
        rt.pointerMove(to: Vec2(p.x + 240, p.y + 60), at: 0.03)
        rt.frame(at: 0.03)
        #expect(rt.state.events.count == atMax)

        rt.pointerMove(to: Vec2(p.x + 230, p.y + 60), at: 0.04)
        rt.frame(at: 0.04)
        #expect(rt.state.nf.value == 0.8)

        rt.pointerUp(at: Vec2(p.x + 230, p.y + 60), at: 0.05)
        rt.frame(at: 0.05)
        #expect(rt.state.events == ["0.0:began", "0.3:changed", "1.0:changed", "0.8:changed", "0.8:ended"])
        #expect(!rt.state.nf.isFocused)
    }

    @Test("without onScrub, scrubbing falls back to onChange while dragging and onCommit once on release")
    func fallbackCallbacks() throws {
        let rt = Runtime(state: S(nf: NumberFieldState(10.0)), viewport: Vec2(320, 120), systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return col().p(20).child(
                NumberField<S>(key: "x-field", s.nf, \.nf)
                    .prefix("X")
                    .step(1)
                    .decimals(0)
                    .scrub()
                    .scrubRate(4)
                    .onChange { s, v in s.changes.append(v) }
                    .onCommit { s, v in s.commits.append(v) }
                    .build(k, cx: cx)
            )
        }
        rt.frame(at: 0)
        let r = try #require(Self.rect(rt, suffix: "/@prefix"))
        let p = Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
        rt.pointerDown(at: p, at: 0)
        rt.pointerMove(to: Vec2(p.x + 8, p.y), at: 0.01)
        rt.frame(at: 0.01)
        rt.pointerMove(to: Vec2(p.x + 16, p.y), at: 0.02)
        rt.frame(at: 0.02)
        #expect(rt.state.changes == [12.0, 14.0])
        #expect(rt.state.commits.isEmpty)
        rt.pointerUp(at: Vec2(p.x + 16, p.y), at: 0.03)
        rt.frame(at: 0.03)
        #expect(rt.state.commits == [14.0])
    }

    @Test("a click inside the dead zone on a whole-field scrub focuses the editor without scrubbing")
    func clickFocuses() throws {
        let rt = Runtime(state: S(nf: NumberFieldState(5.0)), viewport: Vec2(320, 120), systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return col().p(20).child(
                NumberField<S>(key: "w-field", s.nf, \.nf)
                    .label("Width")
                    .scrub()
                    .onScrub { s, v, phase, _ in s.events.append("\(v):\(phase)") }
                    .build(k, cx: cx)
            )
        }
        rt.frame(at: 0)
        let cover = try #require(Self.rect(rt, suffix: "/@scrub"))
        let p = Vec2(cover[0] + cover[2] * 0.5, cover[1] + cover[3] * 0.5)
        rt.pointerDown(at: p, at: 0)
        rt.pointerMove(to: Vec2(p.x + 1, p.y), at: 0.01)
        rt.pointerUp(at: Vec2(p.x + 1, p.y), at: 0.02)
        rt.frame(at: 0.02)
        #expect(rt.state.events.isEmpty)
        #expect(rt.state.nf.value == 5.0)
        #expect(rt.elements().first { $0.focused }?.key == "w-field-input")
        // Once focused the scrub cover is gone so the digits take text selection.
        rt.frame(at: 0.1)
        #expect(Self.rect(rt, suffix: "/@scrub") == nil)
    }

    @Test("disabled and read-only fields never mount scrub targets")
    func disabledAndReadOnly() {
        let rt = Runtime(state: S(nf: NumberFieldState(1.0)), viewport: Vec2(320, 160), systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return col().p(20).gap(8)
                .child(NumberField<S>(key: "d", s.nf, \.nf).scrub().disabled().build(k, cx: cx))
                .child(NumberField<S>(key: "r", s.nf, \.nf).scrub().readOnly().build(k, cx: cx))
        }
        rt.frame(at: 0)
        #expect(Self.rect(rt, suffix: "/@scrub") == nil)
    }
}
