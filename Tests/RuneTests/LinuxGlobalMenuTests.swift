import Testing
@testable import Rune

@Suite("Linux global menu planning and export")
struct LinuxGlobalMenuTests {
    typealias Item = NativeMenuItem<[String]>

    private func action(_ id: String, menu: String = "File", title: String? = nil,
                        after: String? = nil, key: String? = nil, keysFirst: Bool = false,
                        enabled: Bool = true, checked: Bool? = nil) -> Item {
        Item(id: id, title: title ?? id, location: .named(menu), afterId: after,
             keyEquivalent: key, keysFirst: keysFirst, enabled: enabled, checked: checked) { state, _ in
            state.append(id)
        }
    }

    @Test func namedMenusAreRankedTranslatedAndChained() {
        var model = LinuxMenuModel()
        let items: [Item] = [
            .about(title: "About") { _, _ in },
            Item(title: "App") { _, _ in },
            Item(title: "Dock", location: .dock) { _, _ in },
            action("manual", menu: "Help"), action("move", menu: "Window"),
            action("build", menu: "Tools"), action("sidebar", menu: "View"),
            action("undo", menu: "Edit"), action("open").menuAccessKey("f"),
            action("close").menuAccessKey("i"), action("recent", after: "open"),
            action("workspace", after: "open"), action("end", after: "missing"),
        ]
        model.update(items, revision: 1) { "L:" + $0 }
        let tops = model.nodes.filter { $0.parent == 0 }
        #expect(tops.compactMap(\.label) == ["L:_File", "L:Edit", "L:Tools", "L:View", "L:Window", "L:Help"])
        let file = model.nodes.filter { $0.parent == tops.first?.id }
        #expect(file.compactMap { model.action($0.id, at: 1) } == ["open", "recent", "workspace", "close", "end"])
        #expect(!model.nodes.contains { $0.label == "App" || $0.label == "About" || $0.label == "Dock" })
    }

    @Test func escapeScalarsAndAddOneMnemonic() {
        let label = LinuxMenuModel.label
        #expect(label("Save_As", nil) == "Save__As")
        #expect(label("Copy\0\tPaste", nil) == "Copy Paste")
        #expect(label("Open & Save", "o") == "_Open & Save")
        #expect(label("Save_As", "a") == "S_ave__As")
        #expect(label("Édition", "é") == "_Édition")
        #expect(label("ファイル", "f") == "ファイル(_F)")
        for invalid: Character in ["_", "&", " "] {
            #expect(label("Save", invalid) == "Save")
        }
    }

    @Test func acceleratorsRespectLayoutKeysFirstAndDisabledAncestors() throws {
        var model = LinuxMenuModel()
        let items: [Item] = [
            action("save", key: "mod+s", keysFirst: true), action("disabled", key: "mod+d", enabled: false),
            .submenu(title: "Offline", location: .named("File"), enabled: false, items: [action("nested", key: "mod+k")]),
            action("help", key: "F1")
        ]
        model.update(items, revision: 3)
        let save = try #require(model.nodes.first { $0.label == "save" })
        let parsed = try #require(save.shortcut)
        #expect(TrayLabelFormatting.dbusMenuShortcut(parsed) == [["Control", "s"]])
        let ctrl = Mods(ctrl: true)
        let logical = KeyEvent(key: .command("s"), mods: ctrl)
        let result = try #require(model.matching(physical: .keyX, logical: logical, mods: ctrl))
        #expect(result.id == "save" && result.keysFirst)
        #expect(model.matching(physical: .keyS, logical: KeyEvent(key: .command("x"), mods: ctrl), mods: ctrl) == nil)
        #expect(model.matching(physical: .keyS, logical: nil, mods: ctrl)?.id == "save")
        #expect(model.matching(physical: .f1, logical: nil, mods: .none)?.id == "help")
        #expect(model.matching(physical: .keyD, logical: nil, mods: ctrl) == nil)
        #expect(model.matching(physical: .keyK, logical: nil, mods: ctrl) == nil)
        let child = try #require(model.nodes.first { $0.label == "nested" })
        #expect(!child.enabled)
        #expect(model.action(child.id, at: 3) == nil)
        #expect(model.action(0, at: 3) == nil && model.action(-1, at: 3) == nil)
    }

