import Testing
@testable import Rune
@testable import RuneKnobs
import RuneMotion

@Suite("Knob panel offsets and menu state")
struct KnobDragAndMenusTests {
    private let bounds = KnobPanelBounds(layer: Vec2(1000, 700), panel: Vec2(300, 200))
    private var groups: [KnobGroup] {
        [
            KnobGroup("Surface", knobs: [
                Knob.float("weight", min: 0, max: 1, default: 0),
                Knob("gap", min: 0, max: 100, default: 8, label: "Écart", about: "Wide surface padding")
            ], under: "Appearance"),
            KnobGroup("Weight", knobs: [.choice("Weight blend", labels: ["Light", "Regular", "Bold"])],
                      under: "Type"),
            KnobGroup("Size", knobs: [.choice("Height", labels: ["XS", "S", "M", "L", "XL"], default: 2)])
        ]
    }

    @Test func panelMarginsKeepHeaderReachable() {
        typealias B = KnobPanelBounds
        #expect(B.clamped(Vec2(100, -100), to: bounds) == .zero)
        #expect(B.clamped(Vec2(-1000, 700), to: bounds) == Vec2(-676, 476))
        #expect(B.clamped(Vec2(-12, 15), to: bounds) == Vec2(-12, 15))
        let cases: [(Vec2, Vec2)] = [
            (Vec2(310, 150), Vec2(7, 0)), (Vec2(200, 20), Vec2(112, -12)),
            (Vec2(320, 40), Vec2(2, -8))
        ]
        for (layer, expected) in cases {
            let small = B(layer: layer, panel: bounds.panel)
            #expect(B.clamped(Vec2(-900, 800), to: small) == expected)
        }
        #expect(B.clamped(Vec2(.nan, -.infinity), to: nil) == .zero)
        #expect(B.clamped(Vec2(-100, .nan), to: .init(layer: .zero, panel: .zero)) == Vec2(-100, 0))
        #expect(B.sanitized(Vec2(-0.0, -0.0)).x.sign == .plus)
    }

    @Test func promotionIsOnceOnlyAndCancelRestoresBeforeResize() {
        let drag = KnobPanelDragController()
        let anchor = Vec2(-120, 60)
        let start = Vec2(-230, 60)
        #expect(drag.step(.down(clamped: anchor, before: start, bounds: bounds, menuOpen: false)) == .liveOnly(.zero))
        #expect(drag.step(.move(delta: Vec2(0, 4), pin: anchor, bounds: bounds)) == .liveOnly(nil))
        #expect(drag.step(.move(delta: Vec2(.nan, 10), pin: anchor, bounds: bounds)) == .liveOnly(nil))
        let move = Vec2(-35, 40)
        #expect(drag.step(.move(delta: move, pin: anchor, bounds: bounds)) == .promote(move))
        #expect(drag.live.get() == move)
        #expect(drag.step(.move(delta: Vec2(-5000, 1000), pin: anchor, bounds: bounds)) == .liveOnly(Vec2(-556, 416)))
        let smaller = KnobPanelBounds(layer: Vec2(504, 324), panel: bounds.panel)
        drag.syncLayout(pin: anchor, bounds: smaller)
        #expect(drag.live.get() == Vec2(-60, 40))
        #expect(drag.step(.up(delta: .zero, bounds: smaller, cancelled: true)) == .commit(start))
        #expect(drag.live.get() == .zero)
        #expect(drag.step(.up(delta: move, bounds: bounds, cancelled: false)) == .liveOnly(nil))
    }

    @Test func releaseBeforeRebuildAnchorsNextPressToLatestCommit() {
        let drag = KnobPanelDragController()
        let press = KnobPanelDragEvent.down(clamped: .zero, before: .zero, bounds: bounds, menuOpen: true)
        #expect(drag.step(press) == .promote(.zero))
        _ = drag.step(.move(delta: Vec2(-20, 10), pin: .zero, bounds: bounds))
        #expect(drag.step(.up(delta: Vec2(-50, 24), bounds: bounds, cancelled: false)) == .commit(Vec2(-50, 24)))
        _ = drag.step(press)
        #expect(drag.step(.up(delta: .zero, bounds: bounds, cancelled: false)) == .liveOnly(.zero))
        _ = drag.step(press)
        #expect(drag.step(.move(delta: Vec2(-10, 4), pin: .zero, bounds: bounds)) == .promote(Vec2(-60, 28)))
        #expect(drag.step(.up(delta: Vec2(.infinity, 0), bounds: bounds, cancelled: false)) == .commit(Vec2(-60, 28)))
        drag.syncLayout(pin: Vec2(-60, 28), bounds: bounds)
        #expect(drag.state == .idle(nil))
    }

