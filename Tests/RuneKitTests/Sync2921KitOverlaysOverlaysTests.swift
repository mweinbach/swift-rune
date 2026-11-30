import Foundation
import Testing
@testable import RuneKit
@testable import Rune

@MainActor
@Suite("Sync 2921 Wave 3B Overlays, HoverCard, Menu, Popover, Select, Dialog, Combobox & PopupMenu Tests")
struct Sync2921KitOverlaysOverlaysTests {

    private func settle<S>(_ rt: Runtime<S>, steps: Int = 30, dt: Double = 1.0 / 60.0) {
        rt.frame(at: 0.0)
        var t = 0.0
        for _ in 0..<steps {
            t += dt
            rt.frame(at: t)
        }
    }

    private func el<S>(_ rt: Runtime<S>, _ key: String) -> ElementInfo? {
        rt.elements().first { !$0.exiting && $0.key == key }
    }

    private func elUnder<S>(_ rt: Runtime<S>, rootKey: String, key: String) -> ElementInfo? {
        guard let rootEl = el(rt, rootKey) else { return nil }
        let prefix = rootEl.path + "/"
        return rt.elements().first { !$0.exiting && $0.key == key && $0.path.hasPrefix(prefix) }
    }

    // MARK: - 1. Placements, PopoverAnchor, TooltipStyle & Popover (#1370, #1491, #1585, #1906)

    @Test("All 12 Placement variants split cleanly and LeftStart/LeftEnd/RightEnd align and flip")
    func twelvePlacementsAndAnchorRect() {
        let cases: [(Placement, RuneKit.Side, RuneKit.Align, Vec2)] = [
            (.top, .top, .center, Vec2(0.5, 1.0)),
            (.topStart, .top, .start, Vec2(0.0, 1.0)),
            (.topEnd, .top, .end, Vec2(1.0, 1.0)),
            (.bottom, .bottom, .center, Vec2(0.5, 0.0)),
            (.bottomStart, .bottom, .start, Vec2(0.0, 0.0)),
            (.bottomEnd, .bottom, .end, Vec2(1.0, 0.0)),
            (.left, .left, .center, Vec2(1.0, 0.5)),
            (.leftStart, .left, .start, Vec2(1.0, 0.0)),
            (.leftEnd, .left, .end, Vec2(1.0, 1.0)),
            (.right, .right, .center, Vec2(0.0, 0.5)),
            (.rightStart, .right, .start, Vec2(0.0, 0.0)),
            (.rightEnd, .right, .end, Vec2(0.0, 1.0)),
        ]
        for (p, s, a, origin) in cases {
            let split = p.split()
            #expect(split.0 == s && split.1 == a)
            #expect(PopoverAnchor.anchorOrigin(side: s, align: a) == origin)
            #expect(Placement.from(side: s, align: a) == p)
        }

        let win: (Float, Float) = (400, 300)
        let trigger: [Float] = [180, 120, 220, 150]
        #expect(PopoverAnchor.anchorRect(trigger: trigger, size: (80, 50), placement: .leftStart, gap: 4, window: win) == [96, 120, 176, 170])
        #expect(PopoverAnchor.anchorRect(trigger: trigger, size: (80, 50), placement: .leftEnd, gap: 4, window: win) == [96, 100, 176, 150])
        #expect(PopoverAnchor.anchorRect(trigger: trigger, size: (80, 50), placement: .rightEnd, gap: 4, window: win) == [224, 100, 304, 150])
        // Near left edge, LeftStart flips right while keeping top alignment.
        #expect(PopoverAnchor.anchorRect(trigger: [20, 120, 60, 150], size: (80, 50), placement: .leftStart, gap: 4, window: win) == [64, 120, 144, 170])
        // Near top edge, RightEnd flips vertical alignment to Start.
        #expect(PopoverAnchor.anchorRect(trigger: [40, 12, 80, 32], size: (80, 50), placement: .rightEnd, gap: 4, window: win) == [84, 12, 164, 62])
    }

    @Test("TooltipStyle compact/large sit on 13/24 line with tabular numerals while standard clears line (#1370)")
    func tooltipStyleLineAndTabular() {
        let k = Kit.neutral(dark: true)
        let compact = TooltipStyle.fromKit(k, .compact)
        let large = TooltipStyle.fromKit(k, .large)
        let standard = TooltipStyle.fromKit(k, .standard)

        #expect(compact.line != nil)
        #expect(compact.line?.size == 13.0 && compact.line?.lineHeight == 24.0)
        #expect(compact.fontValue.features.contains("tnum"))
        #expect(large.line != nil)
        #expect(large.fontValue.features.contains("tnum"))
        #expect(standard.line == nil)

        let compactLook = compact.helpLook()
        let standardLook = standard.helpLook()
        #expect(compactLook.gapBelow > standardLook.gapBelow)
        #expect(compactLook.gapOver == 4.0)
        #expect(compactLook.key.font.features.contains("tnum"))
    }

