import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite
struct RangeSliderTests {
    private struct Model {
        var low: Float = 10
        var high: Float = 90
        var step: Float = 0
        var gap: Float = 0
        var width: Float = 180
        var size: ControlSize = .regular
        var fills = false
        var rtl = false
        var disabled = false
        var explicitCancel = false
        var events: [(RangeHandle, Float, Bool)] = []
        var cancelled = 0
    }

    private func mount(_ state: Model = .init()) -> Runtime<Model> {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: state, viewport: Vec2(360, 140)) { s, _ in
            var slider = RangeSlider<Model>("clip", low: s.low, high: s.high)
                .range(0...100).step(s.step).minGap(s.gap)
                .width(s.width).fill(s.fills).controlSize(s.size)
                .label("Clip").lowLabel("Start").highLabel("End")
                .lowValueText("Start time").highValueText("End time")
                .disabled(s.disabled)
                .onChange { state, handle, value, done in
                    state.events.append((handle, value, done))
                    if handle == .low { state.low = value } else { state.high = value }
                }
            if s.explicitCancel { slider = slider.onCancel { $0.cancelled += 1 } }
            return col().dir(s.rtl ? .rtl : .ltr).p(20).child(slider.build(kit))
        }
        _ = rt.frame(at: 0)
        rt.settleAll()
        _ = rt.frame(at: 0.02)
        return rt
    }

    private func rect<S>(_ rt: Runtime<S>, _ key: String) throws -> [Float] {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing \(key)").rect
    }

    private func nodes(_ node: AccessibilityNode) -> [AccessibilityNode] {
        [node] + node.children.flatMap(nodes)
    }

    @Test func normalizationSteppingAndNumericBounds() {
        #expect(normalizeRange(.nan, 10) == 0...1)
        #expect(normalizeRange(1, .infinity) == 0...1)
        #expect(normalizeRange(5, 2) == 5...5)
        let single = SliderSpec(value: 150, range: 0...100, step: 5, keyboardStep: 0.4, knob: 16, knobless: true)
        #expect(single.value == 100 && single.knob == 0)
        #expect(single.snap(12.4) == 10 && single.snap(12.6) == 15)
        #expect(abs(single.stepBy(10, delta: 1) - 10.4) < 1e-5)
        #expect(single.valueFromA11y(20, target: .nan) == 20)
        #expect(single.valueFromA11y(20, target: 33) == 35)
        let wide = Float.greatestFiniteMagnitude
        let extreme = SliderSpec(value: 0, range: -wide...wide)
        #expect(extreme.frac(0) == 0.5 && extreme.valueFromFrac(0.5) == 0)
        #expect(extreme.stepBy(0, delta: 1).isFinite)
        let flat = SliderSpec(value: 5, range: 5...5, knob: -4)
        #expect(flat.frac(5) == 0 && flat.stepBy(5, delta: 1) == 5 && flat.knob == 0)
        let pair = RangeSliderSpec(low: 85, high: 20, range: 0...100, step: 10, minGap: 17)
        #expect(pair.low == 83 && pair.high == 100)
        #expect(pair.limitFor(.low, low: 20, high: 84, toMax: true) == 60)
        #expect(pair.limitFor(.high, low: 6, high: 84, toMax: false) == 30)
        #expect(pair.valueFromA11y(.low, low: 20, high: 90, target: .nan) == 20)
        #expect(pair.valueFromA11y(.high, low: 20, high: 90, target: 10) == 40)
        let bounds = RangeSliderSpec(low: .nan, high: .nan, range: 1...10, minGap: 20)
        #expect(bounds.low == 1 && bounds.high == 10 && bounds.gap == 9)
    }

    @Test func midpointAndFillFollowBothKnobsAtEverySize() throws {
        let cases: [(ControlSize, Float, Float, Float)] = [
            (.mini, 16, 12, 3), (.small, 20, 14, 4), (.regular, 24, 18, 4),
            (.large, 28, 20, 5), (.extraLarge, 36, 24, 6),
        ]
        for (size, height, diameter, bar) in cases {
            for (low, high) in [(Float(0), Float(0)), (25, 75), (100, 100), (20, 40), (0, 100)] {
                let rt = mount(Model(low: low, high: high, width: 240, size: size))
                let r = try rect(rt, "clip"), track = try rect(rt, "track"), fill = try rect(rt, "fill")
                let l = try rect(rt, "low-knob"), h = try rect(rt, "high-knob")
                let left = try rect(rt, "clip-low"), right = try rect(rt, "clip-high")
                #expect(r[2] == 240 && r[3] == height)
                #expect(track[2] == r[2] && track[3] == bar)
                #expect(l[2] == diameter && h[2] == diameter)
                #expect(abs(l[0] - r[0] - (r[2] - diameter) * low / 100) < 0.1)
                #expect(abs(h[0] - r[0] - (r[2] - diameter) * high / 100) < 0.1)
                #expect(abs(fill[0] - (l[0] + diameter / 2)) < 0.1)
                #expect(abs(fill[0] + fill[2] - (h[0] + diameter / 2)) < 0.1)
                #expect(abs(left[0] + left[2] - right[0]) < 0.1)
                #expect(abs(right[0] - (l[0] + h[0] + diameter) / 2) < 0.1)
                #expect(abs(right[0] + right[2] - r[0] - r[2]) < 0.1)
            }
        }
    }

    @Test func splitResizeGrabOffsetAndRollback() throws {
        for rtl in [false, true] {
            let rt = mount(Model(gap: 10, fills: true, rtl: rtl))
            var rail = try rect(rt, "clip")
            #expect(rail[2] == 320)
            func point(_ percent: Float, offset: Float = 0) -> Vec2 {
                let frac = (rtl ? 100 - percent : percent) / 100
                return Vec2(rail[0] + 9 + frac * (rail[2] - 18) + offset, rail[1] + 12)
            }
            rt.pointerDown(at: point(54), at: 0.1)
            _ = rt.frame(at: 0.11)
            #expect(abs(rt.state.high - 54) < 0.6 && rt.state.low == 10)
            #expect(rt.state.events.last?.0 == .high && rt.state.events.last?.2 == false)
            rt.pointerMove(to: point(58), at: 0.12)
            _ = rt.frame(at: 0.13)
            #expect(abs(rt.state.high - 58) < 0.6)
            rt.pointerMove(to: point(0), at: 0.14)
            _ = rt.frame(at: 0.15)
            #expect(rt.state.high == 20)
            _ = rt.keyDown(KeyEvent(key: .escape), at: 0.16)
            _ = rt.frame(at: 0.17)
            #expect(rt.state.high == 90 && rt.state.events.last?.2 == true)
            rt.pointerUp(at: point(0), at: 0.18)
            rt.setViewport(Vec2(480, 140))
            _ = rt.frame(at: 0.2)
            rt.settleAll()
            _ = rt.frame(at: 0.24)
            rail = try rect(rt, "clip")
            #expect(rail[2] == 440)
            let n = rt.state.events.count
            rt.pointerDown(at: point(10, offset: 5), at: 0.26)
            _ = rt.frame(at: 0.27)
            #expect(rt.state.events.count == n)
            rt.pointerMove(to: point(35, offset: 5), at: 0.28)
            _ = rt.frame(at: 0.29)
            rt.pointerUp(at: point(35, offset: 5), at: 0.3)
            #expect(abs(rt.state.low - 35) < 0.6 && rt.state.events.last?.2 == true)
        }
    }

    @Test func keyboardAccessibilityAndDisabledState() throws {
        let rt = mount(Model(low: 25, high: 75, step: 5, gap: 12))
        let tree = nodes(rt.accessibilitySnapshot())
        let lo = try #require(tree.first { $0.id == "clip-low" })
        let hi = try #require(tree.first { $0.id == "clip-high" })
        #expect(lo.label == "Start" && lo.role == .slider && lo.value == "Start time")
        #expect(hi.label == "End" && hi.role == .slider && hi.value == "End time")
        #expect(lo.range?.max == 63 && hi.range?.min == 37)
        #expect(rt.accessibilityAction("clip-low", .increment, at: 0.05))
        #expect(rt.accessibilityAction("clip-low", .increment, at: 0.06))
        #expect(rt.state.low == 35)
        #expect(rt.accessibilityAction("clip-high", .setValue, value: .number(40), at: 0.07))
        #expect(rt.state.high == 50)
        rt.update { _, tx in tx.focus("clip-low") }
        _ = rt.frame(at: 0.1)
        _ = rt.keyDown(KeyEvent(key: .home), at: 0.12)
        #expect(rt.state.low == 0)
        _ = rt.keyDown(KeyEvent(key: .end), at: 0.14)
        #expect(rt.state.low == 35)
        #expect(rt.state.events.allSatisfy { $0.2 })
        let disabled = mount(Model(disabled: true))
        #expect(!disabled.accessibilityAction("clip-high", .decrement, at: 0.1))
        #expect(!disabled.accessibilityAction("clip-low", .setValue, value: .number(30), at: 0.2))
        #expect(disabled.state.events.isEmpty)
    }

    @Test func touchCancellationCanReplaceCommit() throws {
        let rt = mount(Model(explicitCancel: true))
        let r = try rect(rt, "clip")
        let start = Vec2(r[0] + 40, r[1] + 12)
        let end = Vec2(start.x + 45, start.y)
        rt.touchDown(id: 2, at: start, time: 0.1)
        rt.touchMove(id: 2, at: end, time: 0.2)
        _ = rt.frame(at: 0.21)
        let count = rt.state.events.count
        #expect(count > 0)
        rt.touchCancel(id: 2, at: end, time: 0.3)
        _ = rt.frame(at: 0.31)
        #expect(rt.state.cancelled == 1 && rt.state.events.count == count)
        #expect(rt.state.events.allSatisfy { $0.0 == .low && !$0.2 })
    }
}