    @Test func cloneDoesNotShareAnActiveDrag() {
        func requireSendable<T: Sendable>(_: T) {}
        var k = Knobs()
        k.show()
        requireSendable(k)
        let other = k.clone()
        _ = k.panelDrag.step(.down(clamped: .zero, before: .zero, bounds: bounds, menuOpen: false))
        _ = k.panelDrag.step(.move(delta: Vec2(-120, 100), pin: .zero, bounds: bounds))
        #expect(k == other)
        #expect(k.isDraggingPanel && !other.isDraggingPanel)
        #expect(k.panelOffset == Vec2(-120, 100))
        #expect(other.panelOffset == .zero)
        let inFlight = k.clone()
        k.resetPanelOffset()
        #expect(k.panelOffset == .zero)
        #expect(inFlight.panelOffset == Vec2(-120, 100))
    }

    @Test func searchOrdersGroupsBeforeRowsAndCombinesTerms() {
        let all = groups
        #expect(KnobTree.groupHits(all, query: "   ") == [.group(0), .group(1), .group(2)])
        #expect(KnobTree.groupHits(all, query: "\tWeight\n") == [.group(1), .knob(0, 0), .knob(1, 0)])
        #expect(KnobTree.groupHits(all, query: "APPEARANCE ÉCART") == [.knob(0, 1)])
        #expect(KnobTree.groupHits(all, query: "type  blend") == [.knob(1, 0)])
        #expect(KnobTree.groupHits(all, query: "surface") == [.group(0), .knob(0, 1)])
        #expect(KnobTree.groupHits(all, query: "Weight GAP").isEmpty)
        var k = Knobs()
        k.setQuery("wide Écart")
        #expect(KnobTree.rows(in: KnobTree.plan(knobs: k, groups: all)) == [.group(0), .knob(groupIndex: 0, knobIndex: 1)])
    }

    @Test func groupMenuReturnsFocusAndSelectsIndividualRows() {
        var k = Knobs()
        k.show()
        k.pick("Size")
        k.setQuery("unrelated side query")
        k.openGroups(groups, returnTo: "page-control")
        #expect(k.menu == .groups(cursor: 2, returnTo: "page-control"))
        let wrap = k.menuKey(groups, event: KeyEvent(key: .arrowDown))
        #expect(wrap.handled && wrap.scrollTo == "knobs-group-hit-0")
        #expect(k.hoverGroup == "Surface")
        k.filterGroups(groups, query: "surface gap")
        #expect(k.menu == .groups(cursor: 0, returnTo: "page-control"))
        let pick = k.menuKey(groups, event: KeyEvent(key: .enter))
        #expect(pick.handled && pick.scrollTo == "knobs-knob-1")
        #expect(k.group == "Surface")
        #expect(k.cursor == 1)
        #expect(!k.menuOpen && k.hoverGroup == nil)
        #expect(k.query == "unrelated side query")
        k.filterGroups(groups, query: "no matches")
        let absent = k.menuKey(groups, event: KeyEvent(key: .enter))
        #expect(absent.handled && !k.menuOpen)
        #expect(k.group == "Surface")
    }

    @Test func compositionKeepsNavigationWithTheInputMethod() {
        var k = Knobs()
        k.show()
        k.openGroups(groups)
        k.groupEdit.setPreedit("に")
        let before = k.menu
        for key in [Key.escape, .enter, .arrowUp, .arrowDown] {
            let handled = k.menuKey(groups, event: KeyEvent(key: key)).handled
            #expect(!handled)
            #expect(k.menu == before)
        }
        let escaped = RuneKnobs.key(&k, event: KeyEvent(key: .escape))
        #expect(!escaped && k.menuOpen)
        k.groupEdit.setPreedit("")
        let first = RuneKnobs.key(&k, event: KeyEvent(key: .escape))
        #expect(first && !k.menuOpen && k.open)
        let second = RuneKnobs.key(&k, event: KeyEvent(key: .escape))
        #expect(second && !k.open)
    }