    @Test func layoutPropertyAndCallbackRevisionsAreIndependent() throws {
        var model = LinuxMenuModel()
        #expect(model.layoutRevision == 1)
        let empty = model.update([Item](), revision: 1)
        #expect(empty == .unchanged)
        let separator = Item.separator(location: .named("File"))
        let initial = [action("save", key: "mod+s", checked: false), separator]
        let built = model.update(initial, revision: 2)
        #expect(built == .layout && model.layoutRevision == 2)
        let save = try #require(model.nodes.first { $0.label == "save" })
        #expect(save.checked == false)
        let same = model.update(initial, revision: 3)
        #expect(same == .unchanged && model.layoutRevision == 2)
        #expect(model.action(save.id, at: 2) == nil)
        #expect(model.action(save.id, at: 3) == "save")

        let changed = [action("save", title: "Store", enabled: false, checked: true), separator]
        let properties = model.update(changed, revision: 4)
        #expect(properties == .properties && model.layoutRevision == 2)
        let updated = try #require(model.nodes.first { $0.id == save.id })
        #expect(updated.label == "Store" && updated.checked == true && !updated.enabled && updated.shortcut == nil)
        #expect(model.action(save.id, at: 4) == nil)
        let reordered = model.update([separator, changed[0], action("quit")], revision: 5)
        #expect(reordered == .layout && model.layoutRevision == 3)
        #expect(model.nodes.first { $0.label == "Store" }?.id == save.id)
        let changedKind = model.update([separator, action("save"), action("quit")], revision: 6)
        #expect(changedKind == .layout)
        #expect(model.nodes.first { $0.label == "save" }?.id != save.id)
        #expect(model.action(save.id, at: 6) == nil)
    }

    @Test func boundedNestingAndStableSubmenuIdentity() throws {
        var model = LinuxMenuModel()
        var sub = action("leaf", key: "ctrl+s")
        for i in 0..<30 {
            sub = .submenu(id: "branch-\(i)", title: "Nested", location: .named("File"), items: [sub])
        }
        model.update([sub], revision: 1)
        #expect(model.nodes.count == LinuxMenuModel.maxDepth + 1)
        #expect(model.nodes.allSatisfy { $0.submenu })
        #expect(model.matching(physical: .keyS, logical: nil, mods: Mods(ctrl: true)) == nil)
        let ids = model.nodes.map(\.id)
        sub.title = "Renamed"
        let change = model.update([sub], revision: 2)
        #expect(change == .properties)
        #expect(model.nodes.map(\.id) == ids)
    }

    @Test func staleClickCannotFireAReplacement() throws {
        let shared = AppShared<[String]>()
        let original = action("open")
        AppMenuBridge.attach([original], to: shared, headless: true)
        defer { AppMenuBridge.markRunning(shared, running: false) }
        let old = AppMenuBridge.snapshot(for: shared)
        var model = LinuxMenuModel()
        model.update(old.items, revision: old.revision)
        let id = try #require(model.nodes.last?.id)
        #expect(AppMenuBridge.fireIfCurrent(id: "open", revision: old.revision, for: shared))
        let newer = Item(id: "open", title: "open", location: .named("File")) { state, _ in state.append("new") }
        try AppMenuBridge.setMenu([newer], for: shared)
        let latest = AppMenuBridge.snapshot(for: shared)
        let change = model.update(latest.items, revision: latest.revision)
        #expect(change == .unchanged)
        #expect(model.action(id, at: old.revision) == nil)
        #expect(!AppMenuBridge.fireIfCurrent(id: "open", revision: old.revision, for: shared))
        let key = try #require(model.action(id, at: latest.revision))
        #expect(AppMenuBridge.fireIfCurrent(id: key, revision: latest.revision, for: shared))
        let runtime = Runtime(state: [String](), viewport: Vec2(300, 120)) { _, _ in el() }
        _ = shared.applyStateUpdates(to: runtime, at: 0)
        #expect(runtime.state == ["new"])
    }

    @Test func allFourExportConditionsAreRequired() {
        for bits in 0..<16 {
            let state = LinuxMenuExportState(hasMenu: bits & 1 != 0, busServed: bits & 2 != 0,
                                             windowAnnounced: bits & 4 != 0, registrarOwned: bits & 8 != 0)
            #expect(state.isExported == (bits == 15))
        }
    }

    #if os(Linux)
    @Test @MainActor func fallbackDisappearsOnlyWhileGlobalMenuIsAvailable() {
        let shared = AppShared<[String]>()
        let menu = LinuxApplicationMenu(shared: shared, title: "Editor")
        let runtime = Runtime(state: [String](), viewport: Vec2(480, 300)) { _, cx in
            let content: El<[String]> = el().key(cx.hasNativeMenubar() ? "native" : "local")
            return menu.view(content: content, in: &cx)
        }
        menu.runtime = runtime
        AppMenuBridge.attach([action("open")], to: shared)
        defer { AppMenuBridge.markRunning(shared, running: false) }
        menu.refresh()
        runtime.frame(at: 0)
        #expect(runtime.element(byKey: "local") != nil)
        #expect(menu.navigate(KeyEvent(key: .f(10))))
        var state = LinuxMenuExportState(hasMenu: true, busServed: true, windowAnnounced: true, registrarOwned: false)
        menu.applyExportState(state)
        #expect(menu.activeSection != nil)
        state.registrarOwned = true
        menu.applyExportState(state)
        runtime.frame(at: 0.05)
        #expect(menu.activeSection == nil && menu.sections.isEmpty)
        #expect(runtime.element(byKey: "native") != nil)
        #expect(!menu.navigate(KeyEvent(key: .f(10))))
        state.busServed = false
        menu.applyExportState(state)
        runtime.frame(at: 0.1)
        #expect(!menu.sections.isEmpty && runtime.element(byKey: "local") != nil)
    }
    #endif
}
