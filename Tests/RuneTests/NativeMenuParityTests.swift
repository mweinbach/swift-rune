import Foundation
import Testing
@testable import Rune

@Suite("Native menu routing, validation and mnemonics")
struct NativeMenuParityTests {
    typealias Item = NativeMenuItem<[String]>

    private func action(_ id: String, title: String? = nil, in location: NativeMenuLocation = .app,
                        after: String? = nil) -> Item {
        Item(id: id, title: title ?? id, location: location, afterId: after) { state, _ in state.append(id) }
    }

    @Test func nestedHandlersUseLeafIDsAndInheritedAvailabilityAtTheSameRevision() throws {
        let shared = AppShared<[String]>()
        let items: [Item] = [
            .submenu(title: "File", items: [
                .submenu(title: "Export", items: [action("pdf", title: "PDF"), action("save", title: "Save")]),
                .separator(),
                .submenu(title: "Offline", enabled: false, items: [action("sync", title: "Sync")]),
            ]),
            .submenu(title: "Elsewhere", items: [action("save-as", title: "Save")]),
        ]
        AppMenuBridge.attach(items, to: shared, headless: true)
        defer { AppMenuBridge.markRunning(shared, running: false) }
        try AppMenuBridge.fire("pdf", for: shared)
        try AppMenuBridge.fire("PDF", for: shared)
        try AppMenuBridge.fire("save-as", for: shared)
        #expect(throws: MenuError.unknownItem("Export")) { try AppMenuBridge.fire("Export", for: shared) }
        #expect(throws: MenuError.disabled("Sync")) { try AppMenuBridge.fire("Sync", for: shared) }
        #expect(throws: MenuError.ambiguousTitle("Save")) { try AppMenuBridge.fire("Save", for: shared) }
        let host = Runtime(state: [String](), viewport: Vec2(20, 20)) { _, _ in el() }
        _ = shared.applyStateUpdates(to: host, at: 0)
        #expect(host.state == ["pdf", "pdf", "save-as"])
        try AppMenuBridge.fire("pdf", for: shared)
        try AppMenuBridge.setMenu([], for: shared)
        _ = shared.applyStateUpdates(to: host, at: 1)
        #expect(host.state == ["pdf", "pdf", "save-as"])
    }

    @Test func invalidReplacementsNeverDisplaceTheWorkingAboutAction() throws {
        let shared = AppShared<[String]>()
        let about = Item.about(title: "About Rune", id: "about") { state, _ in state.append("about") }
        AppMenuBridge.attach([about], to: shared, headless: true)
        defer { AppMenuBridge.markRunning(shared, running: false) }
        var placed = about
        placed.afterId = "save"
        let invalid: [[Item]] = [
            [about, about], [about.alternate()], [placed], [.submenu(title: "Child", items: [about])],
            [.submenu(title: "Child", items: [action("other", in: .dock)])],
            [.submenu(title: "Child", items: [action("other", in: .named("File"))])],
            [.submenu(title: "   ", items: [action("name")])],
            [action("duplicate"), .submenu(title: "Child", items: [action("duplicate")])],
        ]
        let before = AppMenuBridge.snapshot(for: shared).revision
        for replacement in invalid {
            #expect(throws: MenuError.self) { try AppMenuBridge.setMenu(replacement, for: shared) }
            #expect(AppMenuBridge.snapshot(for: shared).revision == before)
        }
        try AppMenuBridge.fire("About Rune", for: shared)
        let host = Runtime(state: [String](), viewport: Vec2(20, 20)) { _, _ in el() }
        _ = shared.applyStateUpdates(to: host, at: 0)
        #expect(host.state == ["about"])
    }

    @Test func nestedAnchorsChainInSubmissionOrderAcrossDesktopPresenters() throws {
        let children = [action("first"), action("last"), action("second", after: "first"),
                        action("third", after: "first"), action("end", after: "absent")]
        let items: [Item] = [.submenu(title: "Export", location: .named("File"), items: children)]
        let snapshot = DesktopMenuSnapshot(revision: 1, items: items, applicationTitle: "Editor")
        let desktop = try #require(snapshot.sections.first?.items.first?.submenu)
        let plan = Win32MenuBar.plan(items) { $0 }
        guard case .submenu(_, _, let entries)? = plan.tops.first?.entries.first else {
            Issue.record("Missing Export submenu")
            return
        }
        let expected = ["first", "second", "third", "last", "end"]
        #expect(desktop.map(\.id) == expected)
        #expect(entries.compactMap { if case .action(_, let label, _) = $0 { label } else { nil } } == expected)
    }