    @Test("Popover truncates long title keeping close button inside and wraps long descriptions (#1491, #1585)")
    func popoverTruncatesLongTitleAndWrapsDescription() throws {
        let longTitle = "#2 response body · \"slideshow\": { \"author\": \"Yours Truly\", \"date\": \"date of publication\", \"title\": \"Sample Slide Show\" }"
        let longDesc = "Anyone with the link can view this workspace, comment on open threads, and inspect every shared revision."
        struct S { var open = true }
        let k = Kit.neutral(dark: true)

        let rt = Runtime(state: S(), viewport: Vec2(600, 400), systemDark: true) { s, cx in
            var layer: [El<S>] = []
            let trigger = Popover<S>("details")
                .trigger(Rune.el().key("t").w(50).h(20))
                .title(longTitle)
                .description(longDesc)
                .child(text("Body"))
                .open(s.open)
                .onClose { $0.open = false }
                .build(kit: k, layer: &layer, cx: cx)
            return RuneKit.root(col().p(40).child(trigger), layer)
        }
        settle(rt)

        let content = try #require(el(rt, "details-content"))
        let title = try #require(el(rt, "title"))
        let close = try #require(el(rt, "close"))
        let desc = try #require(rt.elements().first { !$0.exiting && $0.text == longDesc })
        let body = try #require(el(rt, "body"))

        #expect(abs(content.rect[2] - 320.0) < 0.5)
        #expect(close.rect[0] >= content.rect[0] && close.rect[0] + close.rect[2] <= content.rect[0] + content.rect[2] + 0.5)
        #expect(title.rect[2] > 0 && title.rect[0] + title.rect[2] <= close.rect[0] + 0.5)
        #expect(content.label == longTitle)

        #expect(desc.rect[0] >= content.rect[0] + 11.5 && desc.rect[0] + desc.rect[2] <= content.rect[0] + content.rect[2] - 11.5)
        #expect(desc.rect[3] >= 30.0, "long description must wrap onto multiple lines")
        #expect(body.rect[1] >= desc.rect[1] + desc.rect[3] - 0.5)
        #expect(
            body.rect[1] + body.rect[3] <= content.rect[1] + content.rect[3] + 0.5,
            "content=\(content.rect) desc=\(desc.rect) body=\(body.rect)"
        )
    }

    // MARK: - 2. HoverCard (hover_card.rs, #1906)

    @Test("HoverCard supports placement, gutter, min/max/fixed width, role, label, and onHoverTx (#1906)")
    func hoverCardFullParity() throws {
        struct S {
            var triggerOver = false
            var cardOver = false
            var events: [Bool] = []
            var clicks = 0
        }
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: S(), viewport: Vec2(640, 400), systemDark: true) { s, _ in
            var layer: [El<S>] = []
            let triggerEl: El<S> = Rune.el()
                .key("trig")
                .size(80, 30)
                .onHoverChange { st, over, _ in st.triggerOver = over }
            let open = s.triggerOver || s.cardOver
            let hc = HoverCard<S>("info")
                .trigger(triggerEl)
                .placement(.leftEnd)
                .gutter(8.0)
                .width(180.0)
                .role("dialog")
                .label("Details")
                .child(
                    col().gap(6).child(text("Summary")).child(
                        k.button(key: "inspect", "Inspect") { st, _ in st.clicks += 1 }
                    )
                )
                .open(open)
                .onHoverTx { st, over, tx in
                    st.cardOver = over
                    st.events.append(over)
                    if over {
                        tx.focus("inspect", focusVisible: true)
                    }
                }
                .build(kit: k, layer: &layer)
            return RuneKit.root(Rune.el().wFull().hFull().child(Rune.el().absolute(x: 240, y: 140).w(80).child(hc)), layer)
        }
        settle(rt)
        #expect(el(rt, "info-card") == nil)

        // Hover trigger -> card opens to left-end with 8pt gutter and 180pt fixed width.
        let trig = try #require(el(rt, "trig")).rect
        rt.pointerMove(to: Vec2(trig[0] + 10, trig[1] + 10), at: 1.0)
        for i in 1...30 { rt.frame(at: 1.0 + Double(i) / 60.0) }
        #expect(rt.state.triggerOver)

        let card = try #require(el(rt, "info-card"))
        let tWrap = try #require(el(rt, "info-trigger")).rect
        #expect(abs(card.rect[2] - 180.0) < 0.5)
        #expect(abs((card.rect[0] + card.rect[2] + 8.0) - tWrap[0]) < 0.5)
        #expect(abs((card.rect[1] + card.rect[3]) - (tWrap[1] + tWrap[3])) < 0.5)
        #expect(card.role == .dialog)
        #expect(card.label == "Details")

        // Move onto card -> trigger leaves, card stays open, onHoverTx focuses button.
        rt.pointerMove(to: Vec2(card.rect[0] + 10, card.rect[1] + 10), at: 2.0)
        for i in 1...10 { rt.frame(at: 2.0 + Double(i) / 60.0) }
        #expect(!rt.state.triggerOver && rt.state.cardOver)
        #expect(rt.state.events == [true])
        #expect(rt.elements().first(where: \.focused)?.key == "inspect")

        // Click button inside card.
        let btn = try #require(el(rt, "inspect")).rect
        rt.pointerMove(to: Vec2(btn[0] + 10, btn[1] + 10), at: 2.3)
        rt.frame(at: 2.31)
        rt.pointerDown(at: Vec2(btn[0] + 10, btn[1] + 10), at: 2.32)
        rt.pointerUp(at: Vec2(btn[0] + 10, btn[1] + 10), at: 2.33)
        rt.frame(at: 2.35)
        #expect(rt.state.clicks == 1)
        #expect(rt.state.events == [true])

        // Move away -> card closes.
        rt.pointerMove(to: Vec2(600, 380), at: 3.0)
        for i in 1...30 { rt.frame(at: 3.0 + Double(i) / 60.0) }
        #expect(!rt.state.cardOver && rt.state.events == [true, false])
        #expect(el(rt, "info-card") == nil)
    }

    // MARK: - 3. Dialog (#1439, #1653, #1771, #1885, #2388)

    @Test("Dialog wraps description, constrains tall fit body for scrolling, and handles no-onClose & closeDisabled")
    func dialogWrapScrollNoOnCloseAndCloseDisabled() throws {
        // 1. Wrapped description & tall fit dialog shrinks inside window so inner scroll view scrolls.
        do {
            let longDesc = "This permanently removes the table, its indexes and every row it holds. This cannot be undone."
            struct S { var open = true }
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: S(), viewport: Vec2(320, 260), systemDark: true) { s, _ in
                var layer: [El<S>] = []
                let list: El<S> = col()
                    .key("list")
                    .wFull()
                    .shrink(1.0)
                    .minH(0.0)
                    .scrollY()
                    .children((0..<60).map { i in Rune.el().key("row-\(i)").wFull().h(20).child(text("Row \(i)")) })
                let footer: El<S> = row().key("footer").wFull().p(16).justifyEnd().child(Rune.el().size(80, 28))
                Dialog<S>("d", "Pick an item")
                    .description(longDesc)
                    .fit()
                    .open(s.open)
                    .onClose { $0.open = false }
                    .child(list)
                    .child(footer)
                    .build(kit: k, layer: &layer)
                return RuneKit.root(Rune.el().wFull().hFull(), layer)
            }
            settle(rt)
            let panel = try #require(el(rt, "d-dialog")).rect
            let listRect = try #require(el(rt, "list")).rect
            let desc = try #require(rt.elements().first { !$0.exiting && $0.text == longDesc }).rect
            #expect(abs(panel[2] - 288.0) < 0.5)
            #expect(abs(panel[3] - 228.0) < 0.5)
            #expect(desc[3] >= 36.0)
            #expect(listRect[3] > 0)

            let beforeY = try #require(el(rt, "row-0")).rect[1]
            rt.wheel(WheelEvent(dx: 0, dy: -120), at: Vec2(listRect[0] + listRect[2] * 0.5, listRect[1] + listRect[3] * 0.5), now: 1.0)
            for i in 1...20 { rt.frame(at: 1.0 + Double(i) / 60.0) }
            let afterY = try #require(el(rt, "row-0")).rect[1]
            #expect(afterY < beforeY - 10.0)
        }

        // 2. Open Dialog without onClose renders as modal without close button (#1771).
        do {
            struct S { var open = true; var behindClicks = 0 }
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: S(), viewport: Vec2(600, 400), systemDark: true) { s, _ in
                var layer: [El<S>] = []
                let behind: El<S> = k.button(key: "behind", "Behind") { st, _ in st.behindClicks += 1 }
                Dialog<S>("confirm", "Delete?")
                    .fit()
                    .open(s.open)
                    .child(k.button(key: "cancel", "Cancel") { st, _ in st.open = false })
                    .build(kit: k, layer: &layer)
                return RuneKit.root(col().wFull().hFull().child(behind), layer)
            }
            settle(rt)
            #expect(el(rt, "confirm-dialog") != nil)
            #expect(el(rt, "close") == nil)
            #expect(el(rt, "behind")?.inert == true)

            _ = rt.keyDown(KeyEvent(key: .escape), at: 1.0)
            rt.frame(at: 1.02)
            #expect(rt.state.open, "Escape must not dismiss Dialog without onClose")

            let cancel = try #require(el(rt, "cancel")).rect
            rt.pointerDown(at: Vec2(cancel[0] + 5, cancel[1] + 5), at: 1.1)
            rt.pointerUp(at: Vec2(cancel[0] + 5, cancel[1] + 5), at: 1.11)
            rt.frame(at: 1.15)
            #expect(!rt.state.open)
        }

        // 3. closeLabel & closeDisabled (#1885).
        do {
            struct S { var open = true; var saving = true; var closes = 0 }
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: S(), viewport: Vec2(600, 400), systemDark: true) { s, _ in
                var layer: [El<S>] = []
                Dialog<S>("save", "Saving")
                    .fit()
                    .open(s.open)
                    .closeLabel("Fermer")
                    .closeDisabled(s.saving)
                    .onClose { st in st.closes += 1; st.open = false }
                    .child(k.button(key: "toggle", "Toggle") { st, _ in st.saving.toggle() })
                    .build(kit: k, layer: &layer)
                return RuneKit.root(Rune.el().wFull().hFull(), layer)
            }
            settle(rt)
            let closeBtn = try #require(el(rt, "close"))
            #expect(closeBtn.label == "Fermer")

            // Escape & outside click & close button click blocked while saving.
            _ = rt.keyDown(KeyEvent(key: .escape), at: 1.0)
            rt.frame(at: 1.02)
            rt.pointerDown(at: Vec2(5, 5), at: 1.05)
            rt.pointerUp(at: Vec2(5, 5), at: 1.06)
            rt.frame(at: 1.08)
            rt.pointerDown(at: Vec2(closeBtn.rect[0] + 5, closeBtn.rect[1] + 5), at: 1.10)
            rt.pointerUp(at: Vec2(closeBtn.rect[0] + 5, closeBtn.rect[1] + 5), at: 1.11)
            rt.frame(at: 1.13)
            #expect(rt.state.open && rt.state.closes == 0)

            // Re-enable -> Escape now closes.
            rt.update(at: 1.2) { s, _ in s.saving = false }
            rt.frame(at: 1.22)
            _ = rt.keyDown(KeyEvent(key: .escape), at: 1.25)
            rt.frame(at: 1.27)
            #expect(!rt.state.open && rt.state.closes == 1)
        }
    }

    // MARK: - 4. Select: fill, menuWidth, stepClosed, modalWheelOutside (#1937, #2076, #2290, #2921)

    @Test("Select fill, menuWidth, stepClosed, and hasPopup/controls parity (#1937, #2076, #2290)")
    func selectFillMenuWidthAndStepClosed() throws {
        // 1. fill() & menuWidth()
        do {
            struct S { var open = true }
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: S(), viewport: Vec2(800, 600), systemDark: true) { s, cx in
                var layer: [El<S>] = []
                let sel = Select<S>("choice", options: ["A", "B", "C"])
                    .appearance(.field)
                    .fill()
                    .width(120)
                    .menuWidth(310)
                    .current("A")
                    .open(s.open)
                    .onClose { $0.open = false }
                    .build(kit: k, layer: &layer, cx: cx)
                let host = row().key("host").w(360).gap(12).itemsCenter().child(text("Theme").w(80)).child(sel)
                return RuneKit.root(Rune.el().wFull().hFull().child(host), layer)
            }
            settle(rt)
            let trig = try #require(el(rt, "choice-trigger"))
            let menu = try #require(el(rt, "choice-content"))
            #expect(abs(trig.rect[2] - 268.0) < 0.5)
            #expect(abs(menu.rect[2] - 310.0) < 0.5)
            #expect(menu.role == .listbox)
        }

        // 2. stepClosed(true) steps Up/Down clamping without opening; Alt+Down opens.
        do {
            struct S { var open = false; var value: String? = "Light"; var chooses: [String] = [] }
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: S(), viewport: Vec2(400, 300), systemDark: true) { s, cx in
                var layer: [El<S>] = []
                let sel = Select<S>("theme", options: ["System", "Light", "Dark"])
                    .current(s.value)
                    .appearance(.field)
                    .open(s.open)
                    .stepClosed(true)
                    .onToggle { $0.open.toggle() }
                    .onClose { $0.open = false }
                    .onChoose { st, v, _ in st.value = v; st.chooses.append(v); st.open = false }
                    .build(kit: k, layer: &layer, cx: cx)
                return RuneKit.root(col().wFull().hFull().child(sel), layer)
            }
            rt.frame(at: 0.0)
            _ = rt.keyDown(KeyEvent(key: .tab), at: 0.01)
            rt.frame(at: 0.02)
            #expect(rt.elements().first(where: \.focused)?.key == "theme-trigger")

            _ = rt.keyDown(KeyEvent(key: .arrowDown), at: 0.05)
            rt.frame(at: 0.06)
            #expect(rt.state.value == "Dark" && !rt.state.open && rt.state.chooses == ["Dark"])

            // Clamped at Dark
            _ = rt.keyDown(KeyEvent(key: .arrowDown), at: 0.08)
            rt.frame(at: 0.09)
            #expect(rt.state.value == "Dark" && !rt.state.open && rt.state.chooses == ["Dark"])

            // Up twice -> System
            _ = rt.keyDown(KeyEvent(key: .arrowUp), at: 0.10)
            rt.frame(at: 0.11)
            _ = rt.keyDown(KeyEvent(key: .arrowUp), at: 0.12)
            rt.frame(at: 0.13)
            #expect(rt.state.value == "System" && !rt.state.open)

            // Alt+Down opens popup
            _ = rt.keyDown(KeyEvent(key: .arrowDown, mods: Mods(alt: true)), at: 0.15)
            rt.frame(at: 0.16)
            #expect(rt.state.open)
        }
    }

    // MARK: - 5. Menu look, keys, submenu navigation, modalSecondaryRepost & modalWheelOutside

    @Test("Menu custom keys, a11yLabel, submenuPlacement, submenuMinWidth, padding & keyed separators (#1964, #2372)")
    func menuLookKeysAndSubmenuConfig() throws {
        struct S { var prepend = false; var picked: [String] = [] }
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: S(), viewport: Vec2(900, 500), systemDark: true) { s, cx in
            var layer: [El<S>] = []
            var menu = Menu<S>("file")
                .label("File actions")
                .standard()
                .padding(6.0)
                .separatorSpacing(above: 3.0, below: 9.0)
                .innerBorder(0.0)
                .trigger(k.button(key: "btn", "File") { _, _ in })
                .open(true)
            if s.prepend {
                menu = menu.item(MenuItem<S>("Inserted").key("inserted"))
            }
            let sub: [MenuBarEntry<S>] = [
                .item(MenuItem<S>("HTTP/2").key("h2")),
                .separator,
                .item(MenuItem<S>("HTTP/3").key("h3")),
            ]
            menu = menu
                .item(MenuItem<S>("…/menu.rs").key("save").a11yLabel("Sources/RuneKit/Menu.swift").onSelect { $0.picked.append("save") })
                .separatorKeyed("edit-sep")
                .item(
                    MenuItem<S>("Version")
                        .key("ver")
                        .submenu(sub, open: true)
                        .submenuPlacement(.leftStart)
                        .submenuMinWidth(0.0)
                )
            let body = row().wFull().pl(360).child(menu.build(kit: k, layer: &layer, cx: cx))
            return RuneKit.root(col().wFull().hFull().p(16).child(body), layer)
        }
        settle(rt)

        let menuEl = try #require(el(rt, "file-menu"))
        #expect(menuEl.label == "File actions")

        let saveEl = try #require(el(rt, "save"))
        #expect(saveEl.label == "Sources/RuneKit/Menu.swift")
        let sepEl = try #require(el(rt, "edit-sep"))
        let verEl = try #require(el(rt, "ver"))
        #expect(abs((sepEl.rect[1] - (saveEl.rect[1] + saveEl.rect[3])) - 3.0) < 0.5)
        #expect(abs((verEl.rect[1] - (sepEl.rect[1] + sepEl.rect[3])) - 9.0) < 0.5)

        let subEl = try #require(el(rt, "ver-sub-menu"))
        #expect(abs((subEl.rect[0] + subEl.rect[2]) - verEl.rect[0]) < 0.5, "LeftStart submenu sits left of trigger row")
        #expect(subEl.rect[2] > 30.0 && subEl.rect[2] < 160.0, "submenuMinWidth(0) sizes to content below 160pt")

        // Focus "save", prepend a row above it -> focus stays on "save" and keyed separator keeps its key.
        rt.update(at: 1.0) { _, tx in tx.focus("save", focusVisible: true) }
        rt.frame(at: 1.02)
        #expect(el(rt, "save")?.focused == true)
        rt.update(at: 1.05) { s, _ in s.prepend = true }
        rt.frame(at: 1.07)
        #expect(el(rt, "save")?.focused == true)
        #expect(el(rt, "edit-sep") != nil)
    }

    @Test("MenuItem.onSubmenu handles Right/Left/Escape, RTL arrow swap, hover delay, and close propagation (#2204, #2722)")
    func menuSubmenuKeyboardHoverAndRtl() throws {
        struct S {
            var menuOpen = true
            var subOpen = false
            var wrap = false
            var rtl = false
            var closes = 0
            var picked: [String] = []
        }
        let k = Kit.neutral(dark: true)

        func makeRt(_ initial: S) -> Runtime<S> {
            let rt = Runtime(state: initial, viewport: Vec2(800, 480), systemDark: true) { s, cx in
                var layer: [El<S>] = []
                let sub: [MenuBarEntry<S>] = [
                    .item(MenuItem<S>("PDF").key("pdf")),
                    .item(MenuItem<S>("PNG").key("png")),
                ]
                let export = MenuItem<S>("Export")
                    .key("export")
                    .submenu(sub, open: s.subOpen)
                    .onSubmenu { st, open in st.subOpen = open }
                let trig = Menu<S>("file")
                    .trigger(k.button(key: "btn", "File") { _, _ in })
                    .item(MenuItem<S>("New").key("new"))
                    .item(export)
                    .item(MenuItem<S>("Locked").key("locked").disabled(true))
                    .item(MenuItem<S>("Wrap").key("wrap").checked(s.wrap).onSelect { st in st.wrap.toggle(); st.picked.append("wrap") })
                    .item(MenuItem<S>("Close").key("close").onSelect { st in st.menuOpen = false; st.picked.append("close") })
                    .open(s.menuOpen)
                    .onClose { st in st.menuOpen = false; st.closes += 1 }
                    .build(kit: k, layer: &layer, cx: cx)
                let rootEl = RuneKit.root(col().wFull().hFull().p(16).child(trig), layer)
                return s.rtl ? rootEl.dir(.rtl) : rootEl
            }
            settle(rt)
            return rt
        }

        // 1. LTR: Right enters submenu, Escape closes only submenu, second Escape closes menu.
        do {
            let rt = makeRt(S())
            rt.update(at: 1.0) { _, tx in tx.focus("export", focusVisible: true) }
            for i in 1...4 { rt.frame(at: 1.0 + Double(i) / 60.0) }
            #expect(el(rt, "export")?.focused == true)

            _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 1.2)
            for i in 1...4 { rt.frame(at: 1.2 + Double(i) / 60.0) }
            #expect(rt.state.subOpen)
            #expect(el(rt, "pdf")?.focused == true)

            _ = rt.keyDown(KeyEvent(key: .escape), at: 1.4)
            for i in 1...4 { rt.frame(at: 1.4 + Double(i) / 60.0) }
            #expect(!rt.state.subOpen && rt.state.menuOpen && rt.state.closes == 0)
            #expect(el(rt, "export")?.focused == true)

            _ = rt.keyDown(KeyEvent(key: .escape), at: 1.6)
            for i in 1...4 { rt.frame(at: 1.6 + Double(i) / 60.0) }
            #expect(!rt.state.menuOpen && rt.state.closes == 1)
        }

        // 2. RTL: Right does NOT open, Left opens, Right closes.
        do {
            let rt = makeRt(S(rtl: true))
            rt.update(at: 1.0) { _, tx in tx.focus("export", focusVisible: true) }
            for i in 1...4 { rt.frame(at: 1.0 + Double(i) / 60.0) }
            _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 1.2)
            for i in 1...4 { rt.frame(at: 1.2 + Double(i) / 60.0) }
            #expect(!rt.state.subOpen)

            _ = rt.keyDown(KeyEvent(key: .arrowLeft), at: 1.4)
            for i in 1...4 { rt.frame(at: 1.4 + Double(i) / 60.0) }
            #expect(rt.state.subOpen && el(rt, "pdf")?.focused == true)

            _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 1.6)
            for i in 1...4 { rt.frame(at: 1.6 + Double(i) / 60.0) }
            #expect(!rt.state.subOpen && el(rt, "export")?.focused == true)
        }

        // 3. Hover delay opens submenu; resting on disabled row closes submenu; checkbox keeps submenu, non-checkbox closes it.
        do {
            let rt = makeRt(S())
            let expRect = try #require(el(rt, "export")).rect
            rt.pointerMove(to: Vec2(expRect[0] + 10, expRect[1] + 10), at: 1.0)
            rt.frame(at: 1.05)
            #expect(!rt.state.subOpen, "brief hover must not open immediately")
            for i in 1...25 { rt.frame(at: 1.05 + Double(i) / 60.0) }
            #expect(rt.state.subOpen, "resting pointer opens submenu after 200ms")

            // Checkbox pick keeps submenu open.
            rt.update(at: 2.0) { _, tx in tx.focus("wrap", focusVisible: true) }
            rt.frame(at: 2.02)
            _ = rt.keyDown(KeyEvent(key: .space), at: 2.04)
            rt.frame(at: 2.06)
            #expect(rt.state.picked == ["wrap"] && rt.state.subOpen)

            // Resting on disabled row closes submenu.
            let lockedRect = try #require(el(rt, "locked")).rect
            rt.pointerMove(to: Vec2(lockedRect[0] + 10, lockedRect[1] + 10), at: 2.2)
            for i in 1...25 { rt.frame(at: 2.2 + Double(i) / 60.0) }
            #expect(!rt.state.subOpen, "disabled sibling still closes open submenu on hover")

            // Picking non-checkbox item closes open submenu too.
            rt.update(at: 3.0) { s, tx in s.subOpen = true; tx.focus("close", focusVisible: true) }
            rt.frame(at: 3.02)
            _ = rt.keyDown(KeyEvent(key: .enter), at: 3.05)
            rt.frame(at: 3.07)
            #expect(!rt.state.menuOpen && !rt.state.subOpen)
        }
    }

    @Test("Menu.modalSecondaryRepost overrides platform default in any builder order (#2915)")
    func menuModalSecondaryRepost() throws {
        enum Mode { case afterClose, beforeClose, disabled }
        struct S {
            var mode: Mode
            var point: PointerPress? = nil
            var on: String? = nil
            var closes = 0
            var bHits = 0
        }
        let k = Kit.neutral(dark: true)

        for (mode, expectRepost) in [(Mode.afterClose, true), (.beforeClose, true), (.disabled, false)] {
            let rt = Runtime(state: S(mode: mode), viewport: Vec2(400, 300), systemDark: true) { s, cx in
                func rowBox(_ key: String, y: Float) -> El<S> {
                    Rune.el().key(key).absolute(x: 0, y: y).size(400, 40).onSecondaryClick { st, p, _ in
                        st.point = p
                        st.on = key
                        if key == "b" { st.bHits += 1 }
                    }
                }
                var layer: [El<S>] = []
                let base = contextMenu("menu", trigger: Rune.el().wFull().hFull().child(rowBox("a", y: 0)).child(rowBox("b", y: 200)), at: s.point)
                    .item(MenuItem<S>("Open"))
                let menu: Menu<S> = switch s.mode {
                case .afterClose:
                    base.onClose { st in st.point = nil; st.closes += 1 }.modalSecondaryRepost(true)
                case .beforeClose:
                    base.modalSecondaryRepost(true).onClose { st in st.point = nil; st.closes += 1 }
                case .disabled:
                    base.onClose { st in st.point = nil; st.closes += 1 }.modalSecondaryRepost(false)
                }
                return RuneKit.root(col().wFull().hFull().child(menu.build(kit: k, layer: &layer, cx: cx)), layer)
            }
            settle(rt)
            rt.pointerDown(at: Vec2(20, 20), button: .secondary, at: 1.0)
            rt.pointerUp(at: Vec2(20, 20), button: .secondary, at: 1.01)
            for i in 1...15 { rt.frame(at: 1.01 + Double(i) / 60.0) }
            #expect(rt.state.point != nil && rt.state.on == "a")

            rt.pointerDown(at: Vec2(20, 220), button: .secondary, at: 2.0)
            rt.pointerUp(at: Vec2(20, 220), button: .secondary, at: 2.01)
            for i in 1...15 { rt.frame(at: 2.01 + Double(i) / 60.0) }
            #expect(rt.state.closes == 1)
            #expect((rt.state.point != nil) == expectRepost)
            #expect(rt.state.bHits == (expectRepost ? 1 : 0))
            #expect(rt.state.on == (expectRepost ? "b" : "a"))
        }
    }

    @Test("Menu and Select modalWheelOutside dismisses on outside wheel and scrolls underlying viewport (#2921)")
    func menuAndSelectModalWheelOutside() throws {
        // 1. Menu with modalWheelOutside(true) vs default false
        do {
            struct S { var open = true; var subOpen = true; var wheelOutside: Bool; var closes = 0 }
            let k = Kit.neutral(dark: true)

            func makeMenuRt(wheelOutside: Bool) -> Runtime<S> {
                let rt = Runtime(state: S(wheelOutside: wheelOutside), viewport: Vec2(400, 300), systemDark: true) { s, cx in
                    var layer: [El<S>] = []
                    let bg: El<S> = col().key("scroller").size(400, 300).scrollY().child(Rune.el().key("tall").size(400, 1200))
                    var m = Menu<S>("ctx")
                        .trigger(bg)
                        .at(10, 10)
                        .open(s.open)
                        .item(
                            MenuItem<S>("Share")
                                .submenu([.item(MenuItem<S>("Mail"))], open: s.subOpen)
                                .onSubmenu { st, open in st.subOpen = open }
                        )
                    for i in 0..<20 {
                        m = m.item(MenuItem<S>("Item \(i)"))
                    }
                    let body = m
                        .modalWheelOutside(s.wheelOutside)
                        .onClose { st in st.open = false; st.closes += 1 }
                        .build(kit: k, layer: &layer, cx: cx)
                    return RuneKit.root(body, layer)
                }
                settle(rt)
                return rt
            }

            // Default swallows outside wheel.
            let rtDefault = makeMenuRt(wheelOutside: false)
            rtDefault.wheel(WheelEvent(dx: 0, dy: -120), at: Vec2(350, 250), now: 1.0)
            for i in 1...10 { rtDefault.frame(at: 1.0 + Double(i) / 60.0) }
            #expect(rtDefault.state.open && rtDefault.state.closes == 0)
            #expect(rtDefault.scrollOffset(forKey: "scroller").y == 0.0)

            // Enabled: wheel inside menu & submenu stay open; outside wheel dismisses + scrolls background.
            let rtOn = makeMenuRt(wheelOutside: true)
            let menuRect = try #require(el(rtOn, "ctx-menu")).rect
            rtOn.wheel(WheelEvent(dx: 0, dy: -40), at: Vec2(menuRect[0] + 20, menuRect[1] + 20), now: 1.0)
            for i in 1...10 { rtOn.frame(at: 1.0 + Double(i) / 60.0) }
            #expect(rtOn.state.open && rtOn.state.closes == 0)
            #expect(rtOn.scrollOffset(forKey: "scroller").y == 0.0)

            let subRect = try #require(el(rtOn, "ctx-item0-sub-menu")).rect
            rtOn.wheel(WheelEvent(dx: 0, dy: -30), at: Vec2(subRect[0] + 20, subRect[1] + 10), now: 1.5)
            for i in 1...10 { rtOn.frame(at: 1.5 + Double(i) / 60.0) }
            #expect(rtOn.state.open && rtOn.state.subOpen && rtOn.state.closes == 0)

            rtOn.wheel(WheelEvent(dx: 0, dy: -120), at: Vec2(360, 260), now: 2.0)
            for i in 1...10 { rtOn.frame(at: 2.0 + Double(i) / 60.0) }
            #expect(!rtOn.state.open && !rtOn.state.subOpen && rtOn.state.closes == 1)
            #expect(abs(rtOn.scrollOffset(forKey: "scroller").y - 120.0) < 0.5)
        }

        // 2. Select with modalWheelOutside(true)
        do {
            struct S { var open = true; var wheelOutside = true; var closes = 0 }
            let k = Kit.neutral(dark: true)
            let opts = (0..<15).map { "Option \($0)" }
            let rt = Runtime(state: S(), viewport: Vec2(400, 300), systemDark: true) { s, cx in
                var layer: [El<S>] = []
                let bg: El<S> = col().key("scroller").size(400, 300).scrollY().child(Rune.el().key("tall").size(400, 1200))
                let sel = Select<S>("fruit", options: opts)
                    .open(s.open)
                    .modalWheelOutside(s.wheelOutside)
                    .onClose { st in st.open = false; st.closes += 1 }
                    .build(kit: k, layer: &layer, cx: cx)
                return RuneKit.root(Rune.el().wFull().hFull().child(bg).child(Rune.el().absolute(x: 10, y: 10).child(sel)), layer)
            }
            settle(rt)
            let lb = try #require(el(rt, "fruit-content")).rect
            rt.wheel(WheelEvent(dx: 0, dy: -40), at: Vec2(lb[0] + 20, lb[1] + 20), now: 1.0)
            for i in 1...10 { rt.frame(at: 1.0 + Double(i) / 60.0) }
            #expect(rt.state.open && rt.state.closes == 0)
            #expect(rt.scrollOffset(forKey: "scroller").y == 0.0)

            rt.wheel(WheelEvent(dx: 0, dy: -80), at: Vec2(320, 220), now: 1.5)
            for i in 1...10 { rt.frame(at: 1.5 + Double(i) / 60.0) }
            #expect(!rt.state.open && rt.state.closes == 1)
            #expect(abs(rt.scrollOffset(forKey: "scroller").y - 80.0) < 0.5)
        }
    }

    @Test("Popover, PopupList, and Combobox modalWheelOutside dismiss on outside wheel (#2921)")
    func popoverPopupListComboboxModalWheelOutside() throws {
        // 1. Popover
        do {
            struct S { var open = true; var closes = 0 }
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: S(), viewport: Vec2(400, 300), systemDark: true) { s, cx in
                var layer: [El<S>] = []
                let pop = Popover<S>("pop")
                    .trigger(Rune.el().key("trig").size(40, 24).role(.button).label("Open"))
                    .label("Options")
                    .open(s.open)
                    .modalWheelOutside(true)
                    .onClose { st in st.open = false; st.closes += 1 }
                    .child(Rune.el().size(120, 60))
                    .build(kit: k, layer: &layer, cx: cx)
                return RuneKit.root(Rune.el().wFull().hFull().child(Rune.el().absolute(x: 10, y: 10).child(pop)), layer)
            }
            settle(rt)
            // Inside wheel does not dismiss.
            let content = try #require(el(rt, "pop-content")).rect
            rt.wheel(WheelEvent(dx: 0, dy: -30), at: Vec2(content[0] + 20, content[1] + 20), now: 1.0)
            rt.frame(at: 1.02)
            #expect(rt.state.open && rt.state.closes == 0)
            // Outside non-momentum wheel dismisses.
            rt.wheel(WheelEvent(dx: 0, dy: -80), at: Vec2(350, 250), now: 1.1)
            rt.frame(at: 1.12)
            #expect(!rt.state.open && rt.state.closes == 1)
        }

        // 2. PopupList keeps composer focus while dismissing on outside wheel.
        do {
            struct S { var open = true; var closes = 0 }
            let k = Kit.neutral(dark: true)
            let items = (0..<10).map { PopupItem<S>("id\($0)", "Item \($0)") }
            let rt = Runtime(state: S(), viewport: Vec2(400, 300), systemDark: true) { s, cx in
                var layer: [El<S>] = []
                PopupList<S>("mentions", anchor: "composer")
                    .open(s.open)
                    .width(160)
                    .maxHeight(120)
                    .items(items)
                    .modalWheelOutside(true)
                    .onClose { st in st.open = false; st.closes += 1 }
                    .build(kit: k, layer: &layer, cx: cx)
                let comp: El<S> = Rune.el().key("composer").absolute(x: 10, y: 250).size(160, 28).role(.button).label("Composer").focusable(true)
                return RuneKit.root(Rune.el().wFull().hFull().child(comp), layer)
            }
            settle(rt)
            _ = rt.keyDown(KeyEvent(key: .tab), at: 1.0)
            rt.frame(at: 1.02)
            #expect(rt.elements().first(where: \.focused)?.key == "composer")

            rt.wheel(WheelEvent(dx: 0, dy: -70), at: Vec2(350, 100), now: 1.1)
            rt.frame(at: 1.12)
            #expect(!rt.state.open && rt.state.closes == 1)
            #expect(rt.elements().first(where: \.focused)?.key == "composer")
        }

        // 3. Combobox dismisses on outside wheel.
        do {
            struct S { var combo = ComboboxState() }
            var initS = S()
            _ = initS.combo.step(.toggle(current: nil))
            let k = Kit.neutral(dark: true)
            let opts = [ComboboxItem(id: "a", label: "Alpha"), ComboboxItem(id: "b", label: "Beta")]
            let rt = Runtime(state: initS, viewport: Vec2(400, 300), systemDark: true) { s, cx in
                var layer: [El<S>] = []
                let cb = Combobox<S>("model", state: \.combo, options: opts)
                    .width(160)
                    .modalWheelOutside(true)
                    .build(s, kit: k, layer: &layer, cx: cx)
                return RuneKit.root(Rune.el().wFull().hFull().child(Rune.el().absolute(x: 10, y: 10).child(cb)), layer)
            }
            settle(rt)
            #expect(rt.state.combo.isOpen)
            rt.wheel(WheelEvent(dx: 0, dy: -60), at: Vec2(350, 250), now: 1.0)
            rt.frame(at: 1.02)
            #expect(!rt.state.combo.isOpen)
        }
    }

    // MARK: - 6. Menu.fromPopupMenu (#2347, #2722)

    @Test("Menu.fromPopupMenu maps items, keycaps, submenus, Escape, outside click, and RTL positioned anchor (#2347, #2722)")
    func menuFromPopupMenuParity() throws {
        struct S {
            var request: PopupMenuRequest?
            var picks: [String?] = []
            var rtl = false
        }
        let subMenu = PopupMenu()
            .item("mail", "Mail")
            .item("messages", "Messages")
        let popup = PopupMenu()
            .item("copy", "Copy", keyEquivalent: "ctrl+alt+0")
            .item("paste", "Paste", enabled: false)
            .item("wrap", "Word Wrap", checked: true)
            .separator()
            .submenu("Share", subMenu)

        let req = PopupMenuRequest(
            menu: popup,
            anchor: .point(80, 80),
            point: PointerPress(window: Vec2(80, 80), local: Vec2(80, 80), elementSize: .zero),
            anchorRect: nil,
            minWidth: 160,
            positioned: nil
        )
        let k = Kit.neutral(dark: true)

        let rt = Runtime(state: S(request: req), viewport: Vec2(600, 400), systemDark: true) { s, cx in
            var layer: [El<S>] = []
            if let r = s.request {
                _ = Menu<S>.fromPopupMenu("pm", request: r) { st, picked, tx in
                    st.request = nil
                    st.picks.append(picked)
                    tx.resolvePopupMenu(picked)
                }.build(kit: k, layer: &layer, cx: cx)
            }
            let r = RuneKit.root(Rune.el().wFull().hFull(), layer)
            return s.rtl ? r.dir(.rtl) : r
        }
        settle(rt)

        let menuEl = try #require(el(rt, "pm-menu"))
        #expect(menuEl.role == .menu)
        #expect(menuEl.label == RuneLabels.shared.label(for: .contextMenu))

        // Formatted shortcut keycaps (not raw "ctrl+alt+0").
        let shortcutEl = try #require(elUnder(rt, rootKey: "pm-item-copy", key: "shortcut"))
        #expect(shortcutEl.text != "ctrl+alt+0")
        #expect(shortcutEl.text?.contains("0") == true)

        // Checked item has menuItemCheckbox role.
        #expect(el(rt, "pm-item-wrap")?.role == .menuItemCheckbox)

        // Disabled item ignores clicks.
        let paste = try #require(el(rt, "pm-item-paste")).rect
        rt.pointerDown(at: Vec2(paste[0] + 10, paste[1] + 10), at: 1.0)
        rt.pointerUp(at: Vec2(paste[0] + 10, paste[1] + 10), at: 1.01)
        rt.frame(at: 1.02)
        #expect(rt.state.request != nil && rt.state.picks.isEmpty)

        // Click Share submenu -> opens submenu; click Mail -> resolves "mail".
        let share = try #require(el(rt, "pm-sub-4")).rect
        rt.pointerDown(at: Vec2(share[0] + 10, share[1] + 10), at: 1.1)
        rt.pointerUp(at: Vec2(share[0] + 10, share[1] + 10), at: 1.11)
        rt.frame(at: 1.12)
        let mail = try #require(el(rt, "pm-item-mail")).rect
        rt.pointerDown(at: Vec2(mail[0] + 10, mail[1] + 10), at: 1.2)
        rt.pointerUp(at: Vec2(mail[0] + 10, mail[1] + 10), at: 1.21)
        rt.frame(at: 1.22)
        #expect(rt.state.request == nil)
        #expect(rt.state.picks == ["mail"])

        // Reopen with positioned RTL anchorRect: aligns right edge with anchor start edge (540) at y=60.
        let rtlReq = PopupMenuRequest(
            menu: PopupMenu.picker([("a", "Alpha"), ("b", "Beta")], selected: "a"),
            anchor: .key("picker-btn"),
            point: PointerPress(window: Vec2(420, 60), local: .zero, elementSize: .zero),
            anchorRect: [420, 60, 120, 28],
            minWidth: 160,
            positioned: "a"
        )
        rt.update(at: 2.0) { s, _ in s.rtl = true; s.request = rtlReq }
        for i in 1...15 { rt.frame(at: 2.0 + Double(i) / 60.0) }
        let rtlMenu = try #require(el(rt, "pm-menu")).rect
        #expect(abs((rtlMenu[0] + rtlMenu[2]) - 540.0) < 1.5, "RTL positioned menu aligns right edge with 540, got \(rtlMenu)")
        #expect(abs(rtlMenu[1] - 60.0) < 1.5)

        // Escape dismisses with nil.
        _ = rt.keyDown(KeyEvent(key: .escape), at: 3.0)
        rt.frame(at: 3.02)
        #expect(rt.state.request == nil && rt.state.picks == ["mail", nil])
    }

    // MARK: - 7. PopupList labelWith + lazy rows, Combobox width/searchLabel, PopupBackdrop & List closure (#1521, #1885, #1964, #2371, #2621, r472)

    @Test("PopupItem.labelWith, lazy 500-row PopupList, Combobox width/searchLabel, and List closure search")
    func popupListLazyLabelWithComboboxAndList() throws {
        // 1. PopupItem.labelWith keeps plain accessible name while rendering custom label element hidden from a11y.
        do {
            struct S {}
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: S(), viewport: Vec2(400, 300), systemDark: true) { _, cx in
                let item = PopupItem<S>("rev", "/review")
                    .labelWith(row().key("custom-lbl").child(text("/rev")).child(text("iew")))
                return PopupList<S>("pl", anchor: "")
                    .label("Commands")
                    .items([item])
                    .buildList(kit: k, cx: cx)
            }
            settle(rt)
            let opt = try #require(el(rt, "pl-option-rev"))
            #expect(opt.label == "/review")
            #expect(el(rt, "custom-lbl") != nil)
        }

        // 2. Lazy 500-row PopupList only builds rows inside mounted window (r472).
        do {
            final class Counter: @unchecked Sendable { var built = 0 }
            let counter = Counter()
            struct S { var active: Int? = 0 }
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: S(), viewport: Vec2(400, 400), systemDark: true) { s, cx in
                let lazy = LazyPopupRows<S>(
                    count: 500,
                    idAt: { "\($0)" },
                    disabledAt: { _ in false },
                    itemAt: { i in
                        counter.built += 1
                        return PopupItem<S>("\(i)", "Item \(i)")
                    }
                )
                return PopupList<S>("big", anchor: "")
                    .maxHeight(240)
                    .lazyRows(lazy)
                    .active(s.active)
                    .buildList(kit: k, cx: cx)
            }
            settle(rt)
            counter.built = 0
            rt.update(at: 1.0) { _, _ in }
            rt.frame(at: 1.02)
            #expect(counter.built > 0 && counter.built < 40, "lazy 500-row list built only \(counter.built) rows")
        }

        // 3. Combobox width sizes popover surface (#1521) & searchLabel overrides default (#1885).
        do {
            struct S { var combo = ComboboxState() }
            var initS = S()
            _ = initS.combo.step(.toggle(current: nil))
            let k = Kit.neutral(dark: true)
            let opts = [ComboboxItem(id: "a", label: "Alpha"), ComboboxItem(id: "b", label: "Beta")]
            let rt = Runtime(state: initS, viewport: Vec2(600, 400), systemDark: true) { s, cx in
                var layer: [El<S>] = []
                let cb = Combobox<S>("models", state: \.combo, options: opts)
                    .label("Modèle")
                    .searchPlaceholder("Rechercher…")
                    .searchLabel("Rechercher des modèles")
                    .width(360)
                    .build(s, kit: k, layer: &layer, cx: cx)
                return RuneKit.root(col().child(cb), layer)
            }
            settle(rt)
            let surface = try #require(el(rt, "models-content")).rect
            #expect(abs(surface[2] - 360.0) < 0.5)
            let searchEl = try #require(el(rt, "models-search"))
            #expect(searchEl.label == "Rechercher des modèles")
        }

        // 4. List closure-based search binding (#2371).
        do {
            struct S { var searches = [TextEdit("abc")] }
            let k = Kit.neutral(dark: true)
            let rt = Runtime(state: S(), viewport: Vec2(400, 300), systemDark: true) { s, _ in
                List<S>()
                    .search(s.searches[0], placeholder: "Filter")
                    .onSearchEdit(get: { $0.searches[0] }, set: { $0.searches[0] = $1 })
                    .item(ListItem<S>("One"))
                    .build(kit: k)
            }
            settle(rt)
            let input = try #require(el(rt, "input"))
            #expect(input.label == "Filter")
        }
    }

    @Test("PopupBackdrop theme frosted/tinted and per-instance overrides apply across overlays (#2621)")
    func popupBackdropThemeAndPerInstanceOverrides() throws {
        struct S { var combo = ComboboxState() }
        var initS = S()
        _ = initS.combo.step(.toggle(current: nil))

        let customTint = Color(r: 0.12, g: 0.18, b: 0.28, a: 0.68)
        let rt = Runtime(state: initS, viewport: Vec2(900, 640), systemDark: true) { s, cx in
            var k = Kit.neutral(dark: true)
            k.metrics.popupBackdrop = PopupBackdrop.frosted(20.0, 0.78)
            var layer: [El<S>] = []

            let menu = Menu<S>("cm")
                .trigger(k.button(key: "cm-btn", "Compact") { _, _ in })
                .item(MenuItem<S>("Share").key("cm-share").submenu([.item(MenuItem<S>("Copy"))], open: true))
                .open(true)
                .build(kit: k, layer: &layer, cx: cx)

            let optOutMenu = Menu<S>("solid")
                .trigger(k.button(key: "solid-btn", "Solid") { _, _ in })
                .backdropBlur(0.0)
                .surfaceFill(customTint)
                .item(MenuItem<S>("Sub").key("solid-row").submenu([.item(MenuItem<S>("Leaf"))], open: true))
                .open(true)
                .build(kit: k, layer: &layer, cx: cx)

            let sel = Select<S>("sel", options: ["One", "Two"])
                .open(true)
                .backdropBlur(14.0)
                .surfaceFill(customTint)
                .build(kit: k, layer: &layer, cx: cx)

            let card = HoverCard<S>("hc")
                .trigger(k.button(key: "hc-btn", "Card") { _, _ in })
                .open(true)
                .child(text("Body"))
                .build(kit: k, layer: &layer)

            let pop = Popover<S>("pop")
                .trigger(k.button(key: "pop-btn", "Pop") { _, _ in })
                .open(true)
                .child(text("Body"))
                .build(kit: k, layer: &layer, cx: cx)

            return RuneKit.root(col().gap(8).child(menu).child(optOutMenu).child(sel).child(card).child(pop), layer)
        }
        settle(rt)

        #expect(el(rt, "cm-menu")?.backdropBlur == 20.0)
        #expect(el(rt, "cm-share-sub-menu")?.backdropBlur == 20.0)
        #expect(el(rt, "hc-card")?.backdropBlur == 20.0)
        #expect(el(rt, "pop-content")?.backdropBlur == 20.0)

        #expect(el(rt, "solid-menu")?.backdropBlur == 0.0)
        #expect(el(rt, "solid-row-sub-menu")?.backdropBlur == 0.0)
        #expect(el(rt, "sel-content")?.backdropBlur == 14.0)
    }

    @Test("Kit.metrics overlay overrides flow into Dialog, Menu, Select, Popover, and PopupList (#2388)")
    func overlayMetricsOverrides() throws {
        struct S {}
        let rt = Runtime(state: S(), viewport: Vec2(800, 600), systemDark: true) { _, cx in
            var k = Kit.neutral(dark: true)
            k.metrics.dialog = DialogMetrics(radius: 14.0, padding: 10.0, title: TextStyle(size: 20.0, weight: 600.0, lineHeight: 26.0))
            k.metrics.popupRow = PopupRowMetrics(height: 36.0, radius: 9.0)
            k.metrics.select = SelectMetrics(chevron: 18.0, chevronBox: 24.0)
            k.metrics.popover = PopoverMetrics(minWidth: 140.0, maxWidth: 220.0)
            k.metrics.menu = MenuMetrics(
                padding: 8.0,
                standardPadding: 10.0,
                separatorAbove: 4.0,
                separatorBelow: 6.0,
                standardSeparatorAbove: 5.0,
                standardSeparatorBelow: 7.0,
                standardInnerBorder: 0.0
            )
            var layer: [El<S>] = []
            Dialog<S>("dlg", "Title").open(true).fit().build(kit: k, layer: &layer)
            let pop = Popover<S>("pop").trigger(Rune.el().size(40, 20)).open(true).child(Rune.el().size(40, 20)).build(kit: k, layer: &layer, cx: cx)
            let sel = Select<S>("sel", options: ["A", "B"]).appearance(.field).open(true).build(kit: k, layer: &layer, cx: cx)
            let m = Menu<S>("m").trigger(Rune.el().size(40, 20)).item(MenuItem<S>("One").key("m-one")).open(true).build(kit: k, layer: &layer, cx: cx)
            return RuneKit.root(col().gap(8).child(pop).child(sel).child(m), layer)
        }
        settle(rt)

        #expect(el(rt, "dlg-dialog")?.radius == 14.0)
        #expect(abs((el(rt, "pop-content")?.rect[2] ?? 0) - 140.0) < 0.5)
        let opt0 = try #require(el(rt, "option0"))
        #expect(abs(opt0.rect[3] - 36.0) < 0.5 && opt0.radius == 9.0)
        let mOne = try #require(el(rt, "m-one"))
        #expect(abs(mOne.rect[3] - 36.0) < 0.5 && mOne.radius == 9.0)
        let chev = try #require(elUnder(rt, rootKey: "sel-trigger", key: "chevron"))
        #expect(abs(chev.rect[2] - 18.0) < 0.5)
    }

    @Test("RuneLabels localization reaches Dialog, Popover, Toast, Combobox, and Menu.fromPopupMenu (#2722)")
    func localizedLabelsReachOverlays() throws {
        RuneLabels.shared.setLabels { label in
            switch label {
            case .close: return "Schließen"
            case .search(let target): return target.map { "Suche \($0)" } ?? "Suchen"
            case .contextMenu: return "Kontextmenü"
            default: return nil
            }
        }
        defer { RuneLabels.shared.setLabels(nil) }

        struct S { var combo = ComboboxState() }
        var initS = S()
        _ = initS.combo.step(.toggle(current: nil))
        let k = Kit.neutral(dark: true)
        let req = PopupMenuRequest(
            menu: PopupMenu().item("a", "Alpha"),
            anchor: .point(40, 40),
            point: PointerPress(window: Vec2(40, 40), local: .zero, elementSize: .zero)
        )

        let rt = Runtime(state: initS, viewport: Vec2(800, 600), systemDark: true) { s, cx in
            var layer: [El<S>] = []
            Dialog<S>("dlg", "Info").open(true).fit().onClose { _ in }.build(kit: k, layer: &layer)
            let cb = Combobox<S>("cb", state: \.combo, options: [ComboboxItem(id: "a", label: "Alpha")])
                .label("Modell")
                .build(s, kit: k, layer: &layer, cx: cx)
            let toast = Toast<S>(key: "t", message: "Saved", onDismiss: { _, _ in }).build(using: k)
            _ = Menu<S>.fromPopupMenu("pm", request: req) { _, _, _ in }.build(kit: k, layer: &layer, cx: cx)
            return RuneKit.root(col().child(cb).child(toast), layer)
        }
        settle(rt)

        #expect(elUnder(rt, rootKey: "dlg-dialog", key: "close")?.label == "Schließen")
        #expect(el(rt, "t-dismiss")?.label == "Schließen")
        #expect(el(rt, "cb-search")?.label == "Suche Modell")
        #expect(el(rt, "pm-menu")?.label == "Kontextmenü")
    }
}
