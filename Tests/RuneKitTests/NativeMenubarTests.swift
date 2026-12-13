import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Native menu item fallback")
struct NativeMenubarTests {
    private struct State {
        var bar = MenubarState()
        var actions: [String] = []
        var wrap = true
        var saveEnabled = true
        var consume = false
        var modal = false
        var nativeHelper = false
        var editor = TextEdit()
    }

    private static func items(_ app: State) -> [NativeMenuItem<State>] {
        typealias Item = NativeMenuItem<State>
        func item(_ id: String, _ title: String, in menu: String = "File",
                  after: String? = nil, shortcut: String? = nil, keysFirst: Bool = false,
                  enabled: Bool = true, checked: Bool? = nil) -> Item {
            Item(id: id, title: title, location: .named(menu), afterId: after,
                 keyEquivalent: shortcut, keysFirst: keysFirst, enabled: enabled, checked: checked) { app, _ in
                app.actions.append(id)
                if id == "wrap" { app.wrap.toggle() }
            }
        }
        let formats = Item.submenu(title: "Formats", items: [item("pdf", "PDF"), item("svg", "SVG")])
        let export = Item.submenu(title: "Export", location: .named("File"),
                                  items: [formats, .separator(), item("quick", "Quick Export")])
        let legacy = Item.submenu(title: "Legacy", location: .named("File"), enabled: false,
                                  items: [item("legacy", "Old Import", shortcut: "mod+l")])
        return [
            Item(title: "About", location: .app, action: { app, _ in app.actions.append("about") }),
            Item(title: "Dock", location: .dock, action: { app, _ in app.actions.append("dock") }),
            item("help", "Help", in: "Help"),
            item("wrap", "Word Wrap", in: "View", checked: app.wrap),
            item("map", "Minimap", in: "View", checked: false),
            item("zoom", "Zoom", in: "Window"),
            item("undo", "Undo", in: "Edit", shortcut: "mod+k", keysFirst: true).menuAccessKey("e"),
            item("cut", "Cut", in: "Edit"),
            item("new", "New", shortcut: "mod+n").menuAccessKey("f").accessKey("n"),
            item("save", "Save", shortcut: "mod+s", enabled: app.saveEnabled).accessKey("s"),
            item("save-as", "Save As", after: "new"),
            .separator(location: .named("File")),
            item("print", "Print", shortcut: "mod+p", enabled: false),
            export,
            legacy
        ]
    }

    @MainActor private final class Driver {
        let rt: Runtime<State>
        var now: Double = 0
        init(_ initial: State = State()) {
            rt = Runtime(state: initial, viewport: Vec2(800, 500)) { state, cx in
                let kit = Kit.neutral(dark: true)
                var layer: [El<State>] = []
                let items = NativeMenubarTests.items(state)
                let bar: El<State>?
                if state.nativeHelper {
                    bar = nativeMenuBar("bar", items, state: state.bar, access: \State.bar,
                                        cx: cx, kit: kit, layer: &layer)
                } else {
                    bar = Menubar.fromMenuItems("bar", items, state: state.bar, access: \State.bar)
                        .label("Application menu").altActivation()
                        .build(kit: kit, layer: &layer, cx: cx)
                }
                if state.modal {
                    layer.append(col().key("modal").size(200, 120).role(.dialog).modal()
                        .child(Button<State>("Close").build(kit).key("close")))
                }
                var content: El<State> = col().sizeFull().gap(8)
                if let bar { content = content.child(bar) }
                content = content.child(textInput(key: "editor", \State.editor).label("Editor")
                    .size(220, 28).singleLine())
                return RuneKit.root(content, layer)
            }
            rt.globalOnKey = { state, event, _ in state.consume && event.key == .command("k") }
            rt.setFullKeyboardAccess(true)
            rt.setSystemReducedMotion(true)
            settle()
        }

        func settle() {
            now += 1.0 / 60
            rt.frame(at: now)
            rt.settleAll()
            now += 1.0 / 60
            rt.frame(at: now)
        }

        func update(_ action: (inout State, inout Tx) -> Void) {
            rt.update(at: now, action)
            settle()
        }

        func info(_ key: String) -> ElementInfo? { rt.elements().first { !$0.exiting && $0.key == key } }
        var focused: String? { rt.elements().first { !$0.exiting && $0.focused }?.key }

        func node(_ key: String) -> AccessibilityNode? {
            func find(_ node: AccessibilityNode) -> AccessibilityNode? {
                if node.id == key { return node }
                for child in node.children {
                    if let match = find(child) { return match }
                }
                return nil
            }
            return find(rt.accessibilityTree())
        }

        func click(_ key: String) throws {
            let rect = try #require(info(key)?.rect, "missing \(key)")
            let point = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
            rt.pointerDown(at: point, button: .primary, at: now)
            rt.pointerUp(at: point, button: .primary, at: now + 0.005)
            settle()
        }

