import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite
struct FindBarTests {
    private struct Model {
        var edit = TextEdit("x")
        var active: Int? = 2
        var total = 12
        var disabled = false
        var intercept = false
        var consumes = true
        var enters: [Bool] = []
        var steps: [Bool] = []
        var closes = 0
        var edits = 0
        var barUps: [Key] = []
        var parentUps: [Key] = []
        var filters = 0
        var appearance = FindBarAppearance.floating
    }

    private func mount(_ model: Model = .init()) -> Runtime<Model> {
        let kit = Kit.neutral(dark: false)
        let rt = Runtime(state: model, viewport: Vec2(560, 140)) { state, _ in
            var bar = FindBar(state, \.edit).appearance(state.appearance).disabled(state.disabled)
                .label("Find in transcript").inputLabel("Transcript query")
                .matches(active: state.active, total: state.total)
                .onStep { state, forward, _ in state.steps.append(forward) }
                .onClose { state, _ in state.closes += 1 }
                .onKeyUp { state, event, _ in state.barUps.append(event.key); return false }
                .onChange { state, _ in state.edits += 1 }
                .inputBudget(.utf16User(6))
                .inputKey("search-query")
            let option = Button<Model>(key: "case", "Aa").onPress { $0.filters += 1 }.build(kit)
            bar = bar.option(option)
            if state.intercept {
                bar = bar.onEnter { state, forward, _ in
                    state.enters.append(forward)
                    return state.consumes
                }
            }
            return col().key("pane").wFull()
                .onKeyUp { state, event, _ in state.parentUps.append(event.key); return false }
                .child(bar.build(kit).key("find"))
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("find") }
        _ = rt.frame(at: 0.02)
        return rt
    }

    private func nodes(_ node: AccessibilityNode) -> [AccessibilityNode] {
        [node] + node.children.flatMap(nodes)
    }

    private func press(_ event: KeyEvent, in rt: Runtime<Model>, at t: Double, release: KeyEvent? = nil) {
        _ = rt.keyDown(event, at: t)
        _ = rt.frame(at: t + 0.005)
        _ = rt.keyUp(release ?? event, at: t + 0.01)
        _ = rt.frame(at: t + 0.015)
    }

    @Test func statusRulesAndDefaultLabels() {
        #expect(findBarStatus("", matches: (0, 2), custom: nil) == nil)
        #expect(findBarStatus("x", matches: nil, custom: nil) == nil)
        #expect(findBarStatus("", matches: nil, custom: "Searching")?.text == "Searching")
        #expect(findBarStatus("x", matches: (nil, 12), custom: nil)?.text == "0 of 12")
        #expect(findBarStatus("x", matches: (Int.max, 12), custom: nil)?.text == "12 of 12")
        #expect(findBarStatus("x", matches: (2, 0), custom: nil)?.missing == true)
        #expect(findBarStatus("x", matches: (1, 2), custom: "") == nil)
        #expect(RuneLabel.moveUp.englishDefault == "Move up")
        #expect(RuneLabel.moveDown.englishDefault == "Move down")
    }

