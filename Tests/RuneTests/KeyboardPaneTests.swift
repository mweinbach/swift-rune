import Testing
@testable import Rune

@MainActor
@Suite("Pane and roving keyboard navigation")
struct KeyboardPaneTests {
    private struct State {
        var omit = false
        var keyLayer = false
        var trap = false
        var log: [String] = []
        var count = 0
    }

    @Test func f6CyclesEligibleLandmarksAndRemembersTheirLastTabStop() {
        let rt = Runtime(state: State(), viewport: Vec2(300, 300)) { state, _ in
            func control(_ name: String) -> El<State> { el().key(name).size(60, 24).focusable() }
            var nav: El<State> = row().key("nav").role(.navigation).size(220, 30).child(control("first"))
            if !state.omit { nav = nav.child(control("second")) }
            var page: El<State> = col().sizeFull()
                .child(nav)
                .child(col().role(.region).label(" \n").size(220, 30).child(control("unnamed")))
                .child(col().role(.main).size(220, 30).child(control("main")))
                .child(col().role(.form).size(220, 30).child(control("disabled").disabled()))
                .child(col().role(.search).size(220, 30).inert().child(control("excluded")))
                .child(col().role(.banner).size(220, 30).hidden().child(control("hidden")))
                .child(col().role(.region).label("Notes").size(220, 30).child(control("notes")))
            if state.keyLayer { page = page.keyLayer { _, _, _ in false } }
            if state.trap { page = page.modalTrap() }
            return page
        }
        rt.setFullKeyboardAccess(true)
        _ = rt.frame(at: 0)
        for (n, pair) in [(Key.f(6), "first"), (.tab, "second"), (.f(6), "main"),
                          (.f(6), "notes"), (.f(6), "second")].enumerated() {
            #expect(rt.keyDown(KeyEvent(key: pair.0), at: 0.01 * Double(n + 1)))
            #expect(rt.focusedKey == pair.1)
        }
        #expect(rt.keyDown(KeyEvent(key: .f(6), mods: Mods(shift: true)), at: 0.06))
        #expect(rt.focusedKey == "notes")
        #expect(!rt.keyDown(KeyEvent(key: .f(6), mods: Mods(ctrl: true)), at: 0.07))
        #expect(rt.focusedKey == "notes")
        rt.update { state, _ in state.omit = true }
        _ = rt.frame(at: 0.08)
        #expect(rt.keyDown(KeyEvent(key: .f(6)), at: 0.09))
        #expect(rt.focusedKey == "first")
        rt.update { state, _ in state.keyLayer = true }
        _ = rt.frame(at: 0.1)
        #expect(!rt.keyDown(KeyEvent(key: .f(6)), at: 0.11))
        #expect(rt.focusedKey == "first")
        rt.update { state, _ in state.trap = true; state.keyLayer = false }
        _ = rt.frame(at: 0.12)
        #expect(!rt.keyDown(KeyEvent(key: .f(6)), at: 0.13))
    }

    @Test func landmarkHistoryIsBoundedAndRefreshingAnEntryMovesItToTheFront() {
        var marks = FocusLandmarks()
        for i in 0..<16 { marks.remember("pane-\(i)", path: String(i)) }
        marks.remember("pane-0", path: "latest")
        marks.remember("pane-16", path: "16")
        #expect(marks.recent.count == 16)
        #expect(marks.recalled("pane-0") == "latest")
        #expect(marks.recalled("pane-1") == nil)
    }

    @Test func unicodePrefixMatchesWithoutLowercasingEntireLabels() {
        #expect(TypeSelect.lowerStartsWith("Alpha", "al"))
        #expect(TypeSelect.lowerStartsWith("alpha", "AL"))
        #expect(TypeSelect.lowerStartsWith("Éclair", "é"))
        #expect(TypeSelect.lowerStartsWith("İstanbul", "i"))
        #expect(TypeSelect.lowerStartsWith("İstanbul", "i\u{307}s"))
        #expect(TypeSelect.lowerStartsWith("Σίσυφος", "σ"))
        #expect(TypeSelect.lowerStartsWith("anything", ""))
        #expect(!TypeSelect.lowerStartsWith("beta", "al"))
        #expect(!TypeSelect.lowerStartsWith("a", "ab"))
        var selector = TypeSelect()
        let labels = ["Alaska", "Arizona", "Alabama", "Argentine"]
        #expect(selector.match(labels: labels, current: 0, query: "a", cycleSingleChar: true) == 1)
        #expect(selector.match(labels: labels, current: 2, query: "al", cycleSingleChar: false) == 0)
        #expect(selector.push("x", at: 1).cycleSingleChar)
        #expect(selector.push("X", at: 1.95).query == "x")
        #expect(selector.push("A", at: 3).query == "a")
    }

