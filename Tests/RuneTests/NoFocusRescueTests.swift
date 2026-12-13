import Testing
@testable import Rune

@Suite("Ending focus with a disappearing control")
struct NoFocusRescueTests {
    private struct Model {
        var noRescue = true
        var show = true
        var disabled = false
        var ancestorDisabled = false
        var open = false
        var field = TextEdit("")
        var presses = 0
        var windowKeys: [Key] = []
        var targets: [String?] = []
        var changes: [String] = []
    }

    private static func button(_ name: String) -> El<Model> {
        el().key(name).size(80, 30).role(.button).label(name).focusable()
    }

    private func make(_ view: @escaping (Model, inout Cx<Model>) -> El<Model>) -> Runtime<Model> {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(220, 180), pixelScale: 1,
                                onKey: { state, event, tx in
            switch event.key {
            case .text, .enter:
                state.windowKeys.append(event.key)
                state.targets.append(tx.focused())
                return true
            default: return false
            }
        }, view: view)
        rt.tabVisitsControls = true
        _ = rt.frame(at: 0)
        return rt
    }

    private func commit(_ rt: Runtime<Model>, _ update: (inout Model, inout Tx) -> Void) {
        let now = rt.currentTime + 0.01
        rt.update(at: now) { model, tx in
            tx.instant()
            update(&model, &tx)
        }
        _ = rt.frame(at: now)
    }

    private func send(_ key: Key, to rt: Runtime<Model>) {
        let now = rt.currentTime + 0.02
        _ = rt.keyDown(KeyEvent(key: key), at: now)
        _ = rt.frame(at: now)
    }

    @Test func policyChangesApplyOnTheRemovingCommit() {
        for disable in [false, true] {
            for endFocus in [false, true] {
                let rt = make { state, cx in
                    if state.noRescue { cx.noFocusRescue() }
                    var root: El<Model> = col().sizeFull()
                    if state.show { root = root.child(Self.button("a").disabled(state.disabled)) }
                    return root.child(Self.button("b")).child(Self.button("c"))
                }
                commit(rt) { state, tx in
                    state.noRescue = !endFocus
                    tx.focus("a", ring: true)
                }
                #expect(rt.focusedKey == "a")
                commit(rt) { state, _ in
                    state.noRescue = endFocus
                    state.show = disable
                    state.disabled = disable
                }
                #expect(rt.focusedKey == (endFocus ? nil : "b"))
                commit(rt) { state, _ in state.noRescue.toggle() }
                #expect(rt.focusedKey == (endFocus ? nil : "b"))
            }
        }
    }

    @Test func windowGetsKeysAndFocusCallbacksRunOnce() {
        for reason in 0..<3 {
            let rt = make { state, cx in
                cx.noFocusRescue()
                var strip: El<Model> = col().key("strip").size(200, 40)
                    .disabled(state.ancestorDisabled)
                    .onFocusWithinChange { state, focused, _ in state.changes.append("strip \(focused)") }
                if state.show {
                    strip = strip.child(Self.button("apply").disabled(state.disabled)
                        .onFocusChange { state, focused, _ in state.changes.append("apply \(focused)") })
                }
                return col().sizeFull().child(strip)
                    .child(Self.button("status").onPress { $0.presses += 1 }
                        .onFocusChange { state, focused, _ in state.changes.append("status \(focused)") })
            }
            commit(rt) { _, tx in tx.focus("apply", ring: true) }
            #expect(rt.focusedKey == "apply")
            commit(rt) { state, _ in
                state.changes.removeAll()
                state.show = reason != 0
                state.disabled = reason == 1
                state.ancestorDisabled = reason == 2
            }
            #expect(!rt.hasFocus())
            #expect(rt.state.changes == ["apply false", "strip false"])
            let keys: [Key] = [.text(" "), .enter, .text("4")]
            for key in keys { send(key, to: rt) }
            #expect(rt.state.presses == 0)
            #expect(rt.state.windowKeys == keys)
            #expect(rt.state.targets == [nil, nil, nil])
            send(.tab, to: rt)
            #expect(rt.focusedKey == "status")
            commit(rt) { state, tx in
                state.show = true
                state.disabled = false
                state.ancestorDisabled = false
                tx.focus("apply", ring: true)
            }
            #expect(rt.focusedKey == "apply")
        }
    }

    @Test func mountingANewTargetLeavesThePreviousBranchBeforeEnteringOnce() {
        let rt = make { state, cx in
            cx.noFocusRescue()
            let side = state.show ? "old" : "new"
            return col().key("root").sizeFull()
                .onFocusWithinChange { state, flag, _ in state.changes.append("root \(flag)") }
                .child(col().key("group-\(side)").size(200, 40)
                    .onFocusWithinChange { state, flag, _ in state.changes.append("group-\(side) \(flag)") }
                    .child(Self.button(side)
                        .onFocusChange { state, flag, tx in
                            state.changes.append("\(side) \(flag) \(tx.focused() ?? "none")")
                        }))
        }
        commit(rt) { _, tx in tx.focus("old", ring: true) }
        commit(rt) { state, tx in
            state.changes = []
            state.show = false
            tx.focus("new", ring: true)
        }
        #expect(rt.focusedKey == "new")
        #expect(rt.state.changes == ["old false new", "group-old false", "new true new", "group-new true"])
    }

    @Test func removingAnIndexedTextFieldDoesNotReadTheOldBinding() {
        struct Fields { var edits = [TextEdit("one")] }
        let rt = Runtime(state: Fields(), viewport: Vec2(220, 100)) { state, cx in
            cx.noFocusRescue()
            var root: El<Fields> = col().sizeFull()
            if !state.edits.isEmpty {
                root = root.child(textInput(key: "editor", \Fields.edits[0]).size(180, 28))
            }
            return root
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.focus("editor", ring: true) }
        _ = rt.frame(at: 0.1)
        #expect(rt.focusedKey == "editor")
        rt.update { state, tx in state.edits = []; tx.instant() }
        _ = rt.frame(at: 0.2)
        #expect(!rt.hasFocus())
    }

    @Test func editorLosesFocusAndEscapeDoesNotHandOffLater() {
        for reason in 0..<3 {
            let rt = make { state, cx in
                cx.noFocusRescue(state.noRescue)
                var root: El<Model> = col().sizeFull()
                if state.show {
                    root = root.child(textInput(key: "coord", \Model.field)
                        .size(180, 30).label("Coord").disabled(state.disabled))
                }
                return root.child(Self.button("status"))
            }
            commit(rt) { _, tx in tx.focus("coord", ring: true) }
            #expect(rt.state.field.focused)
            if reason == 2 {
                send(.escape, to: rt)
                #expect(rt.focusedKey == nil)
                #expect(!rt.focusHandoff)
            }
            commit(rt) { state, _ in
                state.noRescue = reason != 2
                state.show = reason == 1
                state.disabled = reason == 1
            }
            #expect(rt.focusedKey == nil)
            if reason == 1 { #expect(!rt.state.field.focused) }
        }
    }

    @Test func rovingGroupAndRetainedMemoRespectPolicy() {
        for group in [false, true] {
            let rt = make { state, cx in
                cx.noFocusRescue()
                let panel = memo("tools", deps: state.show) { () -> El<Model> in
                    var row: El<Model> = col().size(200, 70).focusGroup(group)
                    if state.show { row = row.child(Self.button("tool")) }
                    return row.child(Self.button("other"))
                }
                return col().sizeFull().child(panel).child(Self.button("status"))
            }
            commit(rt) { _, tx in tx.focus("tool", ring: true) }
            commit(rt) { state, _ in state.presses += 1 }
            #expect(rt.focusedKey == "tool")
            commit(rt) { state, _ in state.show = false }
            #expect(rt.focusedKey == nil)
        }
    }

    @Test func onlyShownControlsCanTakeAskedFocus() {
        let rt = make { _, cx in
            cx.noFocusRescue()
            return col().sizeFull()
                .child(Self.button("ok"))
                .child(Self.button("zero").size(140, 0))
                .child(col().size(180, 44).opacity(0).child(Self.button("invisible")))
                .child(Self.button("off").disabled())
        }
        commit(rt) { _, tx in tx.focus("ok", ring: false) }
        for target in ["missing", "zero", "invisible", "off"] {
            commit(rt) { _, tx in tx.focus(target, ring: true) }
            #expect(rt.focusedKey == "ok")
            #expect(!rt.focusVisible)
        }
    }

    @Test func linkIDsResolveAfterShownKeysAndWhenTheirOwnerMounts() {
        let rt = make { state, cx in
            cx.noFocusRescue()
            var root: El<Model> = col().key("root").sizeFull()
            if state.show {
                root = root.child(text("Help and docs").key("links").size(180, 30)
                    .link(TextLink(0..<4, id: "help"))
                    .link(TextLink(9..<13, id: "docs"))
                    .onLink { state, link, _ in state.changes.append(link) })
            }
            if state.open { root = root.child(Self.button("docs")) }
            return root
        }
        commit(rt) { _, tx in tx.focus("docs", ring: true) }
        #expect(rt.focusedKey == "docs")
        #expect(rt.focusedLinkIndex == 1)
        send(.enter, to: rt)
        #expect(rt.state.changes == ["docs"])
        commit(rt) { _, tx in tx.focus("links", ring: false) }
        #expect(rt.focusedKey == "help")
        #expect(rt.focusedLinkIndex == 0)
        commit(rt) { state, _ in state.show = false }
        commit(rt) { _, tx in tx.focusWhenShown("docs", ring: true) }
        #expect(rt.focusWhenShownPending)
        commit(rt) { state, _ in state.show = true }
        #expect(!rt.focusWhenShownPending)
        #expect(rt.focusedKey == "docs")
        #expect(rt.focusedLinkIndex == 1)
        commit(rt) { state, tx in state.open = true; tx.focus("docs") }
        #expect(rt.focusedKey == "docs")
        #expect(rt.focusedLinkIndex == nil)
    }

    @Test func newlyFocusedEditorInTheModelWinsOverAnAskedControl() {
        let rt = make { _, cx in
            cx.noFocusRescue()
            return col().sizeFull().child(Self.button("button"))
                .child(textInput(key: "field", \Model.field).size(100, 30))
        }
        commit(rt) { state, tx in
            state.field.focused = true
            tx.focus("button", ring: true)
        }
        #expect(rt.focusedKey == "field")
        #expect(rt.state.field.focused)
    }

    @Test func explicitAndModalReturnsStillWork() {
        for modal in [false, true] {
            for keep in [false, true] {
                let rt = make { state, cx in
                    cx.noFocusRescue()
                    var root: El<Model> = col().sizeFull()
                    if state.show { root = root.child(Self.button("trigger")) }
                    root = root.child(Self.button("status"))
                    if state.open {
                        let pop: El<Model> = col().key("pop").size(180, 60).child(Self.button("item"))
                        root = root.child(modal ? pop.modal() : pop.focusReturn("trigger"))
                    }
                    return root
                }
                commit(rt) { _, tx in tx.focus("trigger", ring: true) }
                commit(rt) { state, tx in
                    state.open = true
                    tx.focus("item", ring: true)
                }
                #expect(rt.focusedKey == "item")
                commit(rt) { state, _ in
                    state.open = false
                    state.show = keep
                }
                #expect(rt.focusedKey == (keep ? "trigger" : nil))
            }
        }
    }

    @Test func sharedStateDoesNotShareRescuePolicy() {
        let shared = SharedState<Model>()
        func window(_ noRescue: Bool) -> Runtime<Model> {
            let rt = make { state, cx in
                if noRescue { cx.noFocusRescue() }
                var root: El<Model> = col().sizeFull()
                if state.show { root = root.child(Self.button("apply")) }
                return root.child(Self.button("status"))
            }
            rt.linkSharedState(shared, waker: Waker {})
            commit(rt) { _, tx in tx.focus("apply", ring: true) }
            return rt
        }
        let canvas = window(true)
        let main = window(false)
        #expect(canvas.focusedKey == "apply")
        #expect(main.focusedKey == "apply")
        commit(canvas) { state, _ in state.show = false }
        _ = main.frame(at: 0.1)
        #expect(!main.state.show)
        #expect(canvas.focusedKey == nil)
        #expect(main.focusedKey == "status")
    }
}
