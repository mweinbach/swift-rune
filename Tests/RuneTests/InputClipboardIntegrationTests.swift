import Testing
import RuneMotion
@testable import Rune

@Suite("Editor and window paste order")
@MainActor
struct InputClipboardIntegrationTests {
    struct State {
        var field = TextEdit("")
        var pasted = ""
        var interceptInput = false
        var interceptApp = false
        var inputKeys: [KeyEvent] = []
        var appKeys: [KeyEvent] = []
    }

    @Test(arguments: [KeyPlatform.linux, .windows, .mac])
    func shiftInsertRespectsPlatformAndKeyHandlers(_ platform: KeyPlatform) {
        let board = Clipboard(kind: .memory)
        board.setText("😀")
        let rt = Runtime(state: State(), viewport: Vec2(240, 120), onKey: { state, event, _ in
            state.appKeys.append(event)
            return state.interceptApp
        }) { _, _ in
            col().size(240, 120).onPaste { state, value, _ in state.pasted = value }
                .child(textInput(key: "field", \State.field).size(200, 32)
                    .onInputKey { state, event, _ in
                        state.inputKeys.append(event)
                        return state.interceptInput && event.key == .insert
                    })
                .child(el().key("inert").size(200, 32).inert())
        }
        rt.setKeyPlatform(platform)
        rt.useClipboard(board)
        _ = rt.frame(at: 0)
        rt.update(at: 0) { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0)
        let shiftInsert = KeyEvent(key: .insert, mods: Mods(shift: true))
        func press(_ event: KeyEvent) {
            _ = rt.keyDown(event, at: 0)
            _ = rt.frame(at: 0)
            _ = rt.frame(at: 0)
        }

        press(shiftInsert)
        #expect(rt.state.inputKeys == [shiftInsert])
        #expect(rt.state.field.text == (platform == .mac ? "" : "😀"))
        #expect(rt.state.appKeys == (platform == .mac ? [shiftInsert] : []))
        #expect(rt.state.pasted.isEmpty)
        rt.update(at: 0) { state, _ in
            state.field.clear()
            state.appKeys = []
        }
        _ = rt.frame(at: 0)
        for mods in [Mods.none, Mods(shift: true, ctrl: true, cmd: true),
                     Mods(shift: true, alt: true), Mods(shift: true, logo: true)] {
            let event = KeyEvent(key: .insert, mods: mods)
            press(event)
            #expect(rt.state.field.text.isEmpty)
            #expect(rt.state.appKeys.last == event)
        }

        rt.update(at: 0) { state, _ in
            state.interceptInput = true
            state.appKeys = []
        }
        _ = rt.frame(at: 0)
        press(shiftInsert)
        #expect(rt.state.appKeys.isEmpty)
        #expect(rt.state.field.text.isEmpty)
        rt.update(at: 0) { state, tx in
            state.interceptInput = false
            state.interceptApp = true
            tx.blur()
        }
        _ = rt.frame(at: 0)
        press(shiftInsert)
        #expect(rt.state.appKeys == [shiftInsert])
        #expect(rt.state.pasted.isEmpty)
        rt.update(at: 0) { state, _ in state.interceptApp = false }
        _ = rt.frame(at: 0)
        press(shiftInsert)
        #expect(rt.state.appKeys == [shiftInsert, shiftInsert])
        #expect(rt.state.pasted == (platform == .mac ? "" : "😀"))
        #expect(rt.state.field.text.isEmpty)
    }

    @Test(arguments: [Float(1), Float(2)])
    func singleLinePlaceholderInkStaysInsideTheContentBox(_ scale: Float) throws {
        let long = "Search every note, highlight and card in the library"
        let arabic = "ابحث في جميع الملاحظات والبطاقات والملفات في المكتبة"
        struct Fields {
            var typed: TextEdit
            var empty = TextEdit("")
            var padded = TextEdit("")
            var rtl = TextEdit("")
        }
        let fields = Fields(typed: TextEdit(long))
        let rt = Runtime(state: fields, viewport: Vec2(400, 260), pixelScale: scale) { _, _ in
            func field(_ key: String, _ path: WritableKeyPath<Fields, TextEdit>, _ value: String) -> El<Fields> {
                textInput(key: key, path).font(TextStyle(size: 14, weight: 400))
                    .singleLine().color(.white).placeholder(value, color: .white)
            }
            func boxed(_ child: El<Fields>) -> El<Fields> {
                row().size(120, 28).px(8).itemsCenter().child(child.grow(1).minW(0))
            }
            return col().p(20).gap(20)
                .child(boxed(field("typed", \.typed, long)))
                .child(boxed(field("empty", \.empty, long)))
                .child(field("padded", \.padded, long).size(120, 28).px(8))
                .child(boxed(field("rtl", \.rtl, arabic).dir(.rtl)))
        }
        let frame = rt.renderFrame(at: 0)
        for key in ["typed", "empty", "padded", "rtl"] {
            let rect = try #require(rt.element(byKey: key)?.rect)
            let inset: Float = key == "padded" ? 8 : 0
            let left = (rect[0] + inset) * scale
            let right = (rect[0] + rect[2] - inset) * scale
            let yRange = (rect[1] * scale)..<((rect[1] + rect[3]) * scale)
            let glyphs = frame.instances.filter { glyph in
                glyph.params.y == KIND_GLYPH && glyph.fill.w > 0
                    && yRange.contains(glyph.rect.y + glyph.rect.w * 0.5)
            }
            let inkLeft = try #require(glyphs.map { max($0.rect.x, $0.clip.x) }.min())
            let inkRight = try #require(glyphs.map { min($0.rect.x + $0.rect.z, $0.clip.z) }.max())
            #expect(inkLeft >= left - 0.5, "\(key) at \(scale)x")
            #expect(inkRight <= right + 0.5, "\(key) at \(scale)x")
        }
    }
}