    @Test func arrowNavigationClearsTypeSelectAndFiresFocusCallbacksInOrder() {
        let names = ["Apple", "Apricot", "Birch", "Book"]
        let rt = Runtime(state: State(), viewport: Vec2(240, 120)) { _, _ in
            col().role(.tabList).focusGroup().sizeFull().children(names.map { name in
                el().key(name).role(.tab).label(name).size(180, 25).focusable()
                    .onFocusChange { state, active, _ in state.log.append("\(name) \(active)") }
            })
        }
        rt.update { _, tx in tx.focus("Apple") }
        _ = rt.frame(at: 0)
        #expect(rt.keyDown(KeyEvent(key: .text("a")), at: 0.01))
        #expect(rt.focusedKey == "Apricot")
        #expect(rt.keyDown(KeyEvent(key: .arrowRight), at: 0.02))
        #expect(rt.focusedKey == "Birch")
        #expect(Array(rt.state.log.suffix(2)) == ["Apricot false", "Birch true"])
        #expect(rt.keyDown(KeyEvent(key: .text("b")), at: 0.03))
        #expect(rt.focusedKey == "Book")
        #expect(rt.keyDown(KeyEvent(key: .text("i")), at: 0.04))
        #expect(rt.focusedKey == "Birch")
    }

    @Test func pageJumpsUseMeasuredRowsAndAdvanceOverAnOversizeRow() {
        let heights: [Float] = [20, 20, 20, 7, 26, 160, 19, 20]
        let rt = Runtime(state: 0, viewport: Vec2(200, 70)) { _, _ in
            col().key("scroller").size(200, 70).scrollY()
                .child(col().key("choices").wFull().role(.listbox).focusGroup()
                    .children(heights.enumerated().map { i, h in
                        el().key("cell\(i)").size(190, h).focusable()
                    }))
        }
        rt.update { _, tx in tx.focus("cell0") }
        _ = rt.frame(at: 0)
        for (index, target) in [3, 4, 5, 6].enumerated() {
            #expect(rt.keyDown(KeyEvent(key: .pageDown), at: Double(index) + 0.1))
            _ = rt.frame(at: Double(index) + 0.2)
            #expect(rt.focusedKey == "cell\(target)")
        }
        #expect(rt.keyDown(KeyEvent(key: .pageUp), at: 4.1))
        #expect(rt.focusedKey == "cell5")
    }

    @Test func altDownOpensNonEditableComboboxOnceAndSwallowsRepeats() {
        let rt = Runtime(state: 0, viewport: Vec2(100, 40)) { _, _ in
            el().key("combo").role(.combobox).sizeFull().focusable().onPress { count in count += 1 }
        }
        rt.update { _, tx in tx.focus("combo") }
        _ = rt.frame(at: 0)
        let down = KeyEvent(key: .arrowDown, mods: Mods(alt: true))
        #expect(rt.keyDown(down, at: 0.1))
        #expect(rt.keyDown(down, isRepeat: true, at: 0.2))
        #expect(rt.state == 1)
    }

    @Test func focusCallbackMayRedirectOrPositionItsOwnViewport() {
        enum Mode: CaseIterable { case ordinary, offset, redirect, different }
        for mode in Mode.allCases {
            let rt = Runtime(state: mode, viewport: Vec2(300, 160)) { _, _ in
                let target: El<Mode> = el().key("target").size(180, 28).focusable()
                    .onFocusChange { state, on, tx in
                        guard on else { return }
                        switch state {
                        case .ordinary: break
                        case .offset: tx.scrollToY("primary", 10)
                        case .redirect: tx.focus("top")
                        case .different: tx.scrollToY("other", 15)
                        }
                    }
                return col().sizeFull()
                    .child(col().key("primary").size(240, 70).scrollY()
                        .child(el().key("top").size(180, 28).focusable())
                        .child(el().size(180, 180))
                        .child(target))
                    .child(col().key("other").size(240, 70).scrollY().child(el().size(180, 400)))
            }
            rt.setFullKeyboardAccess(true)
            rt.update { _, tx in tx.focus("top") }
            _ = rt.frame(at: 0)
            #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.01))
            _ = rt.frame(at: 0.02)
            _ = rt.frame(at: 0.8)
            let offset = rt.scrollOffset(forKey: "primary").y
            switch mode {
            case .ordinary, .different: #expect(offset > 100)
            case .offset: #expect(abs(offset - 10) < 0.1)
            case .redirect:
                #expect(rt.focusedKey == "top")
                #expect(offset == 0)
            }
        }
    }
}
