import Testing
@testable import Rune
@testable import RuneKit

@Suite("Shared headless control behavior")
struct ControlExtractionTests {
    private struct App {
        var picks: [String] = []
        var disabledCursor = false
        var text = TextEdit("Hello")
    }

    @Test func withActsTransfersTheHandlerAndReplacementsKeepItsIdentity() {
        var actions = Acts<Int>()
        let handler = TxHandler { (state: inout Int) in state += 1 }
        actions.pressHandler(handler)
        let controls = [
            Headless.Button<Int>(el()).onPress { $0 += 100 }.withActs(actions).build(),
            Headless.Toggle<Int>(true, el()).withActs(actions).build(),
            Headless.Switch<Int>(true, el()).withActs(actions).build(),
            Headless.Checkbox<Int>(false, el()).withActs(actions).build(),
            Headless.Toggle<Int>(false, el()).onToggleHandler(handler).build(),
            Headless.Switch<Int>(false, el()).onToggleHandler(handler).build(),
            Headless.Checkbox<Int>(true, el()).onToggleHandler(handler).build(),
            Headless.Disclosure<Int>("details", open: false).onToggleHandler(handler).buildParts().trigger
        ]
        var state = 0, tx = Tx()
        for value in controls {
            #expect(value.handlers.onPress === handler)
            value.handlers.onPress?.call(&state, &tx)
        }
        #expect(state == controls.count)

        let disabled = [
            Headless.Toggle<Int>(true, el()).onToggleHandler(handler).disabled(true).build(),
            Headless.Switch<Int>(true, el()).onToggleHandler(handler).disabled(true).build(),
            Headless.Checkbox<Int>(true, el()).onToggleHandler(handler).disabled(true).build(),
            Headless.Disclosure<Int>("details", open: true).onToggleHandler(handler).disabled(true).buildParts().trigger
        ]
        for value in disabled {
            #expect(!value.focusable && value.handlers.onPress == nil)
        }
    }

    @Test func styledAndBareControlsAgreeOnSemanticsAndKeyboardBehavior() throws {
        let rt = Runtime<App>(state: App(), viewport: Vec2(380, 540)) { _, _ in
            let k = Kit.neutral(dark: true)
            func base(_ key: String) -> El<App> { el().size(120, 35).key(key) }
            let styledSwitch = Switch<App>(checked: false).label("Mode").description("Enable mode")
                .onToggle { $0.picks.append("sw") }.build(k, key: "sw")
            let bareSwitch = Headless.Switch(false, base("bare-sw")).label("Mode").description("Enable mode")
                .onToggle { $0.picks.append("bare-sw") }.build()
            let styledCheck = Checkbox<App>(checked: true).label("Mixed").description("Some checked")
                .indeterminate().onToggle { $0.picks.append("cb") }.build(k, key: "cb")
            let bareCheck = Headless.Checkbox(true, base("bare-cb")).label("Mixed")
                .description("Some checked").indeterminate(true)
                .onToggle { $0.picks.append("bare-cb") }.build()
            return col().sizeFull().gap(4)
                .child(styledSwitch).child(bareSwitch).child(styledCheck).child(bareCheck)
                .child(Headless.Toggle(false, base("toggle")).pressOnReturn(false)
                    .onToggle { $0.picks.append("toggle") }.build())
                .child(Headless.Switch(false, base("no-enter")).pressOnReturn(false)
                    .onToggle { $0.picks.append("no-enter") }.build())
        }
        _ = rt.frame(at: 0)
        func flatten(_ node: AccessibilityNode) -> [AccessibilityNode] { [node] + node.children.flatMap(flatten) }
        let nodes = flatten(rt.accessibilitySnapshot())
        for label in ["Mixed", "Mode"] {
            let matches = nodes.filter { $0.label == label }
            try #require(matches.count == 2)
            #expect(matches[0].role == matches[1].role)
            #expect(matches[0].toggled == matches[1].toggled)
            #expect(matches[0].actions == matches[1].actions)
            #expect(matches[0].help == matches[1].help)
            #expect(matches[0].children.isEmpty && matches[1].children.isEmpty)
        }
        var expected: [String] = []
        for name in ["sw", "bare-sw", "cb", "bare-cb", "toggle", "no-enter"] {
            rt.update { _, tx in tx.focus(name, focusVisible: true) }
            _ = rt.frame(at: rt.currentTime + 0.01)
            #expect(rt.focusedKey == name)
            for key in [Key.enter, .text(" ")] {
                _ = rt.keyDown(KeyEvent(key: key), at: rt.currentTime)
                _ = rt.keyUp(KeyEvent(key: key), at: rt.currentTime)
                _ = rt.frame(at: rt.currentTime + 0.01)
                if key != .enter || ["sw", "bare-sw"].contains(name) { expected.append(name) }
                #expect(rt.state.picks == expected)
            }
        }
    }

