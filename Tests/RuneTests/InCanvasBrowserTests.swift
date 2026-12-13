import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Browser child window callbacks")
struct InCanvasBrowserTests {
    private struct Document {
        var count = 0
        var key = ""
        var edit = TextEdit("Draft")
        var picked: [String] = []
    }

    private typealias Browser = (host: WebAppHost<Document>, session: WebBrowserSession,
                                 child: Runtime<Document>, window: WindowHandle)

    private func makeBrowser(editor: Bool = false) throws -> Browser {
        var main = App(title: "Main", size: Vec2(500, 320), state: Document()) { _, _ in
            el().sizeFull().bg(.black).onPress { state, _ in state.count += 1 }
        }
        let app = App(title: "Child", size: Vec2(220, 160), state: Document()) { _, _ in
            if editor { return textInput(key: "draft", \.edit).size(150, 42) }
            return el().sizeFull().bg(.white).onPress { state, _ in state.count += 1 }
        }.onKey { state, _, _ in state.count += 10; return true }
        let (_, handle) = main.window(AppWindowSpec.fromApp("child", app).logicalPosition((40, 20)))
        let host = WebAppHost(app: main)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0, force: true)
        let child = try #require(host.inCanvas?.focusedClient as? InCanvasClient<Document>)
        return (host, session, child.host.runtime, handle)
    }

    @discardableResult
    private func send(_ value: [String: Any], to browser: Browser, at time: Double = 0.01) throws -> Bool {
        let payload = try JSONSerialization.data(withJSONObject: value)
        return browser.session.send(payload, at: time)
    }

    private func press(_ browser: Browser, x: Int, y: Int, time: Double) throws {
        for (offset, phase) in ["pointerdown", "pointerup"].enumerated() {
            _ = try send(["kind": phase, "pointerType": "mouse", "button": "primary", "x": x, "y": y],
                         to: browser, at: time + Double(offset) * 0.001)
        }
        _ = try browser.session.renderFrame(at: time + 0.01)
    }

    @Test func oneRecipientForPressAndKeyboardFocus() throws {
        let browser = try makeBrowser()
        defer { browser.session.closePresentation() }
        try press(browser, x: 76, y: 72, time: 0.01)
        #expect(browser.child.state.count == 1 && browser.host.runtime.state.count == 0)
        #expect(try send(["kind": "key", "key": "x", "code": "KeyX"], to: browser, at: 0.05))
        #expect(browser.child.state.count == 11 && browser.host.runtime.state.count == 0)
        try press(browser, x: 350, y: 120, time: 0.1)
        #expect(browser.host.inCanvas?.primaryFocused == true)
        #expect(browser.child.state.count == 11 && browser.host.runtime.state.count == 1)
        try press(browser, x: 245, y: 34, time: 0.2)
        // App.window registers a secondary. Closing hides it and preserves its runtime.
        #expect(!browser.window.isClosed && !browser.window.isReady)
        #expect(browser.host.inCanvas?.hasVisible == false)
        browser.window.show()
        _ = try browser.session.renderFrame(at: 0.3, force: true)
        #expect(browser.window.isReady && browser.child.state.count == 11)
        #expect(browser.host.runtime.state.count == 1)
    }

    @Test func shareRepliesFollowTheirOriginalWindowAfterFocusChanges() throws {
        let browser = try makeBrowser()
        defer { browser.session.closePresentation() }
        for (runtime, name) in [(browser.child, "Child"), (browser.host.runtime, "Primary")] {
            runtime.update { _, tx in
                tx.share(Share().text(name), at: Vec2(23, 42)) { (state: inout Document, answer, _) in
                    switch answer {
                    case .success(let service): state.key = service ?? "cancel"
                    case .failure: state.key = "failed"
                    }
                }
            }
        }
        let data = try #require(browser.session.takeShares())
        let batch = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        try #require(batch.count == 2)
        #expect(batch[0]["text"] as? String == "Primary")
        #expect(batch[1]["text"] as? String == "Child")
        let first = try #require(batch[0]["id"] as? String)
        let second = try #require(batch[1]["id"] as? String)
        #expect(first != second)
        try press(browser, x: 350, y: 120, time: 0.02)
        #expect(try send(["kind": "shareReply", "id": second, "service": "navigator.share"], to: browser, at: 0.04))
        #expect(try send(["kind": "shareReply", "id": first, "cancel": true], to: browser, at: 0.05))
        _ = try browser.session.renderFrame(at: 0.06, force: true)
        #expect(browser.child.state.key == "navigator.share")
        #expect(browser.host.runtime.state.key == "cancel")
        #expect(try !send(["kind": "shareReply", "id": second, "cancel": true], to: browser, at: 0.07))
    }

    @Test func menuAnchorMovesToCanvasAndReplyReturnsToChildOnce() throws {
        let browser = try makeBrowser()
        defer { browser.session.closePresentation() }
        browser.child.update { _, tx in
            tx.popupMenu(PopupMenu().item("copy", "Copy"), at: Vec2(16, 28)) { (state: inout Document, choice, _) in
                state.key = choice ?? "cancel"
            }
        }
        #expect(browser.child.popupWaitsForLayout)
        _ = try browser.session.renderFrame(at: 0.005, force: true)
        let data = try #require(browser.session.takePopup())
        let menu = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let token = try #require(menu["token"] as? String)
        #expect(menu["x"] as? Int == 56 && menu["y"] as? Int == 76)
        #expect(!((try send(["kind": "menu", "id": "copy", "token": "1"], to: browser))))
        let pick: [String: Any] = ["kind": "menu", "id": "copy", "token": token]
        #expect(try send(pick, to: browser))
        #expect(try !send(pick, to: browser))
        #expect(browser.child.state.key == "copy" && browser.host.runtime.state.key.isEmpty)
    }

    @Test func deferredRequestsKeepOwnersAcrossFocusChangesAndClosure() throws {
        let browser = try makeBrowser()
        defer { browser.session.closePresentation() }
        for (name, runtime) in [("main", browser.host.runtime), ("child", browser.child)] {
            runtime.update { _, tx in
                tx.pickFiles(FileDialogOptions(title: name)) { (state: inout Document, answer, _) in
                    state.picked = (try? answer.get())?.map(\.name) ?? []
                }
                try? tx.openUrlThen("https://example.org/" + name) { (state: inout Document, answer, _) in
                    if case .success = answer { state.key = name }
                }
            }
        }
        let json = try #require(browser.session.takeLinks())
        let links = try #require(try JSONSerialization.jsonObject(with: json) as? [[String: Any]])
        let childLink = (links.last?["id"] as? String).flatMap(UInt64.init)
        let mainLink = (links.first?["id"] as? String).flatMap(UInt64.init)
        #expect(childLink != mainLink)
        let dialogs = try #require(browser.session.takeFileDialogRequests())
        let batch = try JSONDecoder().decode([WebFileDialogRequest].self, from: dialogs)
        try #require(batch.count == 2 && batch[0].id != batch[1].id)
        #expect(batch.map(\.title) == ["main", "child"])
        try press(browser, x: 350, y: 200, time: 0.1)
        browser.session.resolveLink(try #require(childLink), 0)
        #expect(browser.child.state.key == "child" && browser.host.runtime.state.key.isEmpty)
        for (index, request) in batch.enumerated().reversed() {
            let response: [String: Any] = ["kind": "fileDialog", "id": request.id,
                "files": [["id": 210 + index, "name": "\(index).txt", "size": 10]]]
            #expect(try send(response, to: browser, at: 0.2))
            #expect(try !send(response, to: browser, at: 0.21))
        }
        _ = try browser.session.renderFrame(at: 0.25, force: true)
        #expect(browser.host.runtime.state.picked == ["0.txt"])
        #expect(browser.child.state.picked == ["1.txt"])
        browser.window.close()
        _ = try browser.session.renderFrame(at: 0.3, force: true)
        browser.session.resolveLink(try #require(childLink), 0)
        #expect(browser.host.runtime.state.key.isEmpty)
        browser.session.resolveLink(try #require(mainLink), 0)
        #expect(browser.host.runtime.state.key == "main")
    }

    @Test func editingProxyTransfersBackToPrimaryWhenChildLosesFocus() throws {
        let browser = try makeBrowser(editor: true)
        defer { browser.session.closePresentation() }
        try press(browser, x: 60, y: 60, time: 0.01)
        let focused = try #require(browser.session.takeField())
        let fields = try #require(try JSONSerialization.jsonObject(with: focused) as? [String: Any])
        let input = try #require(fields["field"] as? [String: Any])
        #expect(input["text"] as? String == "Draft")
        try press(browser, x: 400, y: 200, time: 0.1)
        let unfocused = try #require(browser.session.takeField())
        let reset = try #require(try JSONSerialization.jsonObject(with: unfocused) as? [String: Any])
        #expect(reset["field"] == nil || reset["field"] is NSNull)
        #expect(browser.session.takeField() == nil)
    }
}
