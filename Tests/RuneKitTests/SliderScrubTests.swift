import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite
struct SliderScrubTests {
    private struct Model {
        var value: Float = 50
        var mixed = true
        var knobless = false
        var customCancel = false
        var step: Float = 5
        var keyStep: Float = 0
        var events: [(Float, Bool)] = []
        var cancels = 0
    }

    private func mount(_ model: Model) -> Runtime<Model> {
        let rt = Runtime(state: model, viewport: Vec2(260, 100)) { state, _ in
            var slider = Slider<Model>("volume", value: state.value)
                .range(0...100).label("Volume").hideLabel().fill().step(state.step)
                .keyboardStep(state.keyStep).knobless(state.knobless).mixed(state.mixed)
                .valueText(state.mixed ? "Mixed" : "\(state.value)%")
                .onChange { state, value, done in
                    state.value = value
                    state.mixed = false
                    state.events.append((value, done))
                }
            if state.customCancel {
                slider = slider.onCancel { state in
                    state.cancels += 1
                    state.mixed = true
                }
            }
            return col().p(20).child(slider.build(.neutral(dark: false)))
        }
        _ = rt.frame(at: 0)
        rt.settleAll()
        _ = rt.frame(at: 0.02)
        return rt
    }

    private func slider(in packet: [String: Any]) -> [String: Any]? {
        if packet["key"] as? String == "volume" { return packet }
        for node in packet["children"] as? [[String: Any]] ?? [] {
            if let match = slider(in: node) { return match }
        }
        return nil
    }

    @Test func mixedRangeKeepsSpokenDescriptionAndActionHandlers() throws {
        let rt = mount(Model())
        #expect(!rt.elements().contains { $0.key == "knob" || $0.key == "fill" })
        let tree = try #require(JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON().utf8)) as? [String: Any])
        let node = try #require(slider(in: tree))
        let range = try #require(node["range"] as? [Any])
        #expect(range.count == 4 && range[0] is NSNull)
        #expect(Array(range.dropFirst()) as? [Double] == [0, 100, 5])
        #expect(node["value"] as? String == "Mixed")
        let web = WebAccessibilityProjection()
        web.enablePatches()
        let snapshot = try #require(web.update(rt))
        let packet = try #require(JSONSerialization.jsonObject(with: snapshot) as? [String: Any])
        let webNode = try #require(slider(in: packet["root"] as? [String: Any] ?? [:]))
        #expect(webNode["range"] == nil && webNode["value"] as? String == "Mixed")
        #expect(rt.accessibilityAction("volume", .increment, at: 0.1))
        #expect(rt.state.value == 55 && !rt.state.mixed)
        _ = rt.frame(at: 0.12)
        let update = try #require(web.update(rt))
        #expect(String(decoding: update, as: UTF8.self).contains("\"range\""))
        let other = mount(Model())
        #expect(other.accessibilityAction("volume", .setValue, value: .number(73), at: 0.1))
        #expect(other.state.value == 75 && other.state.events.last?.1 == true)
    }

    @Test func dragFromMixedKeepsZeroOffsetAcrossRebuildsAndCancelNeverCommitsNaN() throws {
        for custom in [false, true] {
            let rt = mount(Model(customCancel: custom, step: 0))
            let r = try #require(rt.elements().first { $0.key == "volume" }).rect
            func point(_ value: Float) -> Vec2 { Vec2(r[0] + 9 + (r[2] - 18) * value / 100, r[1] + 12) }
            rt.pointerDown(at: point(52), at: 0.1)
            _ = rt.frame(at: 0.12)
            #expect(abs(rt.state.value - 52) < 0.01 && !rt.state.mixed)
            rt.pointerMove(to: point(80), at: 0.2)
            _ = rt.frame(at: 0.22)
            #expect(abs(rt.state.value - 80) < 0.01)
            let count = rt.state.events.count
            _ = rt.keyDown(KeyEvent(key: .escape), at: 0.3)
            _ = rt.frame(at: 0.32)
            #expect(rt.state.events.count == count)
            #expect(rt.state.events.allSatisfy { $0.0.isFinite && !$0.1 })
            #expect(rt.state.cancels == (custom ? 1 : 0))
            #expect(rt.state.mixed == custom)
        }
    }

    @Test func scrubTrackAndKeyboardUseIndependentSteps() throws {
        let rt = mount(Model(value: 25, mixed: false, knobless: true, step: 5, keyStep: 2))
        #expect(!rt.elements().contains { $0.key == "knob" })
        let r = try #require(rt.elements().first { $0.key == "volume" }).rect
        let fill = try #require(rt.elements().first { $0.key == "fill" }).rect
        #expect(r[2] == 220 && fill[2] == 55)
        let point = Vec2(r[0] + r[2] * 0.88, r[1] + 12)
        rt.pointerDown(at: point, at: 0.1)
        _ = rt.frame(at: 0.12)
        #expect(rt.state.value == 90 && rt.state.events.last?.1 == false)
        rt.pointerUp(at: point, at: 0.2)
        #expect(rt.state.events.last?.1 == true)
        rt.update { _, tx in tx.focus("volume") }
        _ = rt.frame(at: 0.25)
        _ = rt.keyDown(KeyEvent(key: .arrowLeft), at: 0.3)
        #expect(rt.state.value == 88)
        #expect(rt.accessibilityAction("volume", .decrement, at: 0.31))
        #expect(rt.state.value == 86)
        #expect(rt.accessibilityAction("volume", .setValue, value: .number(87), at: 0.32))
        #expect(rt.state.value == 85)
    }
}
