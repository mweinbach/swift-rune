import Testing
@testable import Rune

@Suite("Automatic and explicit activation in roving groups")
struct FocusActivationTests {
    private struct State {
        var selected = "one"
        var pressed: [String] = []
    }

    @Test func tabsAndRadiosAllowManualActivation() {
        for role: ElementRole in [.tab, .radio] {
            for automatic in [true, false] {
                let rt = Runtime(state: State(), viewport: Vec2(320, 200)) { _, _ in
                    var strip: El<State> = row().sizeFull().focusGroup()
                        .role(role == .tab ? .tabList : .radiogroup)
                    if !automatic { strip = strip.noFocusFollows() }
                    return strip.children(["one", "two", "menu"].map { id in
                        el().key(id).role(id == "menu" ? .button : role).size(60, 24).focusable()
                            .onPress { $0.pressed.append(id) }
                    })
                }
                rt.update { _, tx in tx.focus("one") }
                _ = rt.frame(at: 0)
                #expect(rt.keyDown(KeyEvent(key: .arrowRight), at: 0.1))
                #expect(rt.focusedKey == "two")
                #expect(rt.state.pressed == (automatic ? ["two"] : []))
                if !automatic {
                    #expect(rt.keyDown(KeyEvent(key: role == .tab ? .enter : .space), at: 0.2))
                    _ = rt.keyUp(KeyEvent(key: role == .tab ? .enter : .space), at: 0.25)
                    #expect(rt.state.pressed == ["two"])
                }
                #expect(rt.keyDown(KeyEvent(key: .arrowRight), at: 0.3))
                #expect(rt.focusedKey == "menu")
                #expect(rt.state.pressed == ["two"])
            }
        }
    }

    @Test func callerSelectionSkipsManualItemsAndDoesNotStealTheirFocus() {
        let rt = Runtime(state: State(), viewport: Vec2(320, 200)) { state, _ in
            col().role(.list).sizeFull().focusGroup().focusFollows()
                .children(["one", "two", "three"].map { id in
                    let item: El<State> = el().key(id).role(.button).size(60, 24).focusable()
                        .focusSelected(id == state.selected).onPress { $0.pressed.append(id) }
                    return id == "two" ? item.noFocusFollows() : item
                })
        }
        rt.update { _, tx in tx.focus("one") }
        _ = rt.frame(at: 0)
        rt.update { s, _ in s.selected = "two" }
        _ = rt.frame(at: 0.1)
        #expect(rt.focusedKey == "one")
        #expect(rt.keyDown(KeyEvent(key: .arrowDown), at: 0.2))
        #expect(rt.focusedKey == "two")
        #expect(rt.state.pressed.isEmpty)
        rt.update { s, _ in s.selected = "three" }
        _ = rt.frame(at: 0.3)
        #expect(rt.focusedKey == "two")
        #expect(rt.keyDown(KeyEvent(key: .arrowDown), at: 0.4))
        #expect(rt.focusedKey == "three")
        #expect(rt.state.pressed == ["three"])
        let item: El<State> = el()
        #expect(item.focusFollows().noFocusFollows().focusActivation == false)
        #expect(item.noFocusFollows().focusFollows().focusActivation == true)
        #expect(item.focusActivation == nil)
    }
}
