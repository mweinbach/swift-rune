import Foundation
import Rune
import RuneKit
import Testing

@MainActor
struct ColorPickerInputTests {
    private struct Model {
        var color = Hsv.fromSRGB8(51, 102, 255)
        var inputs = ColorInputState(Hsv.fromSRGB8(51, 102, 255))
        var hex = TextEdit("#3366ff")
        var changes: [Hsv] = [], commits: [Hsv] = [], cancels: [Hsv] = []
    }

    @MainActor
    private final class Driver {
        let rt: Runtime<Model>
        var now = 0.0

        init(standalone: Bool = false, previews: Bool = true, custom: Bool = false) {
            let kit = Kit.neutral(dark: true)
            rt = Runtime(state: Model(), viewport: Vec2(400, 420)) { model, cx in
                var picker = ColorPicker<Model>(model.color).key("picker").size(320, 150).label("Accent")
                    .swatches([Hsv.fromSRGB8(255, 0, 0), Hsv.fromSRGB8(0, 255, 0)])
                    .onCommit { s, value, _ in
                        s.color = value
                        s.commits.append(value)
                    }
                    .onCancel { s, value in
                        s.color = value
                        s.cancels.append(value)
                    }
                if previews {
                    picker = picker.onChange { s, value, _ in
                        s.color = value
                        s.changes.append(value)
                    }
                }
                if custom {
                    picker = picker.labels {
                        switch $0 {
                        case .hue: return "Teinte"
                        case .hex: return "Hexadécimal"
                        case .switchFormat(.rgb): return "Format RVB"
                        case .format(.rgb): return "RVB"
                        case .swatches: return "Suggestions"
                        case .red: return "Rouge"
                        case .greenShort: return "V"
                        case .blue: return "   "
                        case .eyedropper: return "Pipette"
                        default: return nil
                        }
                    }.footer(text("Preview").key("first")).footer(text("Apply").key("second"))
                        .eyedropper(active: false) { _ in }
                }
                if standalone { picker = picker.hexField(model.hex, \.hex) }
                else { picker = picker.inputs(model.inputs, \.inputs) }
                return col().p(20).child(picker.build(kit, cx: cx))
            }
            frame()
        }

        func frame() {
            now += 1 / 60
            _ = rt.frame(at: now)
        }
        func point(_ key: String, x: Float = 0.5, y: Float = 0.5) throws -> Vec2 {
            let r = try #require(rt.elements().first { $0.key == key && !$0.exiting }).rect
            return Vec2(r[0] + r[2] * x, r[1] + r[3] * y)
        }
        func click(_ key: String) throws {
            let p = try point(key)
            rt.pointerMove(to: p, at: now)
            rt.pointerDown(at: p, at: now)
            rt.pointerUp(at: p, at: now)
            frame()
        }
        func key(_ key: Key) {
            _ = rt.keyDown(KeyEvent(key: key), at: now)
            frame()
        }
        func blur() {
            rt.update(at: now) { _, tx in tx.blur() }
            frame()
        }
        func update(_ modify: (inout Model) -> Void) {
            rt.update(at: now) { model, _ in modify(&model) }
            frame()
        }
        func element(_ key: String) -> ElementInfo? {
            rt.elements().first { $0.key == key && !$0.exiting }
        }
        func childLabel(_ parent: String) -> String? {
            guard let prefix = element(parent)?.path else { return nil }
            return rt.elements().first { $0.path.hasPrefix(prefix + "/") && $0.key == "input" }?.label
        }
    }

