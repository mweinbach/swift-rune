import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("In-window menubar routing and keyboard cues")
struct MenubarRoutingTests {
    private struct App {
        var open: String?
        var share = false
        var cloud = false
        var nonBlocking = false
        var wheelDismiss = false
        var rtl = false
        var keyboardOnly = false
        var blurOnClose = false
        var redirectOnSave = false
        var activation = true
        var onlyOne = false
        var empty = false
        var checked = false
        var changes: [String?] = []
        var choices: [String] = []
        var background: [PointerButton] = []
        var lastKeyboardOnly: Bool?
        var compact = false
        var split = false
        var disabled = false
        var skipFirst = false
        var focusReturn: String?
    }

    private final class Driver {
        let rt: Runtime<App>
        var now: Double = 0
        let outside = Vec2(508, 315)
        init(_ app: App = App()) {
            rt = Runtime(state: app, viewport: Vec2(640, 480)) { state, cx in
                if state.keyboardOnly { cx.keyboardFocusOnly() }
                let kit = Kit.neutral(dark: true)
                var layer: [El<App>] = []
                let cloud = MenuItem<App>("Cloud").key("cloud").accessKey("c")
                    .submenu([.item(MenuItem("Drive").key("drive").onSelect {
                        $0.choices.append("drive"); $0.open = nil
                    })], open: state.cloud).onSubmenu { $0.cloud = $1 }
                let share = MenuItem<App>("Share").key("share").accessKey("h")
                    .submenu([.item(MenuItem("Mail").key("mail")), .item(cloud)], open: state.share)
                    .onSubmenu { $0.share = $1 }
                var file = Menu<App>("file")
                if !state.empty {
                    file = file
                        .item(MenuItem("New").key("new").accessKey("N"))
                        .item(share)
                        .item(MenuItem("Save & Close").key("save").accessKey("s")
                            .onSelect { $0.choices.append("save") }
                            .onSelectTx { s, tx in
                                s.choices.append("close")
                                s.open = nil
                                if s.redirectOnSave { tx.focus("editor", ring: true) }
                            })
                        .item(MenuItem("Locked").key("locked").accessKey("s").disabled())
                }
                let edit = Menu<App>("edit").label("Edit commands")
                    .item(MenuItem("Undo").key("undo").accessKey("u"))
                    .item(MenuItem("Unindent").key("unindent").accessKey("U"))
                    .item(MenuItem("Wrap").key("wrap").accessKey("w").checked(state.checked)
                        .onSelect { $0.checked.toggle() })
                    .item(MenuItem("Redo").key("redo").accessKey("r"))
                let custom: El<App> = row().key("custom-view").h(24).px(8).itemsCenter().child(text("View"))
                let view = Menu<App>("view").standard().minWidth(180)
                    .item(MenuItem("Zoom In").key("zoom").help("Larger type").accessKey("z"))
                var menus = Menubar<App>("main-bar")
                    .label("Application menu").controlSize(.regular).gap(4)
                    .open(state.open).nonBlockingDismiss(state.nonBlocking)
                    .wheelDismissOutside(state.wheelDismiss).altActivation(state.activation)
                    .onOpenChangeTx { s, opened, tx in
                        s.open = opened
                        s.changes.append(opened)
                        s.lastKeyboardOnly = tx.keyboardFocusOnly()
                        if opened == nil && s.blurOnClose { tx.blur() }
                        tx.instant()
                    }
                if state.compact {
                    let trigger = Button<App>("Menu").variant(.ghost).controlSize(.small)
                        .expanded(state.open != nil).build(kit).key("compact-button")
                    menus = menus.compactTrigger(trigger)
                }
                if let target = state.focusReturn { menus = menus.focusReturn(target) }
                if state.skipFirst { menus = menus.menu(.placeholder("leading", label: "Leading")) }
                menus = menus.menu(MenubarMenu("File", file).accessKey("f").disabled(state.disabled))
                    .menus([
                        MenubarMenu("Edit", edit).accessKey("e").disabled(state.onlyOne || state.disabled),
                        .placeholder("format", label: "Format").help("Coming soon").accessKey("m"),
                        MenubarMenu("View", view).trigger(custom).help("View options")
                            .accessKey("v").disabled(state.onlyOne || state.disabled),
                    ])
                let bar: El<App>
                if state.split {
                    bar = menus.buildTriggers(kit: kit)
                    menus.buildOverlay(kit: kit, layer: &layer, cx: cx)
                } else {
                    bar = menus.build(kit: kit, layer: &layer, cx: cx)
                }
                let background: El<App> = col().key("scroller").wFull().grow(1).minH(0).scrollY()
                    .child(el().key("canvas").wFull().h(900)
                        .onPress { $0.background.append(.primary) }
                        .onSecondaryPress { s, _, _ in s.background.append(.secondary) }
                        .onMiddlePress { s, _ in s.background.append(.middle) })
                let body: El<App> = col().sizeFull()
                    .child(row().wFull().h(36).px(12).itemsCenter().child(bar))
                    .child(background)
                    .child(el().key("editor").absolute(x: 420, y: 160).size(120, 28)
                        .role(.button).label("Editor").focusable(true).focusOnPress())
                let root = RuneKit.root(body, layer)
                return state.rtl ? root.dir(.rtl) : root
            }
            rt.setFullKeyboardAccess(true)
            rt.setWheelGlide(false)
            rt.setKeyboardCues(false)
            settle()
        }