    @Test func mnemonicEscapingHandlesUnicodeMissingKeysAndShortcutColumns() {
        #expect(Win32MenuBar.formatTitle("Save & Close", accessKey: "c") == "Save && &Close")
        #expect(Win32MenuBar.formatTitle("Save As", accessKey: "a") == "S&ave As")
        #expect(Win32MenuBar.formatTitle("A\tB", accessKey: "b") == "A &B")
        #expect(Win32MenuBar.formatTitle("ファイル", accessKey: "f") == "ファイル(&F)")
        #expect(Win32MenuBar.formatTitle("ファイル(F)", accessKey: "f") == "ファイル(&F)")
        #expect(Win32MenuBar.formatTitle("Öffnen", accessKey: "ö") == "&Öffnen")
        for key: Character in [" ", "\t", "\n", "\u{00}", "&"] {
            #expect(Win32MenuBar.formatTitle("Save & Close", accessKey: key) == "Save && Close")
            #expect(PopupMenuItem(id: "save", title: "Save").accessKey(key).accessKeyChar == nil)
        }
        let chord = Chord(parsing: "mod+s")
        #expect(Win32MenuBar.formatItemLabel("Save & Close", accessKey: "c", equivalent: chord) == "Save && &Close\tCtrl+S")
    }

    @Test func applicationAndPopupMenusPreserveOriginalTitlesAndExplicitAccessKeys() throws {
        let items: [Item] = [
            action("New", in: .named("File")).accessKey("n").menuAccessKey("f"),
            action("Save & Close", in: .named("File")).accessKey("c").menuAccessKey("x"),
            .submenu(title: "Export", location: .named("File"), items: [action("PDF").accessKey("p")]).accessKey("e"),
            action("Copy & Paste", in: .named("Edit & More")),
        ]
        let plan = Win32MenuBar.plan(items) { $0 }
        #expect(plan.tops.map(\.title) == ["&File", "Edit && More"])
        guard case .submenu(let label, _, let children)? = plan.tops.first?.entries.last,
              case .action(_, let action, _)? = children.first else {
            Issue.record("Missing keyed Export entry")
            return
        }
        #expect(label == "&Export")
        #expect(action == "&PDF")
        let item = PopupMenuItem(id: "save", title: "Save & Close").accessKey("c")
        let popup = PopupMenu().item(item).submenu("More", PopupMenu().accessKey("m"))
        let json = try #require(popup.toJSONObject()["items"] as? [[String: Any]])
        #expect(json.first?["title"] as? String == "Save & Close")
        #expect(json.first?["accessKey"] as? String == "c")
        #expect(json.last?["accessKey"] as? String == "m")
        #expect(popup.accessKeyChar == nil)
    }

    @Test func navigationRepeatsRespectTrackingModalsUserOverridesAndExtraFlags() throws {
        var monitor = MenuRepeat()
        let shift = MenuKeyEquivalent.shiftMask, function = UInt(1 << 23)
        let tab = try #require(monitor.candidate("\u{19}", modifiers: shift | function, repeated: true, modal: false))
        #expect(MenuRepeat.matches(tab, key: "\t", modifiers: shift, userOverride: nil))
        #expect(!MenuRepeat.matches(tab, key: "\t", modifiers: 0, userOverride: nil))
        #expect(!MenuRepeat.matches(tab, key: "\t", modifiers: shift, userOverride: "p"))
        #expect(monitor.candidate("x", modifiers: 0, repeated: true, modal: false) == nil)
        #expect(monitor.candidate("\t", modifiers: 0, repeated: false, modal: false) == nil)
        #expect(monitor.candidate("\t", modifiers: 0, repeated: true, modal: true) == nil)
        monitor.track(true)
        monitor.track(true)
        monitor.track(false)
        #expect(monitor.candidate("\t", modifiers: 0, repeated: true, modal: false) == nil)
        monitor.track(false)
        monitor.track(false)
        #expect(monitor.trackingDepth == 0)
        for key in ["\t", "\u{f700}", "\u{f701}", "\u{f702}", "\u{f703}", "\u{f729}", "\u{f72b}", "\u{f72c}", "\u{f72d}"] {
            #expect(monitor.candidate(key, modifiers: 0, repeated: true, modal: false)?.key == key)
        }
    }
}