    @Test func initializesAndSynchronizesBothRepresentations() {
        var fields = ColorInputState(Hsv.fromSRGB8(51, 102, 255)).withFormat(.rgb)
        #expect(fields.format == .rgb)
        #expect(fields.hex.text == "#3366ff")
        #expect(fields.rgb.map(\.text) == ["51", "102", "255"])
        ColorPicker<Int>.syncInputs(&fields, Hsv.fromSRGB8(18, 52, 86))
        #expect(fields.format == .rgb)
        #expect(fields.hex.text == "#123456")
        #expect(fields.rgb.map(\.text) == ["18", "52", "86"])
        var rgb = Array(repeating: NumberFieldState(0), count: 3)
        ColorPicker<Int>.syncRGB(&rgb, Hsv.fromSRGB8(200, 100, 50))
        #expect(rgb.map(\.asInt64) == [200, 100, 50])
        #expect(rgb.map(\.text) == ["200", "100", "50"])
        fields.setFormat(.hex)
        #expect(fields.format == .hex)
        fields.toggleFormat()
        #expect(fields.format == .rgb)
    }

    @Test func dragPreviewsCommitOnceAndCancelOnLostPointer() throws {
        let d = Driver()
        for key in ["square", "hue"] {
            d.rt.pointerDown(at: try d.point(key, x: 0.2, y: 0.6), at: d.now)
            d.rt.pointerMove(to: try d.point(key, x: 0.3, y: 0.7), at: d.now)
            d.frame()
            #expect(d.rt.state.changes.count >= 2)
            #expect(d.rt.state.color.hex() != "#3366ff")
            #expect(d.rt.state.inputs.hex.text == d.rt.state.color.hex())
            #expect(d.rt.state.commits.isEmpty)
            d.rt.cancelPointer(at: d.now)
            d.frame()
            #expect(d.rt.state.color.hex() == "#3366ff")
            #expect(d.rt.state.inputs.hex.text == "#3366ff")
        }
        #expect(d.rt.state.cancels.count == 2)
        #expect(d.rt.state.commits.isEmpty)
        d.rt.pointerDown(at: try d.point("square", x: 0.1, y: 0.95), at: d.now)
        d.frame()
        d.rt.pointerMove(to: try d.point("square"), at: d.now)
        d.rt.pointerUp(at: try d.point("square"), at: d.now)
        d.frame()
        #expect(d.rt.state.commits == [d.rt.state.color])
        #expect(abs(d.rt.state.color.s - 0.5) < 0.01)
        #expect(abs(d.rt.state.color.v - 0.5) < 0.01)
    }

    @Test func accessibilityCommitAndCancelDoNotRequirePreviewCallback() throws {
        let d = Driver(previews: false)
        d.rt.pointerDown(at: try d.point("square", x: 0.2, y: 0.2), at: d.now)
        d.frame()
        #expect(d.rt.state.color.hex() == "#3366ff")
        #expect(d.rt.state.commits.isEmpty)
        d.key(.escape)
        #expect(d.rt.state.cancels.count == 1)
        try d.click("swatch0")
        #expect(d.rt.state.color.hex() == "#ff0000")
        #expect(d.rt.state.commits.count == 1)
        #expect(d.rt.accessibilityAction("square", .increment, at: d.now))
        d.frame()
        #expect(d.rt.accessibilityAction("square", .setValue, value: .number(50), at: d.now))
        d.frame()
        #expect(d.rt.accessibilityAction("hue", .decrement, at: d.now))
        d.frame()
        #expect(d.rt.accessibilityAction("hue", .setValue, value: .number(90), at: d.now))
        d.frame()
        #expect(d.rt.state.commits.count == 5)
        #expect(d.rt.state.color.h == 90 && d.rt.state.color.s == 0.5)
        #expect(d.rt.state.changes.isEmpty)
    }

    @Test func standaloneHexRevertsInvalidDraftAndCommitsShorthandOnBlur() throws {
        let d = Driver(standalone: true)
        try d.click("input")
        d.update { $0.hex.replaceText("#gg") }
        d.key(.enter)
        #expect(d.rt.state.hex.text == "#3366ff")
        #expect(d.rt.state.changes.isEmpty && d.rt.state.commits.isEmpty)
        d.update { $0.hex.replaceText("#0f") }
        d.key(.text("0"))
        #expect(d.rt.state.color.hex() == "#00ff00")
        #expect(d.rt.state.hex.text == "#0f0")
        d.blur()
        #expect(d.rt.state.hex.text == "#00ff00")
        #expect(d.rt.state.commits.count == 1)
    }

