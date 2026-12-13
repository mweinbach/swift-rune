import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Ordered host link dispatch")
struct HostedLinkTests {
    private func runtime() -> Runtime<Int> {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(140, 60)) { s, _ in text("Links \(s)") }
        rt.urlOpener.headless = false
        return rt
    }

    @Test func preservesOrderAcrossMergesAndDefersNestedRequests() throws {
        let rt = runtime()
        var a = Tx(), b = Tx()
        try a.openUrl("https://example.com/start")
        try a.openUrlThen("https://example.com/first") { (state: inout Int, result, tx) in
            if case .success = result { state += 1 }
            try? tx.openUrl("https://example.com/follow-up")
        }
        try b.openUrlRedacted("https://example.com/secret")
        try b.openUrlSameTabThen("https://example.com/last") { (state: inout Int, result, _) in
            if case .success = result { state += 10 }
        }
        a.merge(b)
        rt.update { _, tx in tx.merge(a) }
        _ = rt.frame(at: 0)
        var opened: [OpenUrlRequest] = []
        rt.flushHostedLinks { link, reply in
            opened.append(link)
            reply(.success(()))
            reply(.success(()))
        }
        #expect(opened.map(\.url) == ["https://example.com/start", "https://example.com/first",
            "https://example.com/secret", "https://example.com/last"])
        #expect(opened.last?.sameTab == true)
        #expect(opened[2].redactLogs)
        #expect(rt.state == 11)
        #expect(rt.hasPendingCommit)
        rt.flushHostedLinks { link, reply in
            opened.append(link)
            reply(.success(()))
        }
        #expect(opened.last?.url == "https://example.com/follow-up")
        #expect(opened.count == 5)
    }

    @Test func copiesShareOneAnswerEvenWhenCompletedInReverseOrder() throws {
        let rt = runtime()
        var a = Tx()
        try a.openUrlRedactedThen("https://example.org/token") { (state: inout Int, result, _) in
            if case .success = result { state += 1 }
        }
        rt.update { _, tx in tx.merge(a); tx.merge(a) }
        var replies: [HostedLinkReply] = []
        rt.flushHostedLinks { _, reply in replies.append(reply) }
        try #require(replies.count == 2)
        for reply in replies.reversed() { reply(.success(())) }
        #expect(rt.state == 1)
        #expect(rt.sync2921.inFlightOpenUrlThen.isEmpty)
    }

    @Test func syntheticDialogsCannotDrainGenuineRequests() throws {
        let rt = runtime()
        rt.update { _, tx in
            _ = tx.openPath("folder/item")
            try? tx.openUrlThen("https://example.org/genuine") { (state: inout Int, result, _) in
                if case .success = result { state += 1 }
            }
        }
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in
                _ = tx.revealPath("discard")
                try? tx.openUrlThen("https://example.org/synthetic") { (state: inout Int, result, _) in
                    if case .failure = result { state += 10 }
                }
            }
            #expect(rt.takeOpenUrlThen().isEmpty)
            #expect(rt.takePathRequests().isEmpty)
            rt.flushHostedLinks { _, _ in Issue.record("Suppressed link reached native host") }
        }
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.state == 10)
        if OpenPathValidation.isSupportedPlatform {
            #expect(rt.takePathRequests() == [PathRequest(path: "folder/item", action: .open)])
        }
        rt.flushHostedLinks { link, reply in
            #expect(link.url == "https://example.org/genuine")
            reply(.success(()))
        }
        #expect(rt.state == 11)
    }

    @Test func sameTabRouterAndBlockedTabReachTheWASISession() throws {
        var routed: [String] = []
        let app = App<Int>(state: 0) { _, _ in el() }.sameTabRouter { routed.append($0); return true }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        host.runtime.update { _, tx in
            try? tx.openUrlSameTab("https://example.org/routed")
            try? tx.openUrlRedactedThen("https://example.org/popup") { (state: inout Int, result, _) in
                if case .failure(.failed(let message)) = result, message.contains("click or key press") { state += 1 }
            }
        }
        let data = try #require(session.takeLinks())
        let list = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        try #require(list.count == 2)
        #expect(list[0]["sameTab"] as? Bool == true)
        #expect(session.routeLink("https://example.org/routed"))
        #expect(routed == ["https://example.org/routed"])
        let id = try #require((list[1]["id"] as? String).flatMap(UInt64.init))
        session.resolveLink(id, 1)
        session.resolveLink(id, 0)
        #expect(host.runtime.state == 1)
        #expect(session.takeLinks() == nil)
    }
}
