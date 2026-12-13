import Foundation
import Testing
@testable import Rune

@Suite("Share sheets")
@MainActor struct ShareSheetTests {
    private struct State { var replies: [ShareResult] = [] }

    private static let link = Share().title("Notes").url("https://example.com/notes/42")

    private func runtime() -> Runtime<State> {
        let rt = Runtime<State>(state: State(), viewport: Vec2(160, 80), pixelScale: 2) { _, _ in
            el().key("share").size(100, 40).onPress { _, tx in
                tx.share(Self.link, at: "share", Self.record)
            }
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private static func record(_ state: inout State, _ result: ShareResult, _ tx: inout Tx) {
        state.replies.append(result)
    }

    private func press(_ rt: Runtime<State>) throws {
        let pos = try #require(rt.find("share"))
        rt.pointerMove(to: pos, at: 0.001)
        rt.pointerDown(at: pos, at: 0.002)
        rt.pointerUp(at: pos, at: 0.003)
        _ = rt.frame(at: 0.01)
    }

    @Test func payloadAndErrors() {
        #expect(Share().isEmpty)
        #expect(Share().title("Only title").isEmpty)
        #expect(Share().text("").url("").isEmpty)
        #expect(!Share().text("Hello").isEmpty)
        #expect(!Share().url("https://example.org").isEmpty)
        #expect(!Share().file("notes.pdf").isEmpty)
        #expect(ShareError.empty.description == "nothing to share")
        #expect(ShareError.busy.description == "a share sheet is already open")
        #expect(ShareError.unsupported("not here").description == "sharing is unsupported: not here")
        #expect(ShareError.failed("offline").description == "couldn't share: offline")
    }

    @Test func aShareWaitsForAReplyAndPublishesItsPayload() throws {
        let rt = runtime()
        try press(rt)
        #expect(rt.shareRequested)
        #expect(rt.shareJSON()?["url"] as? String == Self.link.url)
        #expect(rt.shareJSON()?["title"] as? String == "Notes")
        #expect(rt.state.replies.isEmpty)
        try rt.resolveShare(.success("Mail"))
        #expect(rt.shareJSON() == nil)
        #expect(rt.state.replies.isEmpty)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.replies == [.success("Mail")])
        #expect(throws: ShareError.failed("no share sheet is open")) { try rt.resolveShare(.success(nil)) }
    }

    @Test func mergedRequestsCanOnlyClaimTheirCallbackOnce() throws {
        let rt = runtime()
        var first = Tx(), next = Tx()
        first.share(Self.link, at: "share", Self.record)
        next.share(Share().text("More"), at: "share", Self.record)
        rt.update { _, tx in tx.merge(first); tx.merge(next); tx.merge(first) }
        _ = rt.frame(at: 0.01)
        #expect(rt.state.replies == [.failure(.busy)])
        #expect(rt.pendingShare == Self.link)
        try rt.resolveShare(.success(nil))
        rt.update { _, tx in tx.share(Share(), at: "share", Self.record) }
        _ = rt.frame(at: 0.02)
        #expect(rt.state.replies == [.failure(.busy), .success(nil), .failure(.empty)])
        #expect(rt.pendingShare == nil)
    }

    @Test func keyedAnchorInWindowPointsWakesHostExactlyOnce() throws {
        let rt = runtime()
        rt.update { _, tx in tx.share(Self.link.file("notes.pdf"), at: "share", Self.record) }
        let wake = WakeCounter()
        let shown = try #require(rt.takeShare(waker: Waker { wake.increment() }))
        #expect(shown.content.files == ["notes.pdf"])
        let rect = try #require(shown.anchor)
        #expect(rect.width == 100 && rect.height == 40)
        #expect(rt.takeShare() == nil)
        _ = rt.frame(at: 0.01)
        #expect(rt.state.replies.isEmpty)
        shown.reply.send(.success(nil))
        #expect(wake.value == 1 && rt.keysQueued && rt.hasPendingDispatch)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.replies == [.success(nil)])
        #expect(!rt.keysQueued)
    }

    private final class WakeCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    @Test func missingAnchorAndStaleAnswersDoNotStealNewSheets() throws {
        let rt = runtime()
        rt.update { _, tx in tx.share(Self.link, at: Vec2(12, 24), Self.record) }
        let first = try #require(rt.takeShare())
        #expect(first.anchor?.xywh == [12, 24, 0, 0])
        rt.cancelShares()
        #expect(rt.state.replies == [.success(nil)])
        rt.update { _, tx in tx.share(Self.link, at: "missing", Self.record) }
        let second = try #require(rt.takeShare())
        #expect(second.anchor == nil)
        first.reply.send(.success("obsolete"))
        _ = rt.frame(at: 0.01)
        #expect(rt.state.replies == [.success(nil)])
        #expect(rt.pendingShare == Self.link)
        second.reply.send(.success("AirDrop"))
        second.reply.send(.failure(.busy))
        _ = rt.frame(at: 0.02)
        #expect(rt.state.replies == [.success(nil), .success("AirDrop")])
    }

    @Test func hostRefusalAndOverlayRefusalRunAsInput() throws {
        let rt = runtime()
        try press(rt)
        #expect(rt.refuseShare("no share sheet here"))
        _ = rt.frame(at: 0.02)
        #expect(rt.state.replies == [.failure(.unsupported("no share sheet here"))])
        rt.nativeOverlay = true
        rt.update { _, tx in tx.share(Self.link, at: "share", Self.record) }
        #expect(rt.pendingShare == nil)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.replies.last == .failure(.unsupported("overlays cannot show a share sheet")))
    }

    @Test func embeddedHostKeepsRequestsOnlyWhenOptedIn() throws {
        let rt = runtime()
        try press(rt)
        rt.flushEmbeddedRequests(at: 0.011)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.replies == [.failure(.unsupported("share sheets are unsupported in embedded views"))])
        rt.shareSheets = true
        rt.update { _, tx in tx.share(Self.link, at: "share", Self.record) }
        rt.flushEmbeddedRequests(at: 0.03)
        #expect(rt.pendingShare == Self.link)
        rt.cancelShares()
        #expect(rt.state.replies.last == .success(nil))
    }

    @Test func offscreenWakeCannotDismissOrPresentARealShare() throws {
        let rt = runtime()
        try press(rt)
        OffscreenScope.suppressDialogs {
            rt.update { _, tx in tx.share(Share().text("synthetic"), at: "share", Self.record) }
            #expect(rt.takeShare() == nil)
            #expect(!rt.refuseShare("no owner"))
        }
        #expect(rt.refuseOffscreenDialogs())
        #expect(rt.state.replies == [.failure(.unsupported("offscreen input cannot open a share sheet"))])
        #expect(rt.takeShare()?.content == Self.link)
        rt.cancelShares()
        #expect(rt.state.replies.last == .success(nil))
    }

    @Test func windowTeardownAlsoDismissesFollowUpSharesAndBoundsRecursion() {
        let rt = runtime()
        rt.update { _, tx in
            tx.share(Self.link, at: "share") { (state: inout State, result, tx) in
                state.replies.append(result)
                tx.share(Self.link, at: "share", Self.record)
            }
        }
        rt.cancelShares()
        #expect(rt.state.replies == [.success(nil), .success(nil)])
        let looping = runtime()
        func cycle(_ s: inout State, _ result: ShareResult, _ tx: inout Tx) {
            s.replies.append(result)
            tx.share(Self.link, at: "share", cycle)
        }
        looping.update { _, tx in tx.share(Self.link, at: "share", cycle) }
        looping.cancelShares()
        #expect(looping.state.replies == Array(repeating: .success(nil), count: 64))
        #expect(looping.pendingShare == nil && !looping.hasShareAnswers)
    }

    @Test func browserRoundTripAndDeviceLoss() throws {
        let host = WebAppHost(app: App(state: State()) { _, _ in el().sizeFull() })
        let browser = WebBrowserSession(host)
        defer { browser.closePresentation() }
        host.runtime.update { _, tx in tx.share(Self.link, at: Vec2(2, 7), Self.record) }
        let data = try #require(browser.takeShares())
        let batch = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let request = try #require(batch.first)
        #expect(request["title"] as? String == "Notes")
        let id = try #require(request["id"] as? String)
        #expect(browser.takeShares() == nil)
        let answer = ["kind": "shareReply", "id": id, "service": "navigator.share"]
        let response = try JSONSerialization.data(withJSONObject: answer)
        #expect(browser.send(response, at: 0.01))
        _ = try browser.renderFrame(at: 0.02, force: true)
        #expect(host.runtime.state.replies == [.success("navigator.share")])
        #expect(!browser.send(response, at: 0.03))
        host.runtime.update { _, tx in tx.share(Self.link, at: Vec2(0, 0), Self.record) }
        _ = try #require(browser.takeShares())
        let lost = Data(#"{"kind":"gpuFallback","code":"device_lost"}"#.utf8)
        #expect(browser.send(lost, at: 0.04))
        _ = try browser.renderFrame(at: 0.05, force: true)
        #expect(host.runtime.state.replies.last == .failure(.unsupported("the GPU device was lost")))
    }
}
