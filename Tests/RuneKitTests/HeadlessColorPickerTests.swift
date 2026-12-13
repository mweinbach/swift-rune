import Foundation
import Rune
import RuneKit
import Testing

@MainActor
struct HeadlessColorPickerTests {
    @Test func roundTripsSRGBAndAlpha() throws {
        let channels = stride(from: UInt8(0), through: 255, by: 17)
        for r in channels {
            for g in channels {
                for b in channels {
                    let code = String(format: "#%02x%02x%02x", r, g, b)
                    let hsv = Hsv.fromSRGB8(r, g, b)
                    let hsva = Hsva.fromSRGBA8(r, g, b, 0x80)
                    #expect(hsv.toSRGB8() == (r, g, b))
                    #expect(hsva.toSRGBA8() == (r, g, b, 0x80))
                    #expect(Hsv.fromHex(code)?.hex() == code)
                    #expect(Hsv.fromColor(hsv.toColor()).hex() == code)
                    #expect(Hsva.fromHex(code + "80")?.hex() == code + "80")
                    #expect(Hsva.fromColor(hsva.toColor()).hex() == code + "80")
                }
            }
        }
        #expect(Hsv.fromHex("#3366ff80") == nil)
        #expect(Hsv.fromHex("#f80c") == nil)
        #expect(Hsva.fromHex(" #F80 ")?.hex() == "#ff8800ff")
        #expect(Hsva.fromHex("#f80c")?.hex() == "#ff8800cc")
        #expect(Hsva.fromHex("3366FF40")?.hex() == "#3366ff40")
        #expect(Hsva.fromHex("#3366ff40")?.hexRGB() == "#3366ff")
        #expect(Hsva.fromHex("#12345") == nil)
        #expect(Hsva.fromHex("#f8-z") == nil)
        #expect(Hsva().a == 1)
        #expect(Hsv(.nan, .nan, 2) == Hsv(0, 0, 1))
        let teal = Hsva(180, 0.6, 0.7, 0.4)
        let gray = try #require(Hsva.fromHex("#80808080")?.keepHue(from: teal))
        #expect(gray.h == 180)
        #expect(abs(gray.a - 128.0 / 255) < 1e-4)
        #expect(Hsv.fromHex("#000")?.keepHue(from: teal.hsv()) == Hsv(180, 0.6, 0))
    }

    @Test func labelsPackingDraftAndKeyboard() {
        for s: Float in [0, 0.25, 0.5, 0.73, 1] {
            for v: Float in [0, 0.1, 0.5, 0.89, 1] {
                let (us, uv) = unpackSV(packSV(s, v))
                #expect(abs(us - s) <= 1 / 4095.0 + 1e-6)
                #expect(abs(uv - v) <= 1 / 4095.0 + 1e-6)
            }
        }
        let names: ColorLabelsFn = { $0 == .hue ? "Teinte" : "   " }
        #expect(resolveLabel(names, .hue) == "Teinte")
        #expect(resolveLabel(names, .alpha) == "Alpha")
        #expect(defaultLabel(.alphaValue(alpha: 75)) == "75%")
        var draft = HexDraft()
        #expect(Array(stepHex(&draft, .commitAsked(force: false))).isEmpty)
        #expect(Array(stepHex(&draft, .commitAsked(force: true))) == [.commit])
        stepHex(&draft, .edited)
        #expect(draft == .editing)
        #expect(Array(stepHex(&draft, .commitAsked(force: false))) == [.commit])
        stepHex(&draft, .settled)
        #expect(draft == .synced)
        var edit = TextEdit("#f80")
        syncHex(&edit, Hsv.fromSRGB8(255, 136, 0))
        #expect(edit.text == "#f80")
        syncHex(&edit, Hsv.fromSRGB8(0, 255, 0))
        #expect(edit.text == "#00ff00")
        let base = Hsv(200, 0.5, 0.5)
        func key(_ key: Key, shift: Bool = false) -> KeyEvent { KeyEvent(key: key, mods: Mods(shift: shift)) }
        #expect(abs((stepPlaneKey(key(.arrowRight), base)?.s ?? 0) - 0.51) < 1e-6)
        #expect(abs((stepPlaneKey(key(.arrowLeft, shift: true), base)?.s ?? 0) - 0.4) < 1e-6)
        #expect(abs((stepPlaneKey(key(.arrowUp), base)?.v ?? 0) - 0.51) < 1e-6)
        #expect(abs((stepPlaneKey(key(.pageDown), base)?.v ?? 0) - 0.4) < 1e-6)
        #expect(stepPlaneKey(KeyEvent(key: .arrowRight, mods: Mods(ctrl: true)), base) == nil)
        #expect(abs((stepAlphaKey(key(.arrowRight), 0.5) ?? 0) - 0.51) < 1e-6)
        #expect(abs((stepAlphaKey(key(.arrowDown, shift: true), 0.5) ?? 0) - 0.4) < 1e-6)
        #expect(stepAlphaKey(key(.home), 0.5) == 0)
        #expect(stepAlphaKey(key(.end), 0.5) == 1)
    }

