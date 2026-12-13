// platform/web_math/{history,lifecycle}_tests.rs and platform/network.rs
import Foundation
import Testing
@testable import Rune

@MainActor @Suite("Web navigation and page lifetime")
struct WebHistoryTests {
    @Test func resolvesOriginsAndPathComponents() {
        let base = "https://app.example/docs/guide/intro?a=1#old"
        for (input, expected) in [
            ("/notes/42", "/notes/42"), ("/notes/../items/./7", "/items/7"),
            ("next", "/docs/guide/next"), ("../api?v=2#sec", "/docs/api?v=2#sec"),
            ("?tab=edit", "/docs/guide/intro?tab=edit"), ("#summary", "/docs/guide/intro?a=1#summary"),
            ("../..", "/"), ("next/.", "/docs/guide/next/"), ("../../../x//y/", "/x/y/")
        ] {
            #expect(WebHistoryURL.resolve(base: base, target: input) == "https://app.example" + expected)
        }
        for (from, to) in [
            (base, "https://APP.EXAMPLE:443/same"),
            ("HTTP://a.test:80/start", "http://A.test/end"),
            ("https://user:pass@a.test", "https://a.test/b"),
            ("https://[::1]:8443/a", "https://[::1]:8443/b")
        ] {
            #expect(WebHistoryURL.resolve(base: from, target: to) == to)
        }
        for to in ["http://app.example", "https://app.example:8080", "https://sub.app.example", "https://other.example"] {
            #expect(WebHistoryURL.resolve(base: base, target: to) == nil)
        }
        #expect(WebHistoryURL.resolve(base: "https://app.example", target: "?q") == "https://app.example/?q")
        #expect(WebHistoryURL.resolve(base: nil, target: "../book") == "../book")
    }

