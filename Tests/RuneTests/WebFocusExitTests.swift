import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor @Suite("Embedded Rune keyboard boundaries")
struct WebFocusExitTests {
    struct Model {
        var exits: [FocusExit] = []
        var field = TextEdit("value")
        var redirect = false
        var retainFirst = false
    }

    private static func button(_ key: String) -> El<Model> {
        el().key(key).size(80, 26).role(.button).focusable()
    }

    private func makeHost(_ preserve: Bool = true, webFocus: Bool = false,
                          _ content: @escaping () -> El<Model>) -> WebAppHost<Model> {
        let app = App(title: "Embedded", size: Vec2(320, 200), state: Model()) { _, cx in
            if webFocus { cx.webFocus() }
            return content()
        }.preserveHostFocus(preserve).onFocusExit { state, cause, tx in
            state.exits.append(cause)
            if state.redirect && cause == .forward { tx.focus("first", ring: true) }
        }
        let host = WebAppHost(app: app)
        host.runtime.tabVisitsControls = true
        _ = host.runtime.frame(at: 0)
        return host
    }

    @discardableResult
    private func tab(_ rt: Runtime<Model>, backward: Bool = false) -> Bool {
        let now = rt.currentTime + 0.01
        let used = rt.keyDown(KeyEvent(key: .tab, mods: Mods(shift: backward)), at: now)
        _ = rt.frame(at: now)
        return used
    }

    private func focus(_ rt: Runtime<Model>, _ key: String) {
        rt.update { _, tx in tx.focus(key, ring: true) }
        _ = rt.frame(at: rt.currentTime)
        #expect(rt.focusedKey == key)
    }

    @Test func defaultModeWrapsAndEmbeddedModeYieldsAtBothEnds() {
        func view() -> El<Model> {
            col().sizeFull().child(Self.button("one")).child(Self.button("two"))
        }
        let standalone = makeHost(false, view).runtime
        for (backward, key) in [(false, "one"), (false, "two"), (false, "one"), (true, "two")] {
            #expect(tab(standalone, backward: backward))
            #expect(standalone.focusedKey == key)
            #expect(standalone.webPage.tabExit == nil)
        }
        #expect(standalone.state.exits.isEmpty)

        for webFocus in [false, true] {
            let host = makeHost(webFocus: webFocus, view)
            let rt = host.runtime
            for backward in [false, true] {
                #expect(rt.webTabEnter(backward: backward, at: rt.currentTime))
                #expect(rt.focusedKey == (backward ? "two" : "one"))
                #expect(tab(rt, backward: backward))
                #expect(rt.focusedKey == (backward ? "one" : "two"))
                #expect(!tab(rt, backward: backward))
                #expect(rt.focusedKey == nil)
                #expect(rt.webPage.tabExit == (backward ? .backward : .forward))
            }
            #expect(rt.state.exits == [.forward, .backward])
        }
    }

    @Test func browserBlurResetsAnchorWithoutReportingEscape() {
        let host = makeHost(webFocus: true) {
            col().sizeFull().child(Self.button("one")).child(Self.button("two"))
        }
        let session = WebBrowserSession(host)
        let rt = host.runtime
        #expect(session.send(Data(#"{"kind":"tab_enter","backward":false}"#.utf8), at: 0.1))
        #expect(rt.focusedKey == "one")
        #expect(session.send(Data(#"{"kind":"canvasBlur"}"#.utf8), at: 0.2))
        _ = rt.frame(at: 0.2)
        #expect(rt.focusedKey == nil)
        #expect(rt.state.exits.isEmpty)
        #expect(tab(rt, backward: true))
        #expect(rt.focusedKey == "two")
        #expect(session.send(Data(#"{"kind":"canvas_blur","escape":true}"#.utf8), at: 0.3))
        _ = rt.frame(at: 0.3)
        #expect(rt.focusedKey == nil)
        #expect(rt.state.exits == [.escape])
        let empty = makeHost { el().sizeFull() }.runtime
        #expect(!empty.webTabEnter(backward: false, at: 0))
        #expect(!empty.webTabEnter(backward: true, at: 0))
        #expect(empty.focusedKey == nil)
    }

    @Test func modalAndKeyLayerKeepTheirOwnTabCycle() {
        for modal in [true, false] {
            let host = makeHost {
                var group: El<Model> = col().key("scope").size(180, 80)
                    .child(Self.button("start")).child(Self.button("end"))
                group = modal ? group.modal(true) : group.keyLayer { _, _, _ in false }
                return col().sizeFull().child(Self.button("outside")).child(group)
            }
            let rt = host.runtime
            focus(rt, "end")
            #expect(tab(rt))
            #expect(rt.focusedKey == "start")
            #expect(tab(rt, backward: true))
            #expect(rt.focusedKey == "end")
            #expect(rt.state.exits.isEmpty)
        }
    }

