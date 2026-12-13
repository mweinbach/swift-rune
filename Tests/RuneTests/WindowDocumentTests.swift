import Foundation
import Testing
@testable import Rune
#if os(macOS)
import AppKit
#endif

@MainActor
@Suite("macOS represented files and document titles")
struct WindowDocumentTests {
    @Test func fileNamesAndDirectoryHintsDoNotDependOnDiskContents() {
        #expect(normalizeRepresentedFile(nil) == nil)
        #expect(normalizeRepresentedFile("") == nil)
        #expect(representedFileTitle(nil) == nil)
        #expect(representedFileTitle("") == nil)
        #expect(representedFileTitle("/") == "/")
        #expect(representedFileTitle("/tmp/no directory/../") == "/tmp/no directory/../")
        #expect(representedFileTitle("/tmp/Ångström/./") == "Ångström")
        #expect(representedFileTitle("notes") == "notes")
        #expect(representedPathIsDir("/tmp/nonexistent/"))
        #expect(!representedPathIsDir("/tmp/nonexistent"))
    }

    @Test func proxyTitlesRestoreTheMostRecentApplicationTitleOnClear() {
        let document = WindowDocument(title: "Draft", options: MacWindowOptions(
            representedFile: "/tmp/Original.md", titleFromFile: true, documentEdited: false))
        let target = NSObject()
        let initial = document.changes(target: target, requestedTitle: "Draft", file: nil, dirty: nil)
        #expect(initial == WindowDocument.Changes(
            title: "Original.md", represented: .some("/tmp/Original.md"), edited: false))
        #expect(document.changes(target: target, requestedTitle: "Draft", file: nil, dirty: false)
            == WindowDocument.Changes())

        let url = URL(fileURLWithPath: "/tmp/My Files/🚲", isDirectory: true)
        let changed = document.changes(target: target, requestedTitle: "Working", file: .some(url), dirty: true)
        #expect(changed == WindowDocument.Changes(
            title: "🚲", represented: .some("/tmp/My Files/🚲/"), edited: true))
        let repeatUpdate = document.changes(target: target, requestedTitle: "Working", file: nil, dirty: nil)
        #expect(repeatUpdate == WindowDocument.Changes())

        let recreated = NSObject()
        let replay = document.changes(target: recreated, requestedTitle: "Working", file: nil, dirty: nil)
        #expect(replay == changed)
        let clear = document.changes(target: recreated, requestedTitle: nil, file: .some(nil), dirty: false)
        #expect(clear == WindowDocument.Changes(title: "Working", represented: .some(nil), edited: false))
        #expect(document.changes(target: recreated, requestedTitle: nil, file: .some(nil), dirty: false)
            == WindowDocument.Changes())
    }

    @Test func aProxyAloneDoesNotChangeTheTitle() {
        let document = WindowDocument(title: "Notebooks", options: MacWindowOptions(
            representedFile: "", titleFromFile: false))
        let target = NSObject()
        let initial = document.changes(target: target, requestedTitle: nil, file: nil, dirty: nil)
        #expect(initial == WindowDocument.Changes(title: "Notebooks", represented: .some(nil)))
        let url = URL(fileURLWithPath: "/tmp/paper.rune", isDirectory: false)
        let change = document.changes(target: target, requestedTitle: nil, file: .some(url), dirty: true)
        #expect(change == WindowDocument.Changes(represented: .some(url.path), edited: true))
        let clear = document.changes(target: target, requestedTitle: nil, file: .some(nil), dirty: nil)
        #expect(clear == WindowDocument.Changes(represented: .some(nil)))
    }

    #if os(macOS)
    @Test func nativeWindowsApplySetupOverridesAndReplayDocumentState() {
        _ = NSApplication.shared
        func makeWindow() -> NSWindow {
            NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                     styleMask: [.titled, .closable], backing: .buffered, defer: false)
        }
        let runtime = Runtime(state: (), viewport: Vec2(200, 100)) { _, _ in el() }
        let options = MacWindowOptions(representedFile: "/tmp/Initial.md", titleFromFile: true, documentEdited: false)
        let override = URL(fileURLWithPath: "/tmp/Résumé.md", isDirectory: false)
        runtime.update { _, tx in
            tx.setRepresentedFile(override)
            tx.setDocumentEdited(true)
        }
        let first = makeWindow()
        runtime.attachDocument(options, title: "Untitled", to: first)
        #expect(first.representedURL == override)
        #expect(first.title == "Résumé.md")
        #expect(first.isDocumentEdited)
        #expect(runtime.takeRepresentedFile() == nil)
        #expect(runtime.takeDocumentEdited() == nil)
        let second = makeWindow()
        runtime.attachDocument(options, title: "Untitled", to: second)
        #expect(second.representedURL == override)
        #expect(second.title == "Résumé.md")
        #expect(second.isDocumentEdited)
        runtime.update { _, tx in
            tx.setWindowTitle("Blank")
            tx.setRepresentedFile(nil)
            tx.setDocumentEdited(false)
        }
        _ = runtime.applyMacShellRequests(to: second, launcher: false)
        #expect(second.representedURL == nil)
        #expect(second.title == "Blank")
        #expect(!second.isDocumentEdited)
    }
    #endif
}