    @Test func searchLandmarkStatusAndDisabledOptions() throws {
        let rt = mount()
        let tree = nodes(rt.accessibilitySnapshot())
        let root = try #require(tree.first { $0.id == "find" })
        let field = try #require(tree.first { $0.id == "input" })
        let status = try #require(tree.first { $0.id == "status" })
        #expect(root.role == .search && root.label == "Find in transcript")
        #expect(field.role == .textInput && field.label == "Transcript query")
        #expect(status.role == .status && status.label == "3 of 12")
        #expect(tree.first { $0.id == "prev" }?.label == "Previous match")
        #expect(tree.first { $0.id == "next" }?.label == "Next match")
        #expect(rt.find("search-query") != nil)
        #expect(rt.elements().first { $0.key == "find" }?.rect[2] == 340)
        #expect(rt.accessibilityAction("case", .press, at: 0.1))
        #expect(rt.state.filters == 1)
        rt.update { state, _ in state.total = 0; state.appearance = .inline }
        _ = rt.frame(at: 0.2)
        rt.settleAll()
        _ = rt.frame(at: 0.21)
        #expect(rt.elements().first { $0.key == "find" }?.rect[2] == 560)
        #expect(nodes(rt.accessibilitySnapshot()).first { $0.id == "status" }?.label == "No matches")
        #expect(!rt.accessibilityAction("next", .press, at: 0.3))
        #expect(rt.accessibilityAction("close", .press, at: 0.4))
        #expect(rt.state.closes == 1)
        let disabled = mount(Model(disabled: true))
        #expect(!disabled.accessibilityAction("prev", .press, at: 0.1))
        #expect(!disabled.accessibilityAction("close", .press, at: 0.1))
        #expect(!disabled.accessibilityAction("case", .press, at: 0.1))
    }

    @Test func matchingReleasesFollowKeyDownEvenAcrossCommits() {
        let rt = mount()
        let enter = KeyEvent(key: .enter)
        press(enter, in: rt, at: 0.1)
        press(KeyEvent(key: .enter, mods: Mods(shift: true)), in: rt, at: 0.2, release: enter)
        _ = rt.keyDown(enter, isRepeat: true, at: 0.3)
        _ = rt.frame(at: 0.31)
        #expect(rt.state.steps == [true, false, true])
        #expect(rt.state.barUps == [.enter, .enter])
        #expect(rt.state.parentUps.isEmpty)
        press(KeyEvent(key: .text("a")), in: rt, at: 0.4)
        #expect(rt.state.edits == 1)
        #expect(rt.state.parentUps == [.text("a")])
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.5)
        _ = rt.keyDown(KeyEvent(key: .escape), isRepeat: true, at: 0.51)
        _ = rt.frame(at: 0.52)
        #expect(rt.state.closes == 1)
    }

    @Test func declinedEnterBubblesAndButtonsStillStep() {
        let rt = mount(Model(intercept: true))
        press(KeyEvent(key: .enter), in: rt, at: 0.1)
        #expect(rt.state.enters == [true] && rt.state.steps.isEmpty && rt.state.parentUps.isEmpty)
        #expect(rt.accessibilityAction("next", .press, at: 0.15))
        #expect(rt.state.steps == [true])
        rt.update { state, tx in state.consumes = false; tx.focus("find") }
        _ = rt.frame(at: 0.2)
        press(KeyEvent(key: .enter, mods: Mods(shift: true)), in: rt, at: 0.3, release: KeyEvent(key: .enter))
        #expect(rt.state.enters == [true, false] && rt.state.steps == [true])
        #expect(rt.state.parentUps == [.enter])
    }

    @Test func liveCompositionAndMissingOptionalEditorBlockDefaultStepping() throws {
        struct OptionalModel { var query: TextEdit? = TextEdit("value"); var actions = 0 }
        var state = OptionalModel()
        let root = FindBar<OptionalModel>(TextEdit("snapshot")).onEditOpt(\.query)
            .onStep { state, _, _ in state.actions += 1 }
            .onClose { state, _ in state.actions += 1 }
            .build(.neutral(dark: true))
        let editor = try #require(root.children.first?.children.first?.children.last)
        let handler = try #require(editor.handlers.onInputKey)
        var tx = Tx()
        state.query?.setPreedit("かな")
        let opened = handler(&state, KeyEvent(key: .enter), &tx)
        let closed = handler(&state, KeyEvent(key: .escape), &tx)
        #expect(!opened && !closed && state.actions == 0)
        state.query = nil
        let missing = handler(&state, KeyEvent(key: .enter), &tx)
        #expect(!missing && state.actions == 0)
        state.query = TextEdit("ready")
        let accepted = handler(&state, KeyEvent(key: .enter), &tx)
        #expect(accepted && state.actions == 1)
    }
}