        func settle() {
            now += 1 / 60
            rt.frame(at: now)
            rt.settleAll()
            now += 1 / 60
            rt.frame(at: now)
        }

        func update(_ work: (inout App, inout Tx) -> Void) {
            rt.update(at: now) { state, tx in work(&state, &tx) }
            settle()
        }

        func focus(_ key: String) { update { _, tx in tx.focus(key, ring: true) } }
        var focused: String? { rt.elements().first { $0.focused && !$0.exiting }?.key }
        func info(_ key: String) -> ElementInfo? { rt.elements().first { $0.key == key && !$0.exiting } }
        func center(_ key: String) throws -> Vec2 {
            let bounds = try #require(info(key)?.rect)
            return Vec2(bounds[0] + bounds[2] / 2, bounds[1] + bounds[3] / 2)
        }
        func click(_ point: Vec2, _ button: PointerButton = .primary) {
            rt.pointerDown(at: point, button: button, at: now)
            rt.pointerUp(at: point, button: button, at: now + 0.005)
            settle()
        }
        func click(_ key: String) throws { click(try center(key)) }
        func move(_ key: String, wait: Double = 0.05) throws {
            rt.pointerMove(to: try center(key), at: now)
            now += wait
            settle()
        }
        @discardableResult func key(_ key: Key, _ mods: Mods = .none, repeating: Bool = false) -> Bool {
            let used = rt.keyDown(KeyEvent(key: key, mods: mods), isRepeat: repeating, at: now)
            settle()
            return used
        }
        func alt(_ text: String) { key(.text(text), Mods(alt: true)) }
    }

    @Test func accessibilityNamesStatesAndCustomVisuals() throws {
        let d = Driver()
        #expect(d.info("main-bar")?.role == .menuBar)
        #expect(d.info("main-bar")?.label == "Application menu")
        #expect(d.info("file-button")?.role == .menuItem)
        #expect(d.info("file-button")?.expanded == false)
        #expect(d.info("format-button")?.disabled == true)
        #expect(d.info("format-button")?.help == "Coming soon")
        #expect(d.info("custom-view")?.help == "View options")
        #expect(d.info("custom-view")?.role == .menuItem)
        try d.click("file-button")
        #expect(d.info("file-button")?.expanded == true)
        #expect(d.info("file-menu")?.label == "File")
        #expect(d.info("save")?.label == "Save & Close")
        try d.click("edit-button")
        #expect(d.info("edit-menu")?.label == "Edit commands")
        try d.click("custom-view")
        #expect(d.info("view-menu")?.rect[2] == 180)
        #expect(d.info("zoom")?.help == "Larger type")
    }

    @Test func togglesAndSwitchesOnlyWhenOpen() throws {
        let d = Driver()
        try d.move("edit-button")
        #expect(d.rt.state.open == nil)
        d.update { state, _ in state.open = "file" }
        #expect(d.rt.state.open == "file")
        try d.click("file-button")
        #expect(d.rt.state.open == nil)
        try d.click("file-button")
        #expect(d.rt.state.open == "file")
        try d.move("edit-button")
        #expect(d.rt.state.open == "edit")
        try d.move("format-button")
        #expect(d.rt.state.open == "edit")
        try d.move("custom-view")
        #expect(d.rt.state.open == "view")
        try d.click("custom-view")
        #expect(d.rt.state.open == nil)
    }