    @Test func headlessRouterInvalidatesOnlyDependentMemosAndObservesUserChanges() {
        var current: String?
        let rt = App(title: "Router", state: [String]()) { _, cx in
            let heading: El<[String]> = memo("url", deps: 1) {
                current = cx.currentURL()
                return text(current ?? "empty")
            }
            let footer: El<[String]> = memo("footer", deps: 1) { text("footer") }
            return col().child(heading).child(footer)
        }.onUrlChange { log, url, tx in
            log.append(url)
            if url.hasSuffix("/legacy") { try? tx.replaceURL("/canonical") }
        }.headlessRuntime(size: Vec2(240, 180))
        #expect(rt.setCurrentURL("https://app.example/docs/start"))
        _ = rt.frame(at: 0)
        #expect(current == rt.currentURL() && rt.memo.builds == 2)
        rt.update { _, tx in
            try? tx.pushUrl("/notes/7")
            try? tx.replaceURL("?tab=edit#bio")
            try? tx.pushURL("https://elsewhere.test/x")
        }
        let final = "https://app.example/notes/7?tab=edit#bio"
        #expect(rt.currentUrl() == final && rt.state.isEmpty)
        #expect(rt.takeHistoryRequests() == [
            HistoryRequest(url: "https://app.example/notes/7", action: .push),
            HistoryRequest(url: final, action: .replace)
        ])
        #expect(rt.takeHistoryRequests().isEmpty)
        _ = rt.frame(at: 0.1)
        #expect(current == final && rt.memo.builds == 3)
        #expect(!rt.notifyURLChange(final))
        #expect(!rt.notifyURLChange(""))
        #expect(rt.notifyUrlChange("https://app.example/start"))
        #expect(!rt.notifyURLChange("https://app.example/start"))
        #expect(rt.notifyURLChange("https://app.example/legacy"))
        #expect(rt.state == ["https://app.example/start", "https://app.example/legacy"])
        _ = rt.frame(at: 0.2)
        #expect(current == "https://app.example/canonical")
        #expect(rt.setCurrentUrl("") && rt.currentURL() == nil)
        #expect(!rt.setCurrentURL(nil))
    }

    @Test func rejectsInvalidLinksAndIgnoresHistoryInNativeWindows() {
        var tx = Tx()
        #expect(throws: OpenUrlError.empty) { try tx.pushURL("") }
        #expect(throws: OpenUrlError.unsupportedScheme("javascript")) { try tx.pushURL("javascript:alert(1)") }
        #expect(throws: OpenUrlError.unsupportedScheme("mailto")) { try tx.replaceUrl("MAILTO:user@example.com") }
        #expect(throws: OpenUrlError.invalid) { try tx.replaceURL("//evil.example/path") }
        #expect(throws: OpenUrlError.invalid) { try tx.replaceURL("/path%ZZ") }
        let rt = Runtime(state: (), viewport: Vec2(100, 80)) { _, _ in el() }
        rt.urlOpener.headless = false
        rt.update { _, tx in try? tx.pushURL("/local") }
        #expect(rt.currentURL() == nil && rt.takeHistoryRequests().isEmpty)
    }

    @Test func browserUpdatesAfterSuccessOnlyAndFlushesOncePerPage() throws {
        struct State {
            var urls: [String] = []
            var statuses: [NetworkStatus] = []
            var quits = 0
        }
        let app = App(title: "Page", state: State()) { _, cx in text(cx.currentUrl() ?? "-") }
            .confirmLeave(true)
            .onURLChange { state, url, _ in state.urls.append(url) }
            .onNetworkChange { state, status, _ in state.statuses.append(status) }
            .onQuit { state, tx in state.quits += 1; tx.setConfirmLeave(false) }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        let rt = host.runtime
        @discardableResult
        func send(_ payload: String) -> Bool { session.send(Data(payload.utf8), at: 0) }
        struct Effects: Decodable { let history: [HistoryRequest]; let confirmLeave: Bool }
        func effects() throws -> Effects {
            try JSONDecoder().decode(Effects.self, from: #require(session.takePageEffects()))
        }
        #expect(try effects().confirmLeave)
        #expect(session.takePageEffects() == nil)
        #expect(send(#"{"kind":"browserURL","text":"https://test.app/start"}"#))
        rt.update { _, tx in try? tx.pushURL("/write") }
        #expect(rt.currentURL() == "https://test.app/start")
        #expect(try effects().history == [HistoryRequest(url: "/write", action: .push)])
        send(#"{"kind":"browserURL","text":"https://test.app/write","navigation":false}"#)
        #expect(rt.state.urls.isEmpty)
        send(#"{"kind":"browserURL","text":"https://test.app/start","navigation":true}"#)
        #expect(rt.state.urls == ["https://test.app/start"])
        send(#"{"kind":"network","online":true,"connection":" CELLULAR ","saveData":true}"#)
        send(#"{"kind":"network","online":false,"connection":"wifi","saveData":true}"#)
        send(#"{"kind":"network","connection":"none"}"#)
        #expect(rt.state.statuses == [.init(expensive: true, constrained: true, kind: .cellular), .offline])
        #expect(send(#"{"kind":"pagehide"}"#))
        #expect(!send(#"{"kind":"pagehide"}"#))
        #expect(try effects().confirmLeave == false)
        send(#"{"kind":"pageshow","persisted":false}"#)
        send(#"{"kind":"pagehide"}"#)
        #expect(rt.state.quits == 1)
        send(#"{"kind":"pageshow","persisted":true}"#)
        send(#"{"kind":"pagehide"}"#)
        session.closeCanvas()
        #expect(rt.state.quits == 2)
    }

    @Test func quitAndDisposeCannotDoubleFlush() {
        let host = WebAppHost(app: App(title: "Page", state: 0) { _, _ in el() }
            .onQuit { count, _ in count += 1 })
        let session = WebBrowserSession(host)
        host.runtime.quitRequested = true
        _ = session.takePageEffects()
        #expect(host.runtime.state == 1)
        session.closeCanvas()
        _ = session.send(Data(#"{"kind":"pageshow","persisted":true}"#.utf8), at: 0)
        _ = session.send(Data(#"{"kind":"pagehide"}"#.utf8), at: 0)
        #expect(host.runtime.state == 1)
    }

    @Test func webNetworkClassification() {
        #expect(WebMath.networkStatus(connection: "eTHERnet") == .onlineWith(.wired))
        #expect(WebMath.networkStatus(connection: " wifi ") == .onlineWith(.wifi))
        #expect(WebMath.networkStatus(connection: "unknown") == .unknown)
        for type in ["wimax", "bluetooth", "other"] {
            #expect(WebMath.networkStatus(connection: type) == .onlineWith(.other))
        }
        #expect(WebMath.networkStatus(online: false, connection: "cellular", saveData: true) == .offline)
    }
}

extension WebHistoryTests {
    @Test func recoverablePanicPublishesOnceAndClearsWithoutRepeatingTheHook() throws {
        struct Effects: Decodable {
            struct Report: Decodable { let message, phase: String }
            let panic: Report?
            let panicked: Bool
        }
        let app = App(title: "Panic", state: [String]()) { _, _ in el() }
            .recoverPanics(true)
            .onPanic { state, report, _ in state.append(report.message) }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        func take() throws -> Effects {
            try JSONDecoder().decode(Effects.self, from: #require(session.takePageEffects()))
        }
        _ = session.takePageEffects()
        #expect(host.runtime.reportPanic(.handler, message: "retry", at: 1))
        let raised = try take()
        #expect(raised.panic?.message == "retry" && raised.panic?.phase == "handler")
        #expect(raised.panicked)
        #expect(session.takePageEffects() == nil)
        host.runtime.recoverPanic(at: 2)
        let cleared = try take()
        #expect(!cleared.panicked && cleared.panic == nil)
        #expect(session.takePageEffects() == nil)
        #expect(host.runtime.state == ["retry"])
    }
}
