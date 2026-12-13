import Rune
import RuneKit
import Testing

@MainActor
struct TextAreaPinningTests {
    enum Sizing: Sendable {
        case auto, maxHeight, fixedRows
    }

    private struct App {
        var value: TextEdit
    }

    private func lines(_ count: Int) -> String {
        (1...count).map { "line \($0)" }.joined(separator: "\n")
    }

    private func settle(_ rt: Runtime<App>, at time: Double) {
        // Let the animation run. settleAll() explicitly commands the viewport to re-pin.
        for frame in 0..<90 { _ = rt.frame(at: time + Double(frame) / 60) }
    }

    private func mount(_ sizing: Sizing, pinned: Bool, count: Int = 10) -> Runtime<App> {
        let rt = Runtime(state: App(value: TextEdit(lines(count), multiline: true)),
                         viewport: Vec2(360, 260)) { _, cx in
            var field = TextArea(key: "body", \App.value).label("Composer").stickBottom(pinned)
            switch sizing {
            case .auto: field = field.autoGrow(1, 3)
            case .maxHeight: field = field.maxHeight(80).scrollBar()
            case .fixedRows: field = field.rows(3)
            }
            return col().sizeFull().p(16).child(field.build(.neutral(dark: true), cx: cx))
        }
        settle(rt, at: 0)
        return rt
    }

    private func offset(_ rt: Runtime<App>) throws -> Float {
        let top = try #require(rt.element(byKey: "body-scroll")).rect[1]
        let text = try #require(rt.element(byKey: "body-input")).rect[1]
        return top - text
    }

    @Test(arguments: [Sizing.auto, .maxHeight])
    func followsAppendsUntilTheUserScrollsAway(_ sizing: Sizing) throws {
        let rt = mount(sizing, pinned: true)
        #expect(rt.scrollAtBottom(forKey: "body-scroll") == true)
        let prior = try offset(rt)
        rt.update { state, _ in state.value.setText(lines(16)) }
        settle(rt, at: 1.5)
        #expect(rt.scrollAtBottom(forKey: "body-scroll") == true)
        #expect(try offset(rt) > prior)
        let viewport = try #require(rt.element(byKey: "body-scroll")).rect
        let center = Vec2(viewport[0] + viewport[2] / 2, viewport[1] + viewport[3] / 2)
        rt.wheel(WheelEvent(dx: 0, dy: 240), at: center, now: 3.0)
        settle(rt, at: 3.0)
        #expect(rt.scrollAtBottom(forKey: "body-scroll") == false)
        let held = try offset(rt)
        rt.update { state, _ in state.value.setText(lines(22)) }
        settle(rt, at: 4.5)
        #expect(rt.scrollAtBottom(forKey: "body-scroll") == false)
        #expect(abs(try offset(rt) - held) < 1)

        let ordinary = mount(sizing, pinned: false)
        #expect(ordinary.scrollAtBottom(forKey: "body-scroll") == false)
        ordinary.update { state, _ in state.value.setText(lines(16)) }
        settle(ordinary, at: 1.5)
        #expect(ordinary.scrollAtBottom(forKey: "body-scroll") == false)
        #expect(abs(try offset(ordinary)) < 0.01)
    }

    @Test func pasteCanCrossTheRowLimitAndPlainRowsHaveNoScrollport() {
        let rt = mount(.auto, pinned: true, count: 1)
        rt.update { _, tx in tx.focus("body-input") }
        settle(rt, at: 1.5)
        rt.paste(ClipboardContent("\n" + lines(10)), at: 3.0)
        settle(rt, at: 3.0)
        #expect(rt.state.value.text == "line 1\n" + lines(10))
        #expect(rt.scrollAtBottom(forKey: "body-scroll") == true)
        let ordinary = mount(.fixedRows, pinned: true)
        #expect(ordinary.scrollAtBottom(forKey: "body-scroll") == nil)
    }

    enum Field: CaseIterable, Sendable {
        case input, area, labeled
        #if !RuneKitCoreOnly || RuneKitCodeEditor
        case editor
        #endif
    }

    @Test(arguments: Field.allCases, [false, true])
    func wordSelectionUsesTheInnermostPolicy(_ field: Field, includeSpace: Bool) throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: App(value: TextEdit("config value")), viewport: Vec2(400, 160)) { state, cx in
            let control: El<App>
            switch field {
            case .input:
                control = TextInput(key: "body", \App.value)
                    .trailingSpaceOnDoubleClick(includeSpace).build(kit)
            case .area:
                control = TextArea(key: "body", \App.value).rows(2)
                    .trailingSpaceOnDoubleClick(includeSpace).build(kit, cx: cx)
            case .labeled:
                control = TextField(key: "body", "Value", \App.value)
                    .trailingSpaceOnDoubleClick(includeSpace).build(kit)
            #if !RuneKitCoreOnly || RuneKitCodeEditor
            case .editor:
                control = CodeEditor<App>(state.value).rows(2).onEdit(\.value)
                    .trailingSpaceOnDoubleClick(includeSpace).build(kit, cx: cx)
            #endif
            }
            return col().sizeFull().p(12).trailingSpaceOnDoubleClick(!includeSpace).child(control)
        }
        settle(rt, at: 0)
        #if !RuneKitCoreOnly || RuneKitCodeEditor
        let key = field == .editor ? "input" : "body-input"
        #else
        let key = "body-input"
        #endif
        let line = try #require(rt.textLine(key, byteOffset: 0)).rect
        let point = Vec2(line[0] + 12, line[1] + line[3] / 2)
        for t in [1.5, 1.6] {
            rt.pointerMove(to: point, at: t)
            rt.pointerDown(at: point, at: t + 0.001)
            rt.pointerUp(at: point, at: t + 0.01)
            _ = rt.frame(at: t + 0.02)
        }
        #if os(Windows)
        let expected = includeSpace ? "config " : "config"
        #else
        let expected = "config"
        #endif
        #expect(rt.state.value.selectedText == expected)
    }
}
