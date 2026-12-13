// examples/electron-port/src/tests.rs
import Foundation
import Rune
import Testing
@testable import RuneElectronPort

@Suite("Electron desktop migration")
struct WorkspaceTests {
    @Test func links() {
        #expect(parseDeepLink("electronport://open/architecture") == "architecture")
        #expect(parseDeepLink("ELECTRONPORT://open/ipc-notes/?ref=tray#top") == "ipc-notes")
        #expect(parseDeepLink("https://example.com/open/doc") == nil)
        #expect(parseDeepLink("electronport://open/") == nil)
        #expect(parseDeepLink("electronport://open/a/b") == nil)
        #expect(parseDeepLink("electronport://other/a") == nil)
        #expect(slugFromName(" Test__Draft_3-.md", fallback: 2) == "test-draft-3-md")
        #expect(slugFromName("? _ !", fallback: 2) == "doc-2")
        var state = Workspace()
        #expect(state.openDeepLinkState("ipc-notes") == .secondary)
        #expect(state.docs.count == 3)
        #expect(state.openDeepLinkState("architecture_notes") == .main)
        #expect(state.activeDoc(.main).title == "Architecture Notes")
        #expect(state.lastDeepLink == "electronport://open/architecture_notes")
    }

    @Test func savedPlacementIsCompatibleWithRustPrefs() throws {
        let saved = WindowPlacement(position: (120, 80), contentSize: (900, 620), scale: 2,
                                    maximized: true, restore: ((100, 60), (760, 500)))
        let data = Data("[[120,80],[900,620],2,true,false,[[100,60],[760,500]]]".utf8)
        let decoder = JSONDecoder()
        #expect(try decoder.decode(SavedPlacement.self, from: data).value == saved)
        let roundTrip = try JSONEncoder().encode(SavedPlacement(saved))
        #expect(try decoder.decode(SavedPlacement.self, from: roundTrip).value == saved)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var state = Workspace(prefs: .at(url))
        state.recordPlacement(.main, .init())
        state.recordPlacement(.main, saved)
        state.recordPlacement(.secondary, .init(position: (-20, 10)))
        state.flushPlacementsOnQuit()
        let loaded = Workspace(prefs: .at(url))
        #expect(loaded.placements[.main] == saved)
        #expect(loaded.placements[.secondary] == WindowPlacement(position: (-20, 10)))
    }

    private func click(_ rt: Runtime<Workspace>, _ key: String) throws {
        let point = try #require(rt.find(key), "Missing control \(key)")
        let now = rt.currentTime
        rt.pointerDown(at: point, at: now + 0.001)
        rt.pointerUp(at: point, at: now + 0.002)
        _ = rt.frame(at: now + 0.02)
    }

    @Test func unsavedCloseAndQuitDeferUntilSaved() throws {
        let rt = RuneElectronPortApp.makeApp().headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.state.unsavedCount == 0)
        try click(rt, "toggle-dirty")
        #expect(rt.state.unsavedCount == 1)
        #expect(rt.requestClose() == .defer)
        _ = rt.frame(at: 0.2)
        #expect(rt.state.prompt == .close(.main))
        #expect(rt.find("unsaved-dialog") != nil)
        #expect(rt.requestQuit() == .defer)
        _ = rt.frame(at: 0.3)
        #expect(rt.state.prompt == .quit)
        rt.update { $0.saveAll(&$1) }
        _ = rt.frame(at: 0.4)
        #expect(rt.state.unsavedCount == 0)
        #expect(rt.requestClose() == .close)
        #expect(rt.requestQuit() == .quit)
    }

    @Test func twoWindowsEditTheSameWorkspace() throws {
        let rt = RuneElectronPortApp.makeApp().headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.sharedWindowKeys() == ["secondary"])
        #expect(rt.find("doc-row-0") != nil)
        #expect(rt.find("doc-row-2") != nil)
        try rt.withWindow("secondary") { win in
            _ = win.frame(at: 0)
            #expect(win.find("doc-editor") != nil)
            #expect(win.find("taskbar-badge") != nil)
            try click(win, "doc-row-2")
            try click(win, "toggle-dirty")
            #expect(win.state.activeDoc(.secondary).dirty)
            #expect(win.windowTitle?.contains("Secondary window") == true)
        }
        #expect(rt.state.mainDoc == 0)
        #expect(rt.state.secondaryDoc == 2)
        #expect(rt.state.docs[2].dirty)
        #expect(!rt.requestCloseWindow("secondary"))
        _ = rt.frame(at: 0.1)
        #expect(rt.state.prompt == .close(.secondary))
        #expect(rt.find("unsaved-dialog") == nil)
        try rt.withWindow("secondary") { win in
            _ = win.frame(at: 0.1)
            try click(win, "prompt-cancel")
            #expect(win.state.prompt == .none)
        }
        rt.update { state, tx in state.openDeepLink("electronport://open/packaging", &tx) }
        #expect(rt.focusedWindowKey() == "secondary")
        #expect(rt.state.docs.count == 3)
    }

    @Test func documentsAndMenuCommands() throws {
        let rt = RuneElectronPortApp.makeApp().headlessRuntime()
        _ = rt.frame(at: 0)
        let items = nativeMenuItems()
        let create = try #require(items.first { $0.id == "file-new" })
        rt.update(create.action)
        _ = rt.frame(at: 0.1)
        #expect(rt.state.activeDoc(.main).title == "Draft 4")
        #expect(rt.state.activeDoc(.main).dirty)
        rt.update { s, tx in s.duplicateDoc(3, .main, &tx) }
        #expect(rt.state.activeDoc(.main).title == "Draft 4 (Copy)")
        rt.update { s, tx in
            for _ in 0..<8 { s.deleteDoc(0, .main, &tx) }
        }
        #expect(rt.state.docs.count == 1)
        #expect(rt.state.mainDoc == 0 && rt.state.secondaryDoc == 0)
        #expect(trayIcon(quiet: true).isValid)
        #expect(trayIcon(quiet: false).isTemplate)
        #expect(trayMenu(quiet: false) != trayMenu(quiet: true))
    }
}