    @Test func sideChoiceRequiresVisibleRowAndRespectsShift() {
        let all = groups
        var k = Knobs()
        k.show()
        k.pick("Weight")
        k.setFolded("Type", false)
        k.setAt(.knob(groupIndex: 1, knobIndex: 0), groups: all)
        let shift = KnobTree.handleKey(&k, groups: all, event: KeyEvent(key: .enter, mods: Mods(shift: true)))
        #expect(!shift && !k.menuOpen)
        for opener in [Key.enter, .text(" ")] {
            let opened = KnobTree.handleKey(&k, groups: all, event: KeyEvent(key: opener))
            #expect(opened && k.choiceOpen(group: "Weight", knob: "Weight blend"))
            let invalid = KnobTree.handleKey(&k, groups: all, event: KeyEvent(key: .text("9")))
            #expect(invalid && k.menuOpen)
            _ = KnobTree.handleKey(&k, groups: all, event: KeyEvent(key: .arrowUp))
            #expect(k.menu.cursor == 2)
            let chosen = KnobTree.handleKey(&k, groups: all, event: KeyEvent(key: .text(" ")))
            #expect(chosen && !k.menuOpen)
            #expect(k.get(all[1].knobs[0]) == 2)
            let undone = k.undo()
            #expect(undone && k.get(all[1].knobs[0]) == 0)
        }
        k.tab = "Appearance"
        let opened = k.openChoice(all, knob: "Weight blend")
        #expect(opened && k.tab == "Type" && k.unfolded.contains("Type"))
        k.setQuery("gap")
        k.pruneMenu(all, allowGroups: false, plan: KnobTree.plan(knobs: k, groups: all))
        #expect(!k.menuOpen)
    }

    @Test func globalBindingsUsePhysicalModifiersAndExcludeAltGr() {
        let mac = Mods(ctrl: true, alt: true)
        let other = Mods(shift: true, ctrl: true, alt: true, cmd: true)
        for platform in [KeyPlatform.mac, .windows, .linux] {
            let modifiers = platform == .mac ? mac : other
            let toggle = Mods(shift: platform != .mac, ctrl: true, alt: true, logo: platform == .mac)
            let altGr = KeyEvent(key: .command("k"), mods: Mods(ctrl: true, alt: true))
            let previous = KeyEvent(key: .text(platform == .mac ? "[" : "{"), mods: modifiers)
            let next = KeyEvent(key: .text(platform == .mac ? "]" : "}"), mods: modifiers)
            #expect(RuneKnobs.keybind().matches(KeyEvent(key: .command("k"), mods: toggle), on: platform))
            #expect(!RuneKnobs.keybind().matches(altGr, on: platform))
            #expect(RuneKnobs.prevGroupKeybind().matches(previous, on: platform))
            #expect(RuneKnobs.nextGroupKeybind().matches(next, on: platform))
            #expect(RuneKnobs.keybind().label(on: platform) == (platform == .mac ? "⌃⌥⌘K" : "Ctrl+Alt+Shift+K"))
        }
        var k = Knobs(), tx = Tx()
        k.show()
        k.pick("Surface")
        k.openGroups(groups)
        let prev = KeyEvent(key: .text("["), mods: KeyPlatform.current == .mac ? mac : other)
        tx.keyModifierStateValue = .init().withAltGraph(true)
        let rejected = RuneKnobs.keyGroups(&k, groups: groups, event: prev, tx: &tx)
        #expect(!rejected && k.groupsOpen && k.group == "Surface")
        tx.keyModifierStateValue = .init()
        let moved = RuneKnobs.keyGroups(&k, groups: groups, event: prev, tx: &tx)
        #expect(moved && !k.menuOpen && k.group == "Size")
    }

    @Test func boundedUndoAndSparsePresetsUseDescriptorDefaults() {
        let first = Knob.float("A", min: 0, max: 1000, default: 0)
        let second = Knob.float("B", min: 0, max: 1000, default: 7)
        let group = KnobGroup("g", knobs: [first, second], presets: [KnobPreset("one", values: ["A": 1])])
        var k = Knobs()
        for i in 1...350 { k.change(first, Float(i)) }
        #expect(k.undoStack.count == 100)
        #expect(k.undoStack.first?["A"] == 250)
        for _ in 0..<100 { _ = k.undo() }
        #expect(!k.canUndo && k.get(first) == 250)
        _ = k.redo()
        k.change(second, 42)
        #expect(k.drifted(group, name: "one"))
        k.apply(group, name: "one")
        #expect(!k.drifted(group, name: "one"))
        #expect(k.get(first) == 1 && k.get(second) == 7)
        #expect(k.preset(group, name: "one") == ["A": 1, "B": 7])
    }
}