    @Test func runtimePreservesDragStartAndRoutesCommits() throws {
        struct Model {
            var hsv = Hsv.fromSRGB8(51, 102, 255)
            var alpha: Float = 0.5
            var disabled = false
            var commits: [Hsv] = [], cancels: [Hsv] = []
            var alphaCommits: [Float] = [], alphaCancels: [Float] = []
        }
        let rt = Runtime(state: Model(), viewport: Vec2(240, 240)) { state, _ in
            let picker = Headless.ColorPicker<Model>.withAlpha(state.hsv.withAlpha(state.alpha))
                .disabled(state.disabled)
                .onChange { s, hsv, _ in s.hsv = hsv }
                .onCommit { s, hsv, _ in s.commits.append(hsv) }
                .onCancel { s, hsv, _ in s.cancels.append(hsv) }
                .onAlphaChange { s, alpha, _ in s.alpha = alpha }
                .onAlphaCommit { s, alpha, _ in s.alphaCommits.append(alpha) }
                .onAlphaCancel { s, alpha, _ in s.alphaCancels.append(alpha) }
            let swatches = [Hsv.fromSRGB8(255, 0, 0), Hsv.fromSRGB8(128, 128, 128)]
            var row = picker.wireSwatchGroup(Rune.row().key("swatches").size(200, 24).gap(4))
            for (index, swatch) in swatches.enumerated() {
                row = row.child(picker.wireSwatch(el().key("sw\(index)").size(20, 20), swatch,
                                                index: index, count: swatches.count))
            }
            return picker.wireGroup(col().key("picker").size(200, 200).gap(8)
                .child(picker.wirePlane(el().key("plane").size(200, 100)))
                .child(picker.wireHue(el().key("hue").size(200, 16)))
                .child(picker.wireAlpha(el().key("alpha").size(200, 16)))
                .child(row), label: "Accent")
        }
        var now = 0.0
        func frame() { now += 1.0 / 60; _ = rt.frame(at: now) }
        func point(_ key: String, x: Float = 0.5, y: Float = 0.5) throws -> Vec2 {
            let r = try #require(rt.elements().first { $0.key == key && !$0.exiting }).rect
            return Vec2(r[0] + r[2] * x, r[1] + r[3] * y)
        }
        func key(_ key: Key, shift: Bool = false) {
            _ = rt.keyDown(KeyEvent(key: key, mods: Mods(shift: shift)), at: now)
            frame()
        }
        func roles() throws -> [String: [String: Any]] {
            var nodes: [String: [String: Any]] = [:]
            func visit(_ node: Any) {
                guard let info = node as? [String: Any] else { return }
                if let key = info["key"] as? String { nodes[key] = info }
                (info["children"] as? [Any])?.forEach(visit)
            }
            visit(try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON(pretty: false).utf8)))
            return nodes
        }
        frame()
        let tree = try roles()
        #expect(tree["picker"]?["role"] as? String == "group")
        for key in ["plane", "hue", "alpha"] {
            #expect(tree[key]?["role"] as? String == "slider")
        }
        #expect(tree["alpha"]?["name"] as? String == "Alpha")
        #expect(tree["alpha"]?["value"] as? String == "50%")
        #expect(tree["swatches"]?["role"] as? String == "radiogroup")
        #expect(tree["sw0"]?["role"] as? String == "radio")
        rt.pointerDown(at: try point("plane", x: 0.2, y: 0.6), at: now)
        rt.pointerMove(to: try point("plane", x: 0.3, y: 0.7), at: now)
        key(.escape)
        #expect(rt.state.hsv.hex() == "#3366ff")
        #expect(rt.state.cancels.count == 1 && rt.state.commits.isEmpty)
        rt.pointerDown(at: try point("hue", x: 0.1), at: now)
        rt.pointerMove(to: try point("hue"), at: now)
        rt.pointerUp(at: try point("hue"), at: now)
        frame()
        #expect(abs(rt.state.hsv.h - 180) < 1)
        #expect(rt.state.commits.count == 1)
        rt.pointerDown(at: try point("alpha", x: 0.2), at: now)
        rt.pointerMove(to: try point("alpha", x: 0.9), at: now)
        key(.escape)
        #expect(rt.state.alpha == 0.5)
        #expect(rt.state.alphaCancels == [0.5] && rt.state.alphaCommits.isEmpty)
        #expect(rt.accessibilityAction("alpha", .focus, at: now))
        key(.arrowRight)
        #expect(abs(rt.state.alpha - 0.51) < 1e-4)
        key(.arrowRight, shift: true)
        #expect(abs(rt.state.alpha - 0.61) < 1e-4)
        key(.end)
        #expect(rt.state.alpha == 1)
        #expect(rt.accessibilityAction("alpha", .setValue, value: .number(25), at: now))
        frame()
        #expect(rt.state.alpha == 0.25)
        #expect(rt.state.alphaCommits.count == 4)
        rt.pointerDown(at: try point("sw1"), at: now)
        rt.pointerUp(at: try point("sw1"), at: now)
        frame()
        #expect(rt.state.hsv.hex() == "#808080" && abs(rt.state.hsv.h - 180) < 1)
        let before = rt.state.commits.count
        rt.update(at: now) { state, _ in state.disabled = true }
        frame()
        let disabled = try roles()
        for key in ["plane", "alpha"] {
            #expect((disabled[key]?["states"] as? [String])?.contains("disabled") == true)
        }
        rt.pointerDown(at: try point("sw0"), at: now)
        rt.pointerUp(at: try point("sw0"), at: now)
        frame()
        #expect(rt.state.commits.count == before)
    }
}