    @Test func outsidePressPolicies() throws {
        for passive in [false, true] {
            let d = Driver(App(nonBlocking: passive))
            for button: PointerButton in [.primary, .secondary, .middle] {
                try d.click("file-button")
                #expect(d.rt.state.open == "file")
                d.click(d.outside, button)
                #expect(d.rt.state.open == nil)
            }
            #expect(d.rt.state.background == (passive ? [.primary, .secondary, .middle] : []))
        }
    }

    @Test func popupAndTriggerPressAreInsideInNonBlockingMode() throws {
        let d = Driver(App(nonBlocking: true))
        try d.click("file-button")
        try d.click("new")
        #expect(d.rt.state.open == "file")
        #expect(d.rt.state.background.isEmpty)
        try d.click("edit-button")
        #expect(d.rt.state.open == "edit")
        try d.click("wrap")
        #expect(d.rt.state.checked)
        #expect(d.rt.state.open == "edit")
        try d.click("edit-button")
        #expect(d.rt.state.open == nil)
    }

    @Test func keyboardSkipsDisabledWrapsAndRespectsSubmenus() {
        for rtl in [false, true] {
            let d = Driver(App(rtl: rtl))
            let forward: Key = rtl ? .arrowLeft : .arrowRight
            let backward: Key = rtl ? .arrowRight : .arrowLeft
            d.focus("file-button")
            d.key(.arrowUp)
            #expect(d.focused == "save")
            d.key(forward)
            #expect(d.rt.state.open == "edit")
            #expect(d.focused == "undo")
            d.key(forward)
            #expect(d.rt.state.open == "view")
            d.key(forward)
            #expect(d.rt.state.open == "file")
            #expect(d.focused == "new")
            d.key(.arrowDown)
            #expect(d.focused == "share")
            d.key(forward)
            #expect(d.rt.state.share)
            #expect(d.focused == "mail")
            d.key(backward)
            #expect(!d.rt.state.share)
            #expect(d.focused == "share")
            d.key(.escape)
            #expect(d.rt.state.open == nil)
            #expect(d.focused == "file-button")
            #expect(d.rt.focusVisible)
        }
    }

    @Test func accessKeysRestoreFocusAndGuardRepeats() {
        let d = Driver()
        d.focus("editor")
        d.key(.f(10), Mods(shift: true))
        #expect(d.focused == "editor")
        d.key(.f(10))
        #expect(d.focused == "file-button")
        #expect(d.rt.keyboardCues())
        d.key(.text("e"))
        #expect(d.rt.state.open == "edit")
        d.key(.text("u"))
        #expect(d.focused == "unindent")
        d.key(.text("u"))
        #expect(d.focused == "undo")
        d.key(.text("W"), Mods(shift: true))
        #expect(d.rt.state.checked)
        d.key(.text("w"), repeating: true)
        #expect(d.rt.state.checked)
        #expect(d.rt.keyboardCues())
        d.alt("f")
        #expect(d.rt.state.open == "file")
        d.key(.text("h"))
        #expect(d.rt.state.share)
        #expect(d.focused == "mail")
        d.key(.escape)
        #expect(!d.rt.state.share)
        #expect(d.rt.state.open == "file")
        d.key(.escape)
        #expect(d.rt.state.open == nil)
        #expect(d.focused == "file-button")
        d.key(.escape)
        #expect(d.focused == "editor")
        #expect(!d.rt.keyboardCues())
    }

    @Test func loneAltAndOptOut() {
        for activation in [true, false] {
            let d = Driver(App(activation: activation))
            d.focus("editor")
            for index in 0..<2 {
                for down in [true, false] {
                    _ = d.rt.physicalWithFallback(
                        .key(key: .altLeft, mods: Mods(alt: down), pressed: down, repeat: false),
                        fallbackKey: nil, at: d.now
                    )
                    d.settle()
                }
                #expect(d.focused == (activation && index == 0 ? "file-button" : "editor"))
            }
            d.alt("f")
            #expect(d.rt.state.open == (activation ? "file" : nil))
        }
    }

    @Test func pointerDismissPreservesKeyboardFocusPolicy() throws {
        let d = Driver(App(keyboardOnly: true))
        try d.click("file-button")
        #expect(d.rt.state.lastKeyboardOnly == true)
        d.click(d.outside)
        #expect(d.focused == nil)
        try d.click("editor")
        #expect(d.focused == "editor")
        d.alt("f")
        #expect(d.focused == "new")
        d.key(.escape)
        #expect(d.focused == "file-button")
        #expect(d.rt.focusVisible)
        d.update { s, _ in s.blurOnClose = true }
        d.key(.arrowDown)
        d.key(.escape)
        #expect(d.focused == nil)
    }