    @Test func switchesFormatsAndPreservesDraftUntilCommit() throws {
        let d = Driver()
        #expect(d.element("format")?.role == .button)
        #expect(d.element("format")?.label == "Switch to RGB")
        #expect(d.element("format-text")?.text == "Hex")
        #expect(d.element("footer") == nil)
        try d.click("input")
        d.update { $0.inputs.hex.replaceText("#00ff0") }
        d.key(.text("0"))
        #expect(d.rt.state.color.hex() == "#00ff00")
        #expect(d.rt.state.inputs.rgb.map(\.text) == ["0", "255", "0"])
        #expect(d.rt.state.commits.isEmpty)
        d.blur()
        #expect(d.rt.state.commits.map { $0.hex() } == ["#00ff00"])
        try d.click("input")
        d.blur()
        #expect(d.rt.state.commits.count == 1)
        try d.click("input")
        d.update { $0.inputs.hex.replaceText("#12") }
        d.key(.text("3"))
        d.key(.enter)
        #expect(d.rt.state.inputs.hex.text == "#112233")
        #expect(d.rt.state.commits.count == 2)
        d.blur()
        #expect(d.rt.state.commits.count == 2)
        try d.click("format")
        #expect(d.rt.state.inputs.format == .rgb)
        #expect(d.element("format")?.label == "Switch to Hex")
        #expect(d.element("format-text")?.text == "RGB")
        #expect(d.element("rgb-r-label")?.text == "R")
        #expect(d.element("rgb-g-label")?.text == "G")
        #expect(d.element("rgb-b-label")?.text == "B")
        #expect(d.childLabel("rgb-r-field") == "Red")
        try d.click("rgb-r-field")
        d.key(.arrowUp)
        #expect(d.rt.state.color.toSRGB8() == (18, 34, 51))
        #expect(d.rt.state.inputs.hex.text == "#122233")
        #expect(d.rt.state.commits.count == 3)
        d.update { $0.inputs.rgb[0].edit.replaceText("99") }
        d.key(.text("9"))
        #expect(d.rt.state.inputs.rgb[0].isInvalid)
        #expect(d.rt.state.commits.count == 3)
        d.key(.enter)
        #expect(d.rt.state.color.toSRGB8() == (255, 34, 51))
        #expect(d.rt.state.inputs.rgb[0].text == "255")
        #expect(d.rt.state.inputs.hex.text == "#ff2233")
        #expect(d.rt.state.commits.count == 4)
        try d.click("swatch1")
        #expect(d.rt.state.inputs.rgb.map(\.text) == ["0", "255", "0"])
        #expect(d.rt.state.inputs.hex.text == "#00ff00")
        try d.click("format")
        #expect(d.rt.state.inputs.format == .hex)
        #expect(d.rt.state.inputs.hex.text == "#00ff00")
    }

    @Test func customLabelsAndFooterFollowTheFormat() throws {
        let d = Driver(custom: true)
        #expect(d.element("hue")?.label == "Teinte")
        #expect(d.element("input")?.label == "Hexadécimal")
        #expect(d.element("swatches")?.label == "Suggestions")
        #expect(d.element("format")?.label == "Format RVB")
        #expect(d.element("eyedropper")?.label == "Pipette")
        #expect(d.element("footer") != nil)
        #expect(d.element("first")?.text == "Preview")
        #expect(d.element("second")?.text == "Apply")
        try d.click("format")
        #expect(d.element("format-text")?.text == "RVB")
        #expect(d.element("rgb-g-label")?.text == "V")
        #expect(d.childLabel("rgb-r-field") == "Rouge")
        #expect(d.childLabel("rgb-b-field") == "Blue")
    }
}
