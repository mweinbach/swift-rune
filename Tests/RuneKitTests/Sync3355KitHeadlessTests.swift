import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Ports `crates/rune-kit/src/headless/headless_tests.rs` (upstream `1dcbb2c30`): composable
/// headless primitives (roving focus, floating placement, disclosure, controls, listbox, tabs,
/// popover, menu) and the newly public reusable utilities.
@MainActor
@Suite("Sync 3355 Kit Headless Primitives (upstream 1dcbb2c30)")
struct Sync3355KitHeadlessTests {
    // MARK: - Helpers

    private func key(_ k: Key) -> KeyEvent { KeyEvent(key: k) }
    private func textKey(_ s: String) -> KeyEvent { KeyEvent(key: .text(s)) }

    /// A monotonically advancing test clock (upstream drives `rt.frame(1/60)` between events).
    final class Clock {
        var t: Double = 0
        func next() -> Double {
            t += 1.0 / 60.0
            return t
        }
    }

    private func settle<S>(_ rt: Runtime<S>, _ clock: Clock) {
        _ = rt.frame(at: clock.next())
        rt.settleAll()
        _ = rt.frame(at: clock.next())
    }

    private func pressKey<S>(_ rt: Runtime<S>, _ clock: Clock, _ k: Key) {
        _ = rt.keyDown(KeyEvent(key: k), at: clock.next())
        _ = rt.frame(at: clock.next())
    }

    private func pressText<S>(_ rt: Runtime<S>, _ clock: Clock, _ s: String) {
        _ = rt.keyDown(KeyEvent(key: .text(s)), at: clock.next())
        _ = rt.frame(at: clock.next())
    }

    private func focus<S>(_ rt: Runtime<S>, _ clock: Clock, _ k: String) {
        rt.update(at: clock.next()) { _, tx in tx.focus(k, focusVisible: true) }
        _ = rt.frame(at: clock.next())
    }

    private func click<S>(_ rt: Runtime<S>, _ clock: Clock, _ x: Float, _ y: Float) {
        rt.pointerDown(at: Vec2(x, y), at: clock.next())
        rt.pointerUp(at: Vec2(x, y), at: clock.next())
        _ = rt.frame(at: clock.next())
    }