    @Test func singleEnabledAndEmptyMenus() throws {
        let d = Driver(App(keyboardOnly: true, onlyOne: true, empty: true))
        try d.click("file-button")
        #expect(d.focused == nil)
        #expect(d.rt.state.open == "file")
        d.key(.arrowLeft)
        d.key(.arrowRight)
        #expect(d.rt.state.changes == ["file"])
        d.key(.escape)
        #expect(d.focused == "file-button")
    }

    @Test func mnemonicSelectCallsHandlersInOrderAndHonorsExplicitFocus() {
        let d = Driver(App(redirectOnSave: true))
        d.alt("m")
        d.alt("q")
        #expect(d.rt.state.open == nil)
        d.alt("f")
        d.key(.text("s"))
        #expect(d.rt.state.open == nil)
        #expect(d.rt.state.choices == ["save", "close"])
        #expect(d.focused == "editor")
        #expect(!d.rt.keyboardCues())
    }
}

extension MenubarRoutingTests {
    @Test func pointerReclickAndItemSelectionRespectFocusPolicy() throws {
        for passive in [false, true] {
            for onlyKeys in [false, true] {
                let d = Driver(App(nonBlocking: passive, keyboardOnly: onlyKeys))
                try d.click("file-button")
                try d.click("file-button")
                #expect(d.focused == (onlyKeys ? nil : "file-button"))
                #expect(!d.rt.focusVisible)
                d.key(.space)
                if onlyKeys {
                    #expect(d.rt.state.open == nil)
                } else {
                    #expect(d.rt.state.open == "file")
                    d.key(.escape)
                }
                try d.click("file-button")
                try d.click("save")
                #expect(d.rt.state.open == nil)
                #expect(d.focused == (onlyKeys ? nil : "file-button"))
                if onlyKeys {
                    d.alt("f")
                    d.key(.arrowUp)
                    #expect(d.focused == "save")
                    d.key(.enter)
                    #expect(d.rt.state.open == nil)
                    #expect(d.focused == "file-button")
                    #expect(d.rt.focusVisible)
                }
            }
        }
    }

    @Test func keyboardOnlyExplicitPointerFocusAndBlurOverride() throws {
        for passive in [false, true] {
            let d = Driver(App(nonBlocking: passive, keyboardOnly: true, redirectOnSave: true))
            try d.click("file-button")
            try d.click("save")
            #expect(d.focused == "editor")
            #expect(d.rt.focusVisible)
            d.update { state, _ in
                state.keyboardOnly = false
                state.blurOnClose = true
            }
            try d.click("file-button")
            try d.click("file-button")
            #expect(d.focused == nil)
        }
    }

    @Test func wheelDismissAndForward() throws {
        for enabled in [false, true] {
            let d = Driver(App(wheelDismiss: enabled, keyboardOnly: true))
            try d.click("file-button")
            d.key(.arrowDown)
            d.rt.wheel(WheelEvent(dx: 0, dy: -120), at: d.outside, now: d.now)
            d.settle()
            #expect(d.rt.state.open == (enabled ? nil : "file"))
            if enabled {
                #expect(d.rt.scrollOffset(forKey: "scroller").y > 0)
                #expect(d.focused == nil)
            }
        }
    }

    @Test func heldPointerSlideSwitchesOpenMenu() throws {
        let d = Driver()
        let start = try d.center("file-button")
        let destination = try d.center("edit-button")
        d.rt.pointerDown(at: start, at: d.now)
        d.settle()
        #expect(d.rt.state.open == "file")
        d.rt.pointerMove(to: destination, at: d.now)
        d.settle()
        #expect(d.rt.state.open == "edit")
        d.rt.pointerUp(at: destination, at: d.now)
        d.settle()
        #expect(d.rt.state.open == "edit")
    }

    @Test func escapeClosesInnermostHoveredSubmenu() throws {
        let d = Driver()
        try d.click("file-button")
        try d.move("share", wait: 0.25)
        #expect(d.rt.state.share)
        try d.move("cloud", wait: 0.25)
        #expect(d.rt.state.cloud)
        d.key(.escape)
        #expect(!d.rt.state.cloud && d.rt.state.share)
        d.key(.escape)
        #expect(!d.rt.state.share && d.rt.state.open == "file")
        d.key(.escape)
        #expect(d.rt.state.open == nil)
    }
}