    @Test func closingAModalAndFocusingANewKeyLayerKeepsTabInsideTheCanvas() {
        var modalOpen = true
        let host = makeHost {
            let root: El<Model> = col().sizeFull().child(Self.button("outside"))
            if modalOpen {
                return root.child(col().key("dialog").absolute(x: 20, y: 20).size(200, 140).modal(true)
                    .child(Self.button("m1")).child(Self.button("m2")))
            }
            return root.child(col().key("layer").absolute(x: 20, y: 20).size(200, 140)
                .keyLayer { _, _, _ in false }
                .child(Self.button("l1")).child(Self.button("l2")))
        }
        let rt = host.runtime
        // Modal opening already puts focus on the first reachable control.
        #expect(rt.focusedKey == "m1")
        #expect(tab(rt) && rt.focusedKey == "m2")
        #expect(tab(rt) && rt.focusedKey == "m1")
        #expect(tab(rt, backward: true) && rt.focusedKey == "m2")
        modalOpen = false
        focus(rt, "l1")
        #expect(tab(rt, backward: true) && rt.focusedKey == "l2")
        #expect(tab(rt) && rt.focusedKey == "l1")
        #expect(rt.state.exits.isEmpty)
    }

    @Test func negativeIndexUsesTheNextReachableStopOrExits() {
        let host = makeHost {
            col().sizeFull().children([
                Self.button("before").tabIndex(-1), Self.button("a"),
                Self.button("mid").tabIndex(-1), Self.button("b"),
                Self.button("after").tabIndex(-1)
            ])
        }
        let rt = host.runtime
        focus(rt, "after")
        #expect(!tab(rt))
        #expect(rt.webPage.tabExit == .forward)
        focus(rt, "before")
        #expect(!tab(rt, backward: true))
        #expect(rt.webPage.tabExit == .backward)
        for backward in [false, true] {
            focus(rt, "mid")
            #expect(tab(rt, backward: backward))
            #expect(rt.focusedKey == (backward ? "a" : "b"))
        }
        #expect(rt.state.exits == [.forward, .backward])
    }

    @Test func caretRowsAndNestedControlsHaveOneBoundaryPerDirection() {
        let host = makeHost {
            let first: El<Model> = row().key("r0").size(300, 28)
                .child(text("Row zero").key("t0").selectable()).child(Self.button("b0"))
            let last: El<Model> = row().key("r1").size(300, 28)
                .child(text("Row one").key("t1").selectable())
            let doc: El<Model> = col().key("doc").wFull().focusable().selectionGroup()
                .caretBrowsing().caretRowStops().child(first).child(last)
            return col().sizeFull().child(doc)
        }
        let rt = host.runtime
        for backward in [false, true] {
            #expect(rt.webTabEnter(backward: backward, at: rt.currentTime))
            #expect(rt.focusedKey == "doc")
            #expect(tab(rt, backward: backward))
            #expect(rt.focusedKey == "b0")
            #expect(tab(rt, backward: backward))
            #expect(rt.focusedKey == "doc")
            #expect(!tab(rt, backward: backward))
            #expect(rt.focusedKey == nil)
        }
        #expect(rt.state.exits == [.forward, .backward])
    }

    @Test func nativeSlotReclaimsTheResponderOnExit() throws {
        let slot = NativeView()
        slot.updatePlacement(attached: true, occupied: true)
        let host = makeHost { el().sizeFull().child(el().key("solo").size(80, 40).nativeView(slot)) }
        let session = WebBrowserSession(host)
        let rt = host.runtime
        _ = rt.renderFrame(at: 0)
        #expect(rt.webTabEnter(backward: false, at: 0))
        #expect(rt.focusedKey == "solo")
        _ = session.takeNativeViews()
        #expect(host.handleNativeViewFocus(id: String(slot.id.rawValue), event: "tabbed_out",
                                            seq: nil, backward: false, at: 0.1))
        #expect(rt.webPage.tabExit == .forward)
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.focusedKey == nil)
        let data = try #require(session.takeNativeViews())
        let packet = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((packet["command"] as? [String: Any])?["kind"] as? String == "reclaim")
    }

    @Test func editorExitsSyncAndBothCallbacksCanRetainFocus() {
        let host = makeHost(webFocus: true) {
            col().sizeFull()
                .child(Self.button("first").onFocusChange { state, focused, tx in
                    if !focused && state.retainFirst { tx.focus("first", ring: true) }
                })
                .child(textInput(key: "editor", \Model.field).size(180, 26))
        }
        let rt = host.runtime
        #expect(rt.webTabEnter(backward: false, at: 0))
        #expect(!tab(rt, backward: true))
        #expect(rt.webTabEnter(backward: true, at: rt.currentTime))
        #expect(rt.focusedKey == "editor")
        #expect(!tab(rt))
        #expect(!rt.state.field.focused)
        #expect(rt.webTabEnter(backward: true, at: rt.currentTime))
        _ = rt.keyDown(KeyEvent(key: .escape, mods: Mods()), at: 0.3)
        _ = rt.frame(at: 0.3)
        #expect(rt.focusedKey == nil)
        #expect(!rt.state.field.focused)
        #expect(rt.state.exits == [.backward, .forward, .escape])

        rt.update { state, _ in state.redirect = true }
        _ = rt.frame(at: 0.4)
        #expect(rt.webTabEnter(backward: true, at: 0.4))
        #expect(tab(rt))
        #expect(rt.focusedKey == "first")
        #expect(rt.webPage.tabExit == nil)

        rt.update { state, _ in
            state.redirect = false
            state.retainFirst = true
        }
        _ = rt.frame(at: 0.5)
        #expect(tab(rt, backward: true))
        #expect(rt.focusedKey == "first")
        #expect(rt.webPage.tabExit == nil)
        #expect(rt.state.exits == [.backward, .forward, .escape, .forward, .backward])
    }
}