    private func a11yTree<S>(_ rt: Runtime<S>) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON(pretty: false).utf8))
        return try #require(obj as? [String: Any])
    }

    private func findA11y(_ node: [String: Any], _ key: String) -> [String: Any]? {
        if let k = node["key"] as? String, k == key { return node }
        for child in (node["children"] as? [[String: Any]]) ?? [] {
            if let hit = findA11y(child, key) { return hit }
        }
        return nil
    }

    private func hasState(_ node: [String: Any], _ state: String) -> Bool {
        ((node["states"] as? [String]) ?? []).contains(state)
    }

    private func findEl<S>(_ rt: Runtime<S>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "missing element keyed \(key)")
    }

    // MARK: - Roving focus

    @Test("roving_focus_arrows_home_end_page_wrap_clamp_and_disabled_skip")
    func rovingFocusArrowsHomeEndPageWrapClampAndDisabledSkip() {
        let labels = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon"]
        let disabled = [false, true, false, true, false]
        var nav = ListNav.vertical().wrap(true).pageSize(2)
        func step(_ n: inout RovingFocus, _ k: Key, _ dis: [Bool]) -> RovingOutcome {
            n.handleKey(key(k), dir: .ltr, now: 0.0, len: 5, labelAt: { labels[$0] }, isDisabled: { dis[$0] })
        }

        // From nil, Down lands on first enabled (0), then skips disabled (1) -> 2, skips 3 -> 4, wraps -> 0.
        #expect(step(&nav, .arrowDown, disabled) == .moved(0))
        #expect(step(&nav, .arrowDown, disabled) == .moved(2))
        #expect(step(&nav, .arrowDown, disabled) == .moved(4))
        #expect(step(&nav, .arrowDown, disabled) == .moved(0))
        #expect(step(&nav, .arrowUp, disabled) == .moved(4))

        // Home / End skip disabled endpoints too.
        let endDisabled = [true, false, true, false, true]
        var clamped = RovingFocus.vertical().wrap(false).active(1)
        #expect(step(&clamped, .home, endDisabled) == .moved(1))
        #expect(step(&clamped, .end, endDisabled) == .moved(3))
        // Clamped at last enabled item (3) does not wrap.
        #expect(step(&clamped, .arrowDown, endDisabled) == .moved(3))

        // PageDown / PageUp jump and skip disabled targets.
        var paged = RovingFocus.vertical().pageSize(3).active(0)
        #expect(step(&paged, .pageDown, disabled) == .moved(4))
        #expect(step(&paged, .pageUp, disabled) == .moved(0))

        // All disabled returns ignored safely.
        var emptyEnabled = RovingFocus.vertical()
        #expect(step(&emptyEnabled, .arrowDown, [true, true, true, true, true]) == .ignored)
    }

    @Test("roving_focus_horizontal_rtl_typeahead_and_activation")
    func rovingFocusHorizontalRtlTypeaheadAndActivation() {
        let labels = ["Apple", "Apricot", "Banana", "Blueberry", "Cherry"]
        let disabled = [false, true, false, false, false]
        func handle(_ n: inout RovingFocus, _ ev: KeyEvent, _ dir: Direction, _ now: Double) -> RovingOutcome {
            n.handleKey(ev, dir: dir, now: now, len: 5, labelAt: { labels[$0] }, isDisabled: { disabled[$0] })
        }

        // Horizontal axis respects RTL.
        var horiz = RovingFocus.horizontal().active(0)
        #expect(handle(&horiz, key(.arrowRight), .ltr, 0.0) == .moved(2))
        #expect(handle(&horiz, key(.arrowLeft), .rtl, 0.0) == .moved(3))
        #expect(handle(&horiz, key(.arrowRight), .rtl, 0.0) == .moved(2))
        // Vertical arrows ignored on horizontal axis.
        #expect(handle(&horiz, key(.arrowDown), .ltr, 0.0) == .ignored)

        // Type-ahead skips disabled "Apricot" and cycles enabled "B" items; resets after pause.
        var ta = RovingFocus.vertical().spaceActivates(true)
        #expect(handle(&ta, textKey("a"), .ltr, 0.0) == .moved(0))
        #expect(handle(&ta, textKey("a"), .ltr, 0.2) == .moved(0))
        #expect(handle(&ta, textKey("b"), .ltr, 2.0) == .moved(2))
        #expect(handle(&ta, textKey("b"), .ltr, 2.2) == .moved(3))
        #expect(handle(&ta, textKey("bl"), .ltr, 4.0) == .moved(3))
        #expect(handle(&ta, key(.enter), .ltr, 4.1) == .activate(3))
        #expect(handle(&ta, textKey(" "), .ltr, 4.2) == .activate(3))
        #expect(handle(&ta, key(.escape), .ltr, 4.3) == .escape)
    }

    // MARK: - Floating placement

    @Test("floating_placement_matches_anchor_rect_flips_shifts_and_respects_flags")
    func floatingPlacementMatchesAnchorRectFlipsShiftsAndRespectsFlags() {
        let win: (Float, Float) = (400.0, 300.0)

        // Default FloatingPlacement matches PopoverAnchor.anchorRect.
        let trigger: [Float] = [20.0, 250.0, 60.0, 270.0]
        let res = FloatingPlacement(.bottomStart).gap(4.0).compute(trigger, size: (100.0, 80.0), window: win)
        #expect(res.rect == PopoverAnchor.anchorRect(trigger: trigger, size: (100.0, 80.0), placement: .bottomStart, gap: 4.0, window: win))
        #expect(res.flippedSide)
        #expect(res.side == RuneKit.Side.top)
        #expect(res.placement == .topStart)

        // Disabling flip keeps the bottom side even when near the bottom edge.
        let noFlip = FloatingPlacement(.bottomStart).gap(4.0).flip(false).compute(trigger, size: (100.0, 80.0), window: win)
        #expect(!noFlip.flippedSide)
        #expect(noFlip.side == RuneKit.Side.bottom)
        #expect(noFlip.rect[1] == 274.0)

        // Align-flip near the left edge: bottomEnd flips to bottomStart.
        let alignFlip = FloatingPlacement(.bottomEnd).gap(4.0).compute([10.0, 20.0, 30.0, 40.0], size: (100.0, 40.0), window: win)
        #expect(alignFlip.flippedAlign)
        #expect(alignFlip.align == RuneKit.Align.start)
        #expect(alignFlip.placement == .bottomStart)

        // Shift clamps a centered surface inside a custom margin.
        let shifted = FloatingPlacement(.bottom)
            .gap(4.0)
            .margin(12.0)
            .compute([370.0, 40.0, 395.0, 60.0], size: (100.0, 40.0), window: win)
        #expect(shifted.shifted)
        #expect(shifted.rect[2] == 388.0)

        // Custom boundary clamping + rounding.
        let bounded = FloatingPlacement(.rightStart)
            .gap(4.0)
            .round(true)
            .computeIn([380.4, 100.4, 480.4, 130.4], size: (200.0, 60.0), bounds: [100.0, 0.0, 500.0, 400.0])
        #expect(bounded.flippedSide)
        #expect(bounded.side == RuneKit.Side.left)
        #expect(bounded.rect[0].truncatingRemainder(dividingBy: 1) == 0.0)
        #expect(bounded.rect[1].truncatingRemainder(dividingBy: 1) == 0.0)
    }

    @Test("placement from_parts and opposite_side round-trip (overlay.rs, 1dcbb2c30)")
    func placementFromPartsAndOppositeSide() {
        let all: [Placement] = [.top, .topStart, .topEnd, .bottom, .bottomStart, .bottomEnd,
                                .left, .leftStart, .leftEnd, .right, .rightStart, .rightEnd]
        for p in all {
            let (side, align) = p.split()
            #expect(Placement.fromParts(side, align) == p)
            #expect(p.oppositeSide().oppositeSide() == p)
            #expect(p.oppositeSide().split().1 == align)
        }
        #expect(Placement.bottomStart.oppositeSide() == .topStart)
        #expect(Placement.rightEnd.oppositeSide() == .leftEnd)
    }

    // MARK: - Disclosure

    @Test("disclosure_state_machine_and_headless_disclosure_aria_and_keyboard")
    func disclosureStateMachineAndHeadlessDisclosure() throws {
        var st = DisclosureState()
        #expect(!st.isOpen)
        #expect(st.phase == .closed)
        #expect(Array(st.open()) == [.focusContent])
        #expect(st.isOpen)
        #expect(Array(st.open()) == [])
        #expect(Array(st.step(.outsidePress)) == [])
        #expect(!st.isOpen)
        #expect(Array(st.toggle()) == [.focusContent])
        #expect(Array(st.step(.escape)) == [.focusTrigger])
        #expect(!st.isOpen)

        struct App {
            var open = false
            var disabled = false
        }

        let clock = Clock()
        let rt = Runtime(state: App(), viewport: Vec2(240, 160), pixelScale: 1.0, systemDark: true) { s, _ in
            col().p(12.0).child(
                Headless.Disclosure<App>("faq", open: s.open)
                    .label("Details")
                    .disabled(s.disabled)
                    .triggerWith { open in row().size(120.0, 28.0).child(text(open ? "Hide" : "Show")) }
                    .contentWith { col().size(120.0, 40.0).child(text("Body copy")) }
                    .onToggle { s in s.open.toggle() }
                    .build()
            )
        }
        settle(rt, clock)

        let tree = try a11yTree(rt)
        let trig = try #require(findA11y(tree, "faq-trigger"), "trigger node")
        #expect(trig["role"] as? String == "button")
        #expect(hasState(trig, "collapsed"))
        #expect(findA11y(tree, "faq-content") == nil)

        // Focus trigger and toggle with Enter, then Space.
        focus(rt, clock, "faq-trigger")
        pressKey(rt, clock, .enter)
        #expect(rt.state.open)

        let tree2 = try a11yTree(rt)
        let trig2 = try #require(findA11y(tree2, "faq-trigger"), "open trigger")
        let content = try #require(findA11y(tree2, "faq-content"), "open content")
        #expect(hasState(trig2, "expanded"))
        #expect(trig2["controls"] as? [String] == ["faq-content"])
        #expect(content["role"] as? String == "region")

        pressText(rt, clock, " ")
        #expect(!rt.state.open)

        // Disabled suppresses toggle.
        rt.update(at: clock.next()) { s, _ in s.disabled = true }
        settle(rt, clock)
        let r = try findEl(rt, "faq-trigger").rect
        click(rt, clock, r[0] + 5.0, r[1] + 5.0)
        #expect(!rt.state.open)
    }

    // MARK: - Controls

    @Test("headless_button_toggle_switch_and_checkbox_aria_and_keyboard")
    func headlessButtonToggleSwitchAndCheckbox() throws {
        struct App {
            var clicks = 0
            var pressed = false
            var switched = false
            var checked = false
            var indeterminate = true
            var disabledClicks = 0
        }

        let clock = Clock()
        let rt = Runtime(state: App(), viewport: Vec2(240, 220), pixelScale: 1.0, systemDark: true) { s, _ in
            col()
                .p(10.0)
                .gap(6.0)
                .child(
                    Headless.Button<App>(el().key("h-btn").size(80.0, 24.0).child(text("Run")))
                        .label("Run action")
                        .hasPopup(.menu)
                        .expanded(false)
                        .onPress { s in s.clicks += 1 }
                        .build()
                )
                .child(
                    Headless.Button<App>(el().key("h-aria-dis").size(80.0, 24.0).child(text("Pending")))
                        .label("Pending")
                        .ariaDisabled(true)
                        .onPress { s in s.disabledClicks += 1 }
                        .build()
                )
                .child(
                    Headless.Toggle<App>(s.pressed, el().key("h-toggle").size(80.0, 24.0).child(text("Bold")))
                        .label("Bold")
                        .onToggle { s in s.pressed.toggle() }
                        .build()
                )
                .child(
                    Headless.Switch<App>(s.switched, el().key("h-switch").size(80.0, 24.0).child(text("Auto")))
                        .label("Auto save")
                        .onToggle { s in s.switched.toggle() }
                        .build()
                )
                .child(
                    Headless.Checkbox<App>(s.checked, el().key("h-check").size(80.0, 24.0).child(text("All")))
                        .label("Select all")
                        .indeterminate(s.indeterminate)
                        .onToggle { s in
                            s.indeterminate = false
                            s.checked.toggle()
                        }
                        .build()
                )
        }
        settle(rt, clock)

        let tree = try a11yTree(rt)
        let btn = try #require(findA11y(tree, "h-btn"))
        #expect(btn["role"] as? String == "button")
        #expect(btn["hasPopup"] as? String == "menu")
        #expect(hasState(btn, "collapsed"))

        let tog = try #require(findA11y(tree, "h-toggle"))
        #expect(tog["role"] as? String == "button")
        #expect(hasState(tog, "unchecked"))

        let sw = try #require(findA11y(tree, "h-switch"))
        #expect(sw["role"] as? String == "switch")
        #expect(hasState(sw, "unchecked"))

        let cb = try #require(findA11y(tree, "h-check"))
        #expect(cb["role"] as? String == "checkbox")
        #expect(hasState(cb, "mixed"))

        let ariaDis = try #require(findA11y(tree, "h-aria-dis"))
        #expect(hasState(ariaDis, "disabled"))

        // Keyboard activation on Button (Enter), Toggle (Space), Switch (Enter), Checkbox (Space).
        focus(rt, clock, "h-btn")
        pressKey(rt, clock, .enter)
        #expect(rt.state.clicks == 1)

        focus(rt, clock, "h-toggle")
        pressText(rt, clock, " ")
        #expect(rt.state.pressed)

        focus(rt, clock, "h-switch")
        pressKey(rt, clock, .enter)
        #expect(rt.state.switched)

        focus(rt, clock, "h-check")
        pressText(rt, clock, " ")
        #expect(rt.state.checked && !rt.state.indeterminate)

        // ariaDisabled stays focusable but ignores Space/Enter.
        focus(rt, clock, "h-aria-dis")
        pressText(rt, clock, " ")
        pressKey(rt, clock, .enter)
        #expect(rt.state.disabledClicks == 0)

        let tree2 = try a11yTree(rt)
        #expect(hasState(try #require(findA11y(tree2, "h-toggle")), "checked"))
        #expect(hasState(try #require(findA11y(tree2, "h-switch")), "checked"))
        #expect(hasState(try #require(findA11y(tree2, "h-check")), "checked"))
    }

    // MARK: - Listbox

    @Test("headless_listbox_keyboard_roving_disabled_skip_typeahead_and_aria")
    func headlessListboxKeyboardRoving() throws {
        struct App {
            var active: Int? = 0
            var chosen: String?
            var escaped = false
        }

        let clock = Clock()
        let rt = Runtime(state: App(), viewport: Vec2(240, 200), pixelScale: 1.0, systemDark: true) { s, _ in
            col().p(12.0).child(
                Headless.Listbox<App>("fruits")
                    .label("Fruits")
                    .active(s.active)
                    .multiselectable(true)
                    .item(Headless.ListboxItem("apple", "Apple").selected(s.chosen == "apple"))
                    .item(Headless.ListboxItem("apricot", "Apricot").disabled(true))
                    .item(Headless.ListboxItem("banana", "Banana").selected(s.chosen == "banana"))
                    .item(Headless.ListboxItem("cherry", "Cherry").selected(s.chosen == "cherry"))
                    .renderItem { st in
                        row()
                            .size(140.0, 24.0)
                            .bg(st.active ? Color(r: 0.2, g: 0.4, b: 0.8, a: 1.0) : .transparent)
                            .child(text(st.label))
                    }
                    .onActive { s, idx in s.active = idx }
                    .onChoose { s, idx, id in
                        s.active = idx
                        s.chosen = id
                    }
                    .onEscape { s, _ in s.escaped = true }
                    .build()
            )
        }
        settle(rt, clock)

        let tree = try a11yTree(rt)
        let list = try #require(findA11y(tree, "fruits"))
        #expect(list["role"] as? String == "listbox")
        #expect(list["orientation"] as? String == "vertical")
        #expect(hasState(list, "multiselectable"))
        #expect(list["activeDescendant"] as? String == "fruits-item-0")
        #expect(findA11y(tree, "fruits-item-0")?["role"] as? String == "option")
        #expect(hasState(try #require(findA11y(tree, "fruits-item-1")), "disabled"))

        focus(rt, clock, "fruits-item-0")

        // ArrowDown from 0 skips disabled 1 -> 2 ("Banana").
        pressKey(rt, clock, .arrowDown)
        #expect(rt.state.active == 2)

        // Type "c" jumps to 3 ("Cherry"), Enter chooses it.
        pressText(rt, clock, "c")
        #expect(rt.state.active == 3)
        pressKey(rt, clock, .enter)
        #expect(rt.state.chosen == "cherry")

        // Home jumps to 0, Escape fires the callback.
        pressKey(rt, clock, .home)
        #expect(rt.state.active == 0)
        pressKey(rt, clock, .escape)
        #expect(rt.state.escaped)
    }

    // MARK: - Tabs

    @Test("headless_tabs_automatic_and_manual_activation_with_disabled_skip")
    func headlessTabsAutomaticAndManualActivation() throws {
        struct App {
            var selected: Int
            var activation: Headless.TabActivation
        }

        func makeRuntime(_ app: App) -> Runtime<App> {
            Runtime(state: app, viewport: Vec2(300, 160), pixelScale: 1.0, systemDark: true) { s, _ in
                col().p(12.0).child(
                    Headless.Tabs<App>("settings")
                        .label("Settings sections")
                        .activation(s.activation)
                        .selected(s.selected)
                        .tab(Headless.TabItem("general", "General").panel(col().size(200.0, 40.0).child(text("General panel"))))
                        .tab(Headless.TabItem("billing", "Billing").disabled(true).panel(col().child(text("Billing panel"))))
                        .tab(Headless.TabItem("security", "Security").panel(col().size(200.0, 40.0).child(text("Security panel"))))
                        .renderTab { st in row().size(70.0, 24.0).child(text(st.label)) }
                        .onSelect { s, idx, _ in s.selected = idx }
                        .build()
                )
            }
        }

        // Automatic mode: Right skips disabled tab 1 and selects tab 2 immediately.
        let clock = Clock()
        let autoRt = makeRuntime(App(selected: 0, activation: .automatic))
        settle(autoRt, clock)
        let tree = try a11yTree(autoRt)
        #expect(findA11y(tree, "settings-tablist")?["role"] as? String == "tablist")
        let tab0 = try #require(findA11y(tree, "settings-tab-0"))
        #expect(tab0["role"] as? String == "tab")
        #expect(hasState(tab0, "selected"))
        #expect(tab0["controls"] as? [String] == ["settings-panel-0"])
        // TODO(core API): upstream reads "tab-panel"; Swift `ElementRole` has no `tabPanel` case yet.
        #expect(findA11y(tree, "settings-panel-0") != nil)

        focus(autoRt, clock, "settings-tab-0")
        pressKey(autoRt, clock, .arrowRight)
        #expect(autoRt.state.selected == 2)
        #expect(findA11y(try a11yTree(autoRt), "settings-panel-2") != nil)

        // Manual mode: Right moves focus to tab 2 without changing selection until Enter.
        let manualRt = makeRuntime(App(selected: 0, activation: .manual))
        settle(manualRt, clock)
        focus(manualRt, clock, "settings-tab-0")
        pressKey(manualRt, clock, .arrowRight)
        #expect(manualRt.state.selected == 0, "manual mode moves focus without selecting")
        pressKey(manualRt, clock, .enter)
        #expect(manualRt.state.selected == 2, "Enter selects focused tab in manual mode")
    }

    // MARK: - Popover

    @Test("headless_popover_mounts_anchored_surface_and_dismisses_on_escape_and_outside_press")
    func headlessPopoverMountsAnchoredSurfaceAndDismisses() throws {
        struct App {
            var open = false
            var modal = true
        }

        let clock = Clock()
        let rt = Runtime(state: App(), viewport: Vec2(400, 300), pixelScale: 1.0, systemDark: true) { s, _ in
            var layer: [El<App>] = []
            let triggerBtn = Headless.Button<App>(el().key("pop-btn").size(80.0, 28.0).child(text("Open")))
                .label("Open popover")
                .onPress { s in s.open.toggle() }
                .build()
            let trigger = Headless.Popover<App>("custom")
                .trigger(triggerBtn)
                .open(s.open)
                .modal(s.modal)
                .placement(.bottomStart)
                .gap(6.0)
                .label("Custom panel")
                .contentWith { col().size(120.0, 60.0).child(text("Custom surface")) }
                .onClose { s in s.open = false }
                .build(layer: &layer)
            return root(col().p(24.0).child(trigger), layer)
        }
        settle(rt, clock)
        #expect(hasState(try #require(findA11y(try a11yTree(rt), "pop-btn")), "collapsed"))

        // Open the modal popover via a trigger click.
        let r = try findEl(rt, "pop-btn").rect
        click(rt, clock, r[0] + 10.0, r[1] + 10.0)
        settle(rt, clock)
        #expect(rt.state.open)

        let tree = try a11yTree(rt)
        let contentNode = try #require(findA11y(tree, "custom-content"), "popover content mounted")
        #expect(contentNode["role"] as? String == "dialog")
        #expect(hasState(contentNode, "modal"))

        let triggerRect = try findEl(rt, "custom-trigger").rect
        let panelRect = try findEl(rt, "custom-content").rect
        #expect(panelRect[1] >= triggerRect[1] + triggerRect[3] + 5.5, "anchored below trigger: \(panelRect) vs \(triggerRect)")

        // Escape dismisses the modal popover.
        pressKey(rt, clock, .escape)
        #expect(!rt.state.open)

        // A non-modal popover keeps the trigger visible in a11y with expanded + controls, and
        // still dismisses on Escape and outside press.
        rt.update(at: clock.next()) { s, _ in
            s.modal = false
            s.open = true
        }
        settle(rt, clock)
        let nonModalTree = try a11yTree(rt)
        let trigOpen = try #require(findA11y(nonModalTree, "pop-btn"), "non-modal trigger visible")
        #expect(hasState(trigOpen, "expanded"))
        #expect(trigOpen["controls"] as? [String] == ["custom-content"])
        pressKey(rt, clock, .escape)
        #expect(!rt.state.open)

        // Reopen and dismiss via an outside press on the scrim.
        rt.update(at: clock.next()) { s, _ in s.open = true }
        settle(rt, clock)
        click(rt, clock, 360.0, 260.0)
        #expect(!rt.state.open)
    }

    // MARK: - Menu + vertical tabs

    @Test("headless_menu_anchored_and_vertical_tabs_parts")
    func headlessMenuAnchoredAndVerticalTabsParts() throws {
        struct App {
            var open = true
            var chosen: String?
            var tab = 0
        }

        let clock = Clock()
        let rt = Runtime(state: App(), viewport: Vec2(320, 260), pixelScale: 1.0, systemDark: true) { s, _ in
            var layer: [El<App>] = []
            let trigger = Headless.Button<App>(el().key("menu-btn").size(80.0, 24.0).child(text("Actions")))
                .label("Actions")
                .onPress { s in s.open.toggle() }
                .build()
            let anchoredMenu = Headless.Menu<App>("act")
                .label("Row actions")
                .trigger(trigger)
                .open(s.open)
                .item(Headless.MenuItem("edit", "Edit"))
                .item(Headless.MenuItem("delete", "Delete").disabled(true))
                .item(Headless.MenuItem("share", "Share"))
                .renderItem { st in row().size(120.0, 24.0).child(text(st.label)) }
                .onChoose { s, _, id in
                    s.chosen = id
                    s.open = false
                }
                .onClose { s in s.open = false }
                .buildAnchored(layer: &layer)

            let (tablist, panel) = Headless.Tabs<App>("vtabs")
                .orientation(.vertical)
                .selected(s.tab)
                .tab(Headless.TabItem("a", "One").panel(el().size(100.0, 30.0).child(text("P1"))))
                .tab(Headless.TabItem("b", "Two").panel(el().size(100.0, 30.0).child(text("P2"))))
                .renderTab { st in row().size(60.0, 24.0).child(text(st.label)) }
                .onSelect { s, idx, _ in s.tab = idx }
                .buildParts()

            var body: El<App> = col().p(16.0).gap(8.0).child(anchoredMenu).child(tablist)
            if let panel { body = body.child(panel) }
            return root(body, layer)
        }
        settle(rt, clock)

        let tree = try a11yTree(rt)
        #expect(findA11y(tree, "act-content")?["role"] as? String == "menu")
        #expect(findA11y(tree, "act-content-item-0")?["role"] as? String == "menuitem")

        // Focus the first item; Down skips disabled "delete" -> "share"; Enter chooses & closes.
        focus(rt, clock, "act-content-item-0")
        pressKey(rt, clock, .arrowDown)
        pressKey(rt, clock, .enter)
        #expect(rt.state.chosen == "share")
        #expect(!rt.state.open)

        // Once the modal menu closes, vertical tabs are active in the a11y tree and respond to Down.
        settle(rt, clock)
        #expect(findA11y(try a11yTree(rt), "vtabs-tablist")?["orientation"] as? String == "vertical")
        focus(rt, clock, "vtabs-tab-0")
        pressKey(rt, clock, .arrowDown)
        #expect(rt.state.tab == 1)
    }

    // MARK: - Public reusable utilities

    @Test("public_reusable_utilities_work_together_for_custom_controls")
    func publicReusableUtilitiesWorkTogether() {
        let k = Kit.neutral(dark: true)
        let skin = ButtonSkin.forVariant(k, .primary)
        var acts = Acts<Int>()
        #expect(acts.isEmpty)
        acts.press { _ in }
        #expect(!acts.isEmpty)

        let custom: El<Int> = skin.paint(k, el().size(80.0, 28.0), .rest, interactive: true)
        let decorated = k.disabledDim(k.focusRingState(custom, 2.0, 2.0, false), false)
        _ = acts.apply(decorated, enabled: true)

        let blended = over(k.c.hover, k.c.bgBase)
        #expect(blended.a >= k.c.bgBase.a)
        let pOver = pressOver(k.c.hover, k.c.pressed)
        #expect((0.0...1.0).contains(pOver.a))

        var grip = Grip<Int>()
        #expect(grip.press(42, at: Vec2(0, 0)) == nil)
        #expect(grip.isHeld)
        #expect(grip.release() == 42)
    }

    @Test("button_skin ring is a separate inset shadow and outline keeps fractional width (actions.rs)")
    func buttonSkinRingIsSeparateInsetShadow() {
        let k = Kit.neutral(dark: true)
        let outline = ButtonSkin.forVariant(k, .outline)
        #expect(outline.ring?.0 == 1.0)
        #expect(outline.ring?.1 == k.c.borderMuted)
        let loading = ButtonSkin.forVariant(k, .loading)
        #expect(loading.ring?.0 == 0.5)
        #expect(loading.disabledOpacity == 1.0)
        #expect(ButtonSkin.forVariant(k, .neutral).ring == nil)
    }

    // MARK: - list_nav.rs tests (now public)

    @Test("page_size_leaves_one_context_row_and_at_least_one")
    func pageSizeLeavesOneContextRow() {
        #expect(KitListNav.pageSize(viewport: 0.0, rowHeight: 28.0) == 1)
        #expect(KitListNav.pageSize(viewport: 28.0, rowHeight: 28.0) == 1)
        #expect(KitListNav.pageSize(viewport: 192.0, rowHeight: 28.0) == 5)
        #expect(KitListNav.pageSize(viewport: 300.0, rowHeight: 28.0) == 9)
    }

    @Test("nav_step_clamps_or_wraps_as_configured")
    func navStepClampsOrWraps() {
        #expect(NavStep.up.target(at: nil, len: 0, wrap: false) == nil)
        #expect(NavStep.up.target(at: nil, len: 5, wrap: false) == 4)
        #expect(NavStep.up.target(at: 0, len: 5, wrap: false) == 0)
        #expect(NavStep.up.target(at: 0, len: 5, wrap: true) == 4)
        #expect(NavStep.down.target(at: nil, len: 5, wrap: false) == 0)
        #expect(NavStep.down.target(at: 4, len: 5, wrap: false) == 4)
        #expect(NavStep.down.target(at: 4, len: 5, wrap: true) == 0)
        #expect(NavStep.home.target(at: 3, len: 5, wrap: true) == 0)
        #expect(NavStep.end.target(at: 1, len: 5, wrap: true) == 4)
        #expect(NavStep.pageDown(4).target(at: 2, len: 5, wrap: true) == 4)
        #expect(NavStep.pageDown(4).target(at: nil, len: 5, wrap: false) == 0)
        #expect(NavStep.pageUp(4).target(at: 2, len: 5, wrap: true) == 0)
    }

    @Test("list_policy_handles_shift_cmd_a_space_and_modifier_guards")
    func listPolicyHandlesShiftCmdASpaceAndModifierGuards() {
        let multi = NavPolicy.list(multiSelect: true).spaceActivates()
        let plain = Mods()
        let shift = Mods(shift: true)
        let cmd = Mods(cmd: true)
        let alt = Mods(alt: true)

        #expect(multi.decode(KeyEvent(key: .arrowDown, mods: shift), page: 5) == .move(step: .down, extend: true))
        #expect(multi.decode(KeyEvent(key: .command("a"), mods: cmd), page: 5) == .selectAll)
        #expect(NavPolicy.list(multiSelect: false).decode(KeyEvent(key: .command("a"), mods: cmd), page: 5) == nil)
        #expect(multi.decode(KeyEvent(key: .text(" "), mods: plain), page: 5) == .activate)
        #expect(NavPolicy.list(multiSelect: false).decode(KeyEvent(key: .text(" "), mods: plain), page: 5) == nil)
        #expect(multi.decode(KeyEvent(key: .arrowDown, mods: alt), page: 5) == nil)
        #expect(multi.decode(KeyEvent(key: .escape, mods: plain), page: 5) == .escape)
    }

    @Test("type_ahead step accumulates, pauses and resets (list_nav.rs TypeAhead::reset)")
    func typeAheadStepAccumulatesPausesAndResets() {
        var ta = TypeAhead()
        #expect(ta.step("A", now: 0.0) == "a")
        #expect(ta.step("b", now: 0.5) == "ab")
        #expect(ta.step("c", now: 2.0) == "c")
        ta.reset()
        #expect(ta == .idle)
        #expect(KitListNav.typeSelect(prefix: "b", at: nil, len: 3, labelAt: { ["Apple", "Banana", "Cherry"][$0] }) == 1)
    }
}