extension MenubarRoutingTests {
    @Test func escapeDismissesDeepestEvenWhenFocusedElsewhere() {
        let d = Driver(App(open: "file", share: true, cloud: true))
        d.focus("new")
        d.key(.escape)
        #expect(!d.rt.state.cloud && d.rt.state.share)
        d.key(.escape)
        #expect(!d.rt.state.share && d.rt.state.open == "file")
        d.key(.escape)
        #expect(d.rt.state.open == nil)
        #expect(d.focused == "file-button")
    }

    @Test func oneCompactTriggerSharesAnAnchorAndHonorsDismissPolicies() throws {
        for passive in [false, true] {
            let d = Driver(App(nonBlocking: passive, compact: true, skipFirst: true))
            let anchor = try #require(d.info("main-bar-trigger")).rect
            #expect(d.info("compact-button") != nil)
            for slot in ["leading", "file", "edit", "format", "view"] {
                #expect(d.info("\(slot)-trigger") == nil)
            }
            try d.click("main-bar-trigger")
            #expect(d.rt.state.open == "file")
            #expect((d.info("main-bar-scrim") == nil) == passive)
            let rect = try #require(d.info("file-menu")).rect
            #expect(abs(rect[0] - anchor[0]) <= 1)
            #expect(rect[1] >= anchor[1] + anchor[3] - 0.5)
            try d.click("main-bar-trigger")
            #expect(d.rt.state.open == nil)
            #expect(d.info("file-menu") == nil)
            #expect(d.info("main-bar-scrim") == nil)
            for button: PointerButton in [.primary, .secondary, .middle] {
                try d.click("main-bar-trigger")
                #expect(d.rt.state.open == "file")
                d.click(d.outside, button)
                #expect(d.rt.state.open == nil)
            }
            #expect(d.rt.state.background == (passive ? [.primary, .secondary, .middle] : []))
        }
        let d = Driver(App(open: "edit", nonBlocking: true, compact: true))
        try d.click("main-bar-trigger")
        #expect(d.rt.state.open == nil)
        #expect(d.rt.state.changes == [nil])
    }