        func press(_ key: Key, _ mods: Mods = .none, repeating: Bool = false) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), isRepeat: repeating, at: now)
            settle()
        }
        func command(_ key: Character) { press(.command(key), RuneKitTestKey.primaryMods()) }
    }

    @Test func namedCommandsAndCheckmarksPreserveNativeSemantics() throws {
        let d = Driver()
        let top = d.rt.elements().compactMap { item -> String? in
            guard let key = item.key, key.hasPrefix("bar-menu-"), key.hasSuffix("-trigger") else { return nil }
            return key
        }
        #expect(top == ["File", "Edit", "View", "Window", "Help"].map { "bar-menu-\($0)-trigger" })
        #expect(d.node("bar")?.label == "Application menu")
        try d.click("bar-menu-File-trigger")
        let new = try #require(d.info("bar-item-new"))
        let saveAs = try #require(d.info("bar-item-save-as"))
        let save = try #require(d.info("bar-item-save"))
        #expect(new.rect[1] < saveAs.rect[1] && saveAs.rect[1] < save.rect[1])
        let hint = try ParsedShortcut.parseOn("mod+s").menuDisplay()
        #expect(d.node("bar-item-save")?.keyboardShortcut == hint)
        #expect(d.node("bar-item-save")?.role == .menuItem)
        #expect(d.node("bar-item-print")?.isDisabled == true)
        #expect(d.node("bar-sub-0-6")?.isDisabled == true)
        try d.click("bar-item-print")
        #expect(d.rt.state.actions.isEmpty)
        try d.click("bar-sub-0-5")
        try d.click("bar-sub-0-5-0")
        try d.click("bar-item-pdf")
        #expect(d.rt.state.actions == ["pdf"])
        #expect(!d.rt.state.bar.isOpen)
        try d.click("bar-menu-View-trigger")
        #expect(d.node("bar-item-wrap")?.role == .menuItemCheckbox)
        #expect(d.node("bar-item-wrap")?.toggled == .trueState)
        #expect(d.node("bar-item-map")?.role == .menuItemCheckbox)
        #expect(d.node("bar-item-map")?.toggled == .falseState)
        try d.click("bar-item-wrap")
        #expect(!d.rt.state.wrap && !d.rt.state.bar.isOpen)
        #expect(d.rt.state.actions == ["pdf", "wrap"])
        try d.click("bar-menu-View-trigger")
        #expect(d.node("bar-item-wrap")?.toggled == .falseState)
    }

    @Test func keyboardTraversesTheNestedMenuTree() throws {
        let d = Driver()
        d.press(.text("f"), Mods(alt: true))
        #expect(d.rt.state.bar.openMenu == "bar-menu-File")
        try #require(d.focused == "bar-item-new")
        for target in ["bar-item-save-as", "bar-item-save", "bar-sub-0-5"] {
            d.press(.arrowDown)
            #expect(d.focused == target)
        }
        d.press(.arrowRight)
        #expect(d.focused == "bar-sub-0-5-0")
        d.press(.arrowRight)
        #expect(d.focused == "bar-item-pdf")
        d.press(.arrowLeft)
        #expect(d.info("bar-item-pdf") == nil && d.focused == "bar-sub-0-5-0")
        d.press(.escape)
        #expect(d.info("bar-sub-0-5-0") == nil && d.focused == "bar-sub-0-5")
        d.press(.arrowUp)
        #expect(d.focused == "bar-item-save")
        d.press(.arrowRight)
        #expect(d.rt.state.bar.openMenu == "bar-menu-Edit")
        #expect(d.focused == "bar-item-undo")
        d.press(.enter)
        #expect(d.rt.state.actions == ["undo"])
        #expect(!d.rt.state.bar.isOpen)
    }

    @Test func eagerAndKeysFirstRespectFieldAppRepeatAndModalOrdering() {
        let d = Driver()
        d.update { _, tx in tx.focus("editor", ring: true) }
        d.command("s")
        #expect(d.rt.state.actions == ["save"])
        d.press(.command("s"), RuneKitTestKey.primaryMods(), repeating: true)
        d.command("p")
        d.command("l")
        d.update { app, _ in app.saveEnabled = false }
        d.command("s")
        #expect(d.rt.state.actions == ["save"])
        d.update { app, _ in app.consume = true }
        d.command("k")
        #expect(d.rt.state.actions == ["save"])
        d.update { app, _ in app.consume = false }
        d.command("k")
        #expect(d.rt.state.actions == ["save", "undo"])
        d.update { app, _ in app.saveEnabled = true; app.modal = true }
        d.command("s")
        #expect(d.rt.state.actions == ["save", "undo"])
    }

    @Test func hostAvailabilityGatesFallbackShortcutsAndPresentation() {
        let d = Driver(State(nativeHelper: true))
        #expect(d.info("bar") != nil && d.info("bar-menu-File-trigger") != nil)
        d.command("s")
        #expect(d.rt.state.actions == ["save"])
        d.rt.setHasNativeMenubar(true)
        d.settle()
        #expect(d.info("bar") == nil && d.info("bar-menu-File-trigger") == nil)
        d.command("s")
        #expect(d.rt.state.actions == ["save"])
        d.rt.setHasNativeMenubar(false)
        d.settle()
        #expect(d.info("bar") != nil)
        d.command("s")
        #expect(d.rt.state.actions == ["save", "save"])
    }

    @Test func explicitFalseIsDifferentFromAnOrdinaryCommand() {
        var ordinary = NativeMenuItem<State>(title: "Action", action: { _, _ in })
        #expect(!ordinary.checked && ordinary.checkedState == nil)
        ordinary.checked = false
        #expect(ordinary.checkedState == false)
        ordinary.checkedState = nil
        #expect(!ordinary.checked && ordinary.checkedState == nil)
        let toggle = NativeMenuItem<State>.withAction(title: "Toggle", checked: false, action: { _, _ in })
        #expect(!toggle.checked && toggle.checkedState == false)
    }
}
