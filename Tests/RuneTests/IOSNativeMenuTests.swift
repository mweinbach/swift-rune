// crates/rune/src/native_menu/ios_tests.rs
import Testing
@testable import Rune

@Suite struct IOSNativeMenuTests {
    private typealias Item = NativeMenuItem<Int>

    @Test func acceleratorsUseUIKitModifiersAndSpecialKeys() throws {
        let command = UInt(1 << 20), shift = UInt(1 << 17)
        for (name, literal, flags) in [
            ("mod+b", "b", command), ("cmd+shift+z", "z", command | shift),
            ("cmd+shift+=", "=", command | shift), ("cmd+1", "1", command),
            ("cmd+/", "/", command), ("cmd+enter", "\r", command), ("cmd+tab", "\t", command),
            ("cmd+space", " ", command), ("cmd+backspace", "\u{8}", command),
            ("ctrl+alt+shift+cmd+k", "k", command | shift | (1 << 18) | (1 << 19))
        ] {
            let shortcut = try ParsedShortcut.parseOn(name, platform: .mac)
            let key = try #require(IOSMenuKey(shortcut))
            #expect(key.input == .literal(literal))
            #expect(key.modifiers == flags)
        }
        for (name, key) in [("esc", PhysicalKeyCode.escape), ("up", .arrowUp), ("down", .arrowDown),
                            ("left", .arrowLeft), ("right", .arrowRight), ("home", .home), ("end", .end),
                            ("pageup", .pageUp), ("pagedown", .pageDown), ("delete", .delete),
                            ("f1", .f1), ("f12", .f12)] {
            let shortcut = try ParsedShortcut.parseOn("cmd+" + name, platform: .mac)
            #expect(IOSMenuKey(shortcut)?.input == .special(key))
        }
        #expect(IOSMenuKey(ParsedShortcut(mods: 0, keyName: "F13")) == nil)
    }

    @Test func menuTreePreservesNamedOrderInlineSectionsAndDisabledParents() {
        func item(_ id: String, in name: String, after: String? = nil, keysFirst: Bool = false) -> Item {
            Item(title: id, location: .named(name), afterId: after, keyEquivalent: "mod+b",
                 keysFirst: keysFirst) { _, _ in }
        }
        let plan = IOSMenuPlan([
            Item.about(title: "About Rune") { _, _ in },
            Item(title: "Settings", keyEquivalent: "mod+,") { _, _ in },
            Item(title: "Dock command", location: .dock) { _, _ in },
            item("Tools", in: "Tools"), item("Search", in: "Help"),
            Item.separator(location: .named("Edit")),
            item("Copy", in: "Edit"), item("Paste", in: "Edit"),
            item("Copy Link", in: "Edit", after: "Copy", keysFirst: true),
            item("Copy Text", in: "Edit", after: "Copy"),
            Item.separator(location: .named("Edit")), Item.separator(location: .named("Edit")),
            Item.submenu(title: "More", location: .named("Edit"), enabled: false, items: [
                Item(title: "Inside", checked: true) { _, _ in }
            ]),
            Item.separator(location: .named("Edit")),
            item("Open", in: "File"), item("Format", in: "Format"), item("Other", in: "Other")
        ]) { "L-" + $0 }
        #expect(plan.about == .command(0))
        #expect(plan.application == [[.command(1)]])
        #expect(plan.top.map(\.name) == ["File", "Edit", "Format", "Tools", "Other", "Help"])
        #expect(plan.top[0].title == "L-File")
        #expect(plan.top[0].systemID == "com.apple.menu.file")
        #expect(plan.top[3].systemID == nil)
        #expect(plan.top[1].sections.count == 2)
        #expect(plan.top[1].sections[1] == [.submenu("More", [[.command(7)]])])
        #expect(plan.commands[3...6].map(\.id) == ["Copy", "Copy Link", "Copy Text", "Paste"])
        #expect(plan.commands[3].priority)
        #expect(!plan.commands[4].priority)
        #expect(plan.commands[7].validation == IOSMenuValidation(enabled: false, checked: true))
        #expect(!plan.commands.contains { $0.id == "Dock command" })
    }

    @Test func generationAndOwnershipRejectStaleOrDisabledActions() throws {
        var store = IOSMenuStore()
        let first = IOSMenuPlan([Item(title: "Save") { _, _ in },
                                 Item(title: "Export", enabled: false, checked: true) { _, _ in }])
        let second = IOSMenuPlan([Item(title: "Open", checked: true) { _, _ in }])
        var picked: [String] = []
        let callback: IOSMenuStore.Sink = { picked.append($0) }
        #expect((!store.canPerform(nil)) == true)
        #expect((store.sync(11, plan: first, sink: callback)) == true)
        let save = IOSMenuToken(generation: store.generation, command: 0)
        let export = IOSMenuToken(generation: store.generation, command: 1)
        #expect(IOSMenuToken.decode(save.encoded) == save)
        for malformed in ["", "rune", "other:1:2", "rune:1:", "rune:1:2:3", "rune:-1:0",
                          "rune:18446744073709551616:0", "rune:0:4294967296"] {
            #expect(IOSMenuToken.decode(malformed) == nil)
        }
        #expect((store.canPerform(nil)) == true)
        #expect((store.canPerform(export)) == true)
        #expect(store.dispatch(export) == nil)
        #expect(store.validate(export).applying(to: 6) == 7)
        #expect(store.validate(save).applying(to: 7) == 6)
        #expect((!store.canPerform(.init(generation: store.generation, command: 19))) == true)
        let (sink, id) = try #require(store.dispatch(save))
        sink(id)
        #expect(picked == ["Save"])
        #expect((!store.sync(12, plan: second, sink: callback)) == true)
        #expect((store.canPerform(save)) == true)
        #expect((store.sync(11, plan: second, sink: callback)) == true)
        #expect((!store.canPerform(save)) == true)
        #expect(store.dispatch(save) == nil)
        #expect(store.validate(save) == .stale)
        let open = IOSMenuToken(generation: store.generation, command: 0)
        #expect(store.validate(open) == IOSMenuValidation(enabled: true, checked: true))
        #expect((!store.releaseForClaim(11)) == true)
        #expect((store.releaseForClaim(12)) == true)
        #expect((!store.canPerform(open)) == true)
        #expect((store.sync(12, plan: first, sink: callback)) == true)
        #expect((!store.clear(11)) == true)
        #expect((store.clear(12)) == true)
        #expect(store.plan.isEmpty && store.owner == 0)
    }

    @Test func headlessAppMenusNeverPublishALiveSystemBar() {
        let app = App(title: "Menus", state: 0) { _, _ in el() }
        let shared = app.sharedHandle.shared
        AppMenuBridge.attach([Item(title: "One") { _, _ in }], to: shared, headless: true)
        #expect(!AppMenuBridge.hasApplicationMenubar(shared))
        AppMenuBridge.markRunning(shared, running: false)
        #expect(!AppMenuBridge.hasApplicationMenubar(shared))
        AppMenuBridge.attach([], to: shared, nativeSupported: true)
        #if os(macOS)
        #expect(AppMenuBridge.hasApplicationMenubar(shared))
        #else
        #expect(!AppMenuBridge.hasApplicationMenubar(shared))
        #endif
        AppMenuBridge.markRunning(shared, running: false)
        #expect(!AppMenuBridge.hasApplicationMenubar(shared))
    }
}