    @Test func compactKeyboardWalkKeepsTheAnchorAndGivesSubmenusPriority() throws {
        for rtl in [false, true] {
            let d = Driver(App(rtl: rtl, compact: true, skipFirst: true))
            let next: Key = rtl ? .arrowLeft : .arrowRight
            let back: Key = rtl ? .arrowRight : .arrowLeft
            let rect = try #require(d.info("main-bar-trigger")).rect
            d.focus("main-bar-trigger")
            #expect(d.focused == "compact-button")
            d.key(.arrowUp)
            #expect(d.rt.state.open == "file")
            #expect(d.focused == "save")
            d.key(next)
            #expect(d.focused == "undo")
            let edit = try #require(d.info("edit-menu")).rect
            if !rtl { #expect(abs(edit[0] - rect[0]) <= 1) }
            #expect(edit[1] >= rect[1] + rect[3] - 0.5)
            d.key(next)
            #expect(d.rt.state.open == "view")
            #expect(d.focused == "zoom")
            let view = try #require(d.info("view-menu")).rect
            #expect(view[2] >= 179.9)
            if !rtl { #expect(abs(view[0] - rect[0]) <= 1) }
            d.key(next)
            #expect(d.focused == "new")
            for slot in ["view", "edit", "file"] {
                d.key(back)
                #expect(d.rt.state.open == slot)
            }
            #expect(d.focused == "new")
            d.key(.arrowDown)
            #expect(d.focused == "share")
            d.key(next)
            #expect(d.rt.state.share && d.rt.state.open == "file")
            #expect(d.focused == "mail")
            d.key(.arrowDown)
            #expect(d.focused == "cloud")
            d.key(next)
            #expect(d.rt.state.share && d.rt.state.cloud)
            #expect(d.focused == "drive")
            d.key(back)
            #expect(d.rt.state.share && !d.rt.state.cloud)
            #expect(d.focused == "cloud")
            d.key(back)
            #expect(!d.rt.state.share && d.rt.state.open == "file")
            #expect(d.focused == "share")
            d.key(back)
            #expect(d.rt.state.open == "view")
            d.key(next)
            d.key(.arrowDown)
            d.key(next)
            #expect(d.focused == "mail")
            d.key(next)
            #expect(d.rt.state.open == "edit")
            #expect(!d.rt.state.share)
            d.key(back)
            d.key(.arrowDown)
            d.key(next)
            d.key(.arrowDown)
            d.key(next)
            #expect(d.rt.state.share && d.rt.state.cloud)
            d.key(.escape)
            #expect(d.rt.state.share && !d.rt.state.cloud)
            d.key(.escape)
            #expect(!d.rt.state.share && d.rt.state.open == "file")
            d.key(.escape)
            #expect(d.rt.state.open == nil)
            #expect(d.focused == "compact-button")
            #expect(d.rt.focusVisible)
        }
    }

    @Test func compactAltFocusRestorationAndDisabledSlots() throws {
        let d = Driver(App(compact: true, skipFirst: true))
        try d.click("main-bar-trigger")
        d.key(.escape)
        #expect(d.focused == "compact-button")
        d.focus("editor")
        d.key(.f(10))
        #expect(d.focused == "compact-button")
        #expect(d.rt.focusVisible && d.rt.keyboardCues())
        d.key(.escape)
        #expect(d.focused == "editor")
        #expect(!d.rt.keyboardCues())
        d.alt("e")
        #expect(d.rt.state.open == "edit")
        #expect(d.focused == "undo")
        #expect(d.rt.keyboardCues())
        d.key(.f(10))
        #expect(d.rt.state.open == nil)
        #expect(d.focused == "editor")
        #expect(!d.rt.keyboardCues())
        d.update { $0.focusReturn = "editor"; $1.instant() }
        try d.click("main-bar-trigger")
        d.key(.escape)
        #expect(d.focused == "editor")
        let disabled = Driver(App(compact: true, disabled: true))
        #expect(disabled.info("compact-button")?.disabled == true)
        try disabled.click("main-bar-trigger")
        #expect(disabled.rt.state.open == nil)
        #expect(disabled.rt.state.changes.isEmpty)
        let single = Driver(App(open: "file", onlyOne: true, compact: true))
        single.focus("new")
        single.key(.arrowRight)
        single.key(.arrowLeft)
        #expect(single.rt.state.open == "file")
        #expect(single.rt.state.changes.isEmpty)
    }

    private struct SemanticNode: Decodable {
        let key: String?
        let role: String?
        let name: String?
        let states: [String]?
        let controls: [String]?
        let hasPopup: String?
        let children: [Self]?
        func find(_ id: String) -> Self? {
            if key == id { return self }
            for node in children ?? [] {
                if let result = node.find(id) { return result }
            }
            return nil
        }
    }

    @Test func compactSemanticsDescribeActiveMenuAndMatchTheSplitBuild() throws {
        let d = Driver(App(compact: true))
        func snapshot() throws -> SemanticNode {
            try JSONDecoder().decode(SemanticNode.self, from: Data(d.rt.accessibilityJSON().utf8))
        }
        let bar = try #require(try snapshot().find("main-bar"))
        #expect(bar.role == ElementRole.menuBar.rawValue)
        #expect(bar.name == "Application menu")
        #expect(bar.children?.count == 1)
        let button = try #require(bar.children?.first)
        #expect(button.key == "compact-button")
        #expect(button.role == ElementRole.menuItem.rawValue)
        #expect(button.name == "Menu")
        #expect(button.hasPopup == "menu")
        #expect(button.states?.contains("expanded") != true)
        #expect(button.controls == nil)
        try d.click("main-bar-trigger")
        for (slot, label) in [("file", "File"), ("edit", "Edit commands")] {
            if slot == "edit" { d.key(.arrowRight) }
            let tree = try snapshot()
            let trigger = try #require(tree.find("compact-button"))
            #expect(trigger.states?.contains("expanded") == true)
            #expect(trigger.controls == ["\(slot)-menu"])
            #expect(tree.find("\(slot)-menu")?.name == label)
        }
        struct Packet: Decodable { let root: SemanticNode }
        let data = try #require(WebAccessibilityProjection().update(d.rt))
        let web = try JSONDecoder().decode(Packet.self, from: data).root
        #expect(web.find("main-bar-trigger") == nil)
        let direct = try #require(web.find("main-bar")?.children)
        #expect(direct.compactMap { $0.name } == ["Menu"])
        for open: String? in [nil, "file", "edit"] {
            let full = Driver(App(open: open, compact: true))
            let split = Driver(App(open: open, compact: true, split: true))
            #expect(full.rt.accessibilityJSON() == split.rt.accessibilityJSON())
        }
        let expanded = Driver()
        #expect(expanded.info("main-bar-trigger") == nil)
        for slot in ["file", "edit", "format", "view"] {
            #expect(expanded.info("\(slot)-trigger") != nil)
        }
    }
}