    @Test func disabledControlsRespectTheWindowCursorAndAllowAncestorPress() throws {
        let rt = Runtime<App>(state: App(), viewport: Vec2(560, 520)) { state, cx in
            cx.pressCursor(.pointer)
            if state.disabledCursor { cx.disabledCursor(.notAllowed) }
            let k = Kit.neutral(dark: false)
            var layer: [El<App>] = []
            let select = Select<App>("sel", options: ["Alpha"]).disabled(true)
                .build(kit: k, layer: &layer).key("select")
            let undo = Button<App>("Undo").disabled().onPress { $0.picks.append("undo") }
                .build(k).key("undo")
            let help = Button<App>("Help").disabled().build(k).key("help").cursor(.help)
            let icon = IconButton<App>(svg: k.glyph.close).disabled().build(k).key("icon")
            let link = Link<App>("Link").disabled().build(k).key("link")
            let buttons = row().gap(8).child(undo).child(help).child(icon).child(link)
            let sw = Switch<App>(checked: true).label("Toggle").disabled(true).build(k, key: "sw")
            let cb = Checkbox<App>(checked: true).label("Check").disabled(true).build(k, key: "cb")
            let slider = Slider<App>("slider", value: 0.5).width(120).disabled().build(k)
            let ti = TextInput<App>(key: "input", \.text).disabled(true).width(200).build(k)
            let inside = Checkbox<App>(checked: true).label("Child").disabled(true)
                .build(k, key: "opt-out").noDisabledCursor()
            let parent = row().key("row").onPress { (state: inout App) in state.picks.append("row") }
                .child(inside)
            let radios = RadioGroup<App>().disabled(true)
                .item(RadioItem(label: "First", checked: true))
                .item(RadioItem(label: "Second", checked: false)).build(k, key: "radios")
            return col().sizeFull().gap(12).cursor(.crosshair)
                .onPress { $0.picks.append("canvas") }
                .child(buttons).child(row().gap(8).child(sw).child(cb).child(slider))
                .child(ti).child(select).child(radios).child(parent)
        }
        _ = rt.frame(at: 0)
        func over(_ key: String) throws -> Cursor {
            let point = try #require(rt.find(key), "\(key) missing")
            rt.pointerMove(to: point, at: rt.currentTime)
            return rt.currentCursor()
        }
        #expect(try over("undo") == .crosshair)
        rt.update { s, _ in s.disabledCursor = true }
        _ = rt.frame(at: 0.1)
        for key in ["undo", "icon", "link", "sw", "cb", "slider", "input", "select", "radios-item0", "radios-item1"] {
            #expect(try over(key) == .notAllowed, Comment(rawValue: key))
        }
        #expect(try over("help") == .help)
        #expect(try over("opt-out") == .pointer)
        let a = try #require(rt.find("radios-item0"))
        let b = try #require(rt.find("radios-item1"))
        rt.pointerMove(to: Vec2(a.x, (a.y + b.y) / 2), at: rt.currentTime)
        #expect(rt.currentCursor() == .crosshair)
        for key in ["undo", "opt-out"] {
            let point = try #require(rt.find(key))
            rt.pointerDown(at: point, at: rt.currentTime)
            rt.pointerUp(at: point, at: rt.currentTime)
            _ = rt.frame(at: rt.currentTime + 0.05)
        }
        #expect(rt.state.picks == ["canvas", "row"])
    }
}
