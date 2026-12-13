// crates/rune/src/platform/activation{,_tests}.rs
#if os(Linux)
import Testing
@testable import Rune

@Suite("Wayland toplevel activation")
struct LinuxWindowActivatorTests {
    private final class Wire: LinuxActivationWire {
        enum Action: Equatable {
            case input(UInt32)
            case begin(UInt32, WaylandActivation.InputContext, String?)
            case poll
            case destroy
            case send(UInt32, String)
        }
        static let press = WaylandActivation.InputContext(seat: 2, serial: 77, sourceSurface: 44)
        var actions: [Action] = []
        var press: WaylandActivation.InputContext? = Wire.press
        var start = true
        var answer = WaylandTokenResult.waiting
        var delivered = WaylandActivationDelivery.sent

        func input(window: UInt32) -> WaylandActivation.InputContext? {
            actions.append(.input(window))
            return press
        }
        func begin(window: UInt32, input: WaylandActivation.InputContext, appID: String?) -> Bool {
            actions.append(.begin(window, input, appID))
            return start
        }
        func poll() -> WaylandTokenResult { actions.append(.poll); return answer }
        func destroy() { actions.append(.destroy) }
        func activate(window: UInt32, token: String) -> WaylandActivationDelivery {
            actions.append(.send(window, token))
            return delivered
        }
    }

    @Test func sourceAndTargetDifferAndQueuedDoneWinsAtDeadline() {
        let wire = Wire(), appID = "dev.rune.host"
        let host = LinuxWindowActivator(wire: wire)
        #expect(host.request(window: 8, source: 7, token: nil, appID: appID, now: 4))
        #expect(host.deadline == 6)
        #expect(host.poll(now: 5.999))
        wire.answer = .done("received")
        #expect(host.poll(now: 6))
        #expect(host.deadline == nil)
        #expect(host.poll(now: 7))
        #expect(wire.actions == [
            .input(7), .begin(7, Wire.press, appID), .poll, .poll, .destroy, .send(8, "received")
        ])
    }

    @Test func noInputOrDeadSeatFallsBackWithoutSending() {
        let wire = Wire()
        let host = LinuxWindowActivator(wire: wire)
        #expect(!host.request(window: 8, source: nil, token: nil, appID: nil, now: 2))
        wire.press = nil
        #expect(!host.request(window: 8, source: 7, token: nil, appID: nil, now: 3))
        #expect(wire.actions == [.input(7)])
        wire.press = Wire.press
        wire.start = false
        #expect(!host.request(window: 8, source: 7, token: nil, appID: nil, now: 4))
        #expect(wire.actions == [.input(7), .input(7), .begin(7, Wire.press, nil), .destroy])
        #expect(host.deadline == nil)
    }

    @Test func expiryFailureAndEmptyRepliesRequestAttentionOnce() {
        for answer: WaylandTokenResult in [.waiting, .failed, .done(""), .done("x\0y")] {
            let wire = Wire()
            let host = LinuxWindowActivator(wire: wire)
            wire.answer = answer
            #expect(host.request(window: 7, source: 7, token: nil, appID: nil, now: 1))
            #expect(!host.poll(now: 3))
            #expect(host.deadline == nil)
            #expect(host.poll(now: 4))
            host.close()
            #expect(wire.actions == [.input(7), .begin(7, Wire.press, nil), .poll, .destroy])
        }
    }

    @Test func replacementClosesTheFirstRequestAndExplicitTokensBypassInput() {
        let wire = Wire()
        let host = LinuxWindowActivator(wire: wire)
        #expect(host.request(window: 7, source: 7, token: nil, appID: nil, now: 1))
        #expect(host.request(window: 7, source: 8, token: nil, appID: nil, now: 2))
        wire.delivered = .binding
        #expect(host.request(window: 7, source: 9, token: "portal", appID: "ignored", now: 3))
        #expect(host.deadline == 5)
        wire.answer = .done("late")
        #expect(host.poll(now: 4.1))
        wire.delivered = .sent
        #expect(host.poll(now: 4.2))
        #expect(host.deadline == nil)
        #expect(wire.actions == [
            .input(7), .begin(7, Wire.press, nil), .input(8), .destroy,
            .begin(8, Wire.press, nil), .destroy, .send(7, "portal"),
            .send(7, "portal"), .send(7, "portal")
        ])
    }

    @Test func bindingTimeoutAndCancellationRetireTheTransfer() {
        let wire = Wire()
        let host = LinuxWindowActivator(wire: wire)
        wire.delivered = .binding
        #expect(host.request(window: 8, source: nil, token: "early", appID: nil, now: 5))
        #expect(!host.poll(now: 7))
        #expect(host.deadline == nil)
        #expect(host.request(window: 8, source: nil, token: "next", appID: nil, now: 10))
        host.cancel()
        wire.delivered = .failed
        #expect(host.poll(now: 13))
        #expect(!host.request(window: 8, source: nil, token: "late", appID: nil, now: 14))
        #expect(wire.actions == [.send(8, "early"), .send(8, "early"), .send(8, "next"), .send(8, "late")])
        #expect(host.request(window: 8, source: 7, token: nil, appID: nil, now: 15))
        host.close()
        host.close()
        #expect(host.deadline == nil)
        #expect(wire.actions.filter { $0 == .destroy }.count == 1)
    }

    @Test func missingNativeWindowCannotActivate() {
        let host = LinuxWindowActivator()
        #expect(!host.request(window: 0, source: 0, token: nil, appID: nil, now: 1))
        #expect(!host.request(window: 0, source: nil, token: "unknown", appID: nil, now: 2))
        #expect(host.deadline == nil)
    }
}
#endif

#if os(Linux)
@MainActor
@Suite("Nonblocking Wayland link handoff")
struct WaylandLinkHandoffTests {
    final class Token: WaylandTokenHandle {
        var result = WaylandTokenResult.waiting
        private(set) var closed = 0
        func poll() -> WaylandTokenResult { result }
        func destroy() { closed += 1 }
    }

    final class Window {
        var tokens: [Token] = []
        var launches: [String] = []
        var grants: [String?] = []
        var failed = false

        func driver() -> WaylandExternalLinkLauncher.Driver {
            .init(supported: { $0 == 7 }, request: { id in
                guard id == 7, !self.failed else { return nil }
                let token = Token()
                self.tokens.append(token)
                return token
            }, open: { url, grant in
                self.launches.append(url)
                self.grants.append(grant)
                return true
            })
        }
    }

    @Test func flushOrdersPendingAndQueuedLinksBeforeCallbacks() throws {
        let window = Window()
        let service = WaylandExternalLinkLauncher(driver: window.driver())
        let rt = Runtime<Int>(state: 0, viewport: Vec2(90, 60)) { _, _ in el() }
        rt.urlOpener.headless = false
        let root = "https://example.org/"
        service.register(windowID: 7)
        var outerReplies = 0
        for i in 1...2 {
            let accepted = service.deferOpen(OpenUrlRequest(url: "\(root)\(i)")) { result in
                guard case .success = result else { Issue.record("link failed"); return }
                outerReplies += 1
                #expect(window.tokens.allSatisfy { $0.closed == 1 })
                // No callback should see work from the old queue, and a
                // link created by a callback belongs to the next batch.
                #expect(!service.hasPending)
                if i == 1 { rt.update { _, tx in try? tx.openUrl("\(root)4") } }
            }
            #expect(accepted)
        }
        var tx = Tx()
        try tx.openUrlThen("\(root)3") { (state: inout Int, result, _) in
            if case .success = result { state += 1 }
        }
        rt.update { _, pending in pending.merge(tx) }
        _ = rt.frame(at: 0)
        #expect(service.hasPending)
        service.flush(queued: rt.flushHostedLinks)
        #expect(window.launches == (1...3).map { "\(root)\($0)" })
        #expect(window.grants.allSatisfy { $0 == nil })
        #expect(outerReplies == 2)
        #expect(rt.state == 1)
        #expect(!service.hasPending)
        _ = rt.frame(at: 0.1)
        service.flush(queued: rt.flushHostedLinks)
        #expect(window.launches == (1...4).map { "\(root)\($0)" })
        service.unregister(windowID: 7)
        #expect(!service.deferOpen(.init(url: "\(root)5")))
        #expect(window.tokens.map(\.closed) == [1, 1])
    }

    @Test func terminalWindowFlushLaunchesLinksWithoutRevivingUserCallbacks() throws {
        for live in [true, false] {
            let window = Window()
            let service = WaylandExternalLinkLauncher(driver: window.driver())
            let runtime = Runtime<Int>(state: 0, viewport: Vec2(90, 60)) { _, _ in el() }
            runtime.urlOpener.headless = false
            service.register(windowID: 7)
            func queue(_ link: String) throws {
                var request = Tx()
                try request.openUrlThen(link) { (state: inout Int, _, _) in state += 1 }
                runtime.update { _, tx in tx.merge(request) }
            }
            try queue("https://example.org/before")
            runtime.flushHostedLinks { link, reply in
                #expect(service.deferOpen(link, reply: reply))
            }
            #expect(service.hasPending)
            try queue("https://example.org/after")
            runtime.flushWaylandLinks(using: service, allowReplies: live)
            #expect(window.launches == ["https://example.org/before", "https://example.org/after"])
            #expect(window.tokens.map(\.closed) == [1])
            #expect(runtime.state == (live ? 2 : 0))
            #expect(runtime.sync2921.inFlightOpenUrlThen.isEmpty)
            #expect(runtime.takeOpenUrlThenRequests().isEmpty)
            service.unregister(windowID: 7)
        }
    }

    @Test func completionDisplayLossAndUnregisterEachConsumeOneProxy() {
        let window = Window()
        let service = WaylandExternalLinkLauncher(driver: window.driver())
        let url = "https://example.com/"
        service.register(windowID: 6)
        #expect(!service.deferOpen(.init(url: url)))
        service.register(windowID: 7)
        for i in 1...4 { #expect(service.deferOpen(.init(url: "\(url)\(i)"))) }
        guard window.tokens.count == 4 else { Issue.record("missing requests"); return }
        window.tokens[0].result = .done("grant")
        window.tokens[1].result = .done("")
        window.tokens[2].result = .failed
        service.poll()
        service.poll()
        #expect(window.launches == (1...3).map { "\(url)\($0)" })
        #expect(window.grants == ["grant", nil, nil])
        #expect(window.tokens.map(\.closed) == [1, 1, 1, 0])
        service.unregister(windowID: 6)
        #expect(service.hasPending)
        service.unregister(windowID: 7)
        #expect(!service.hasPending)
        #expect(window.tokens.map(\.closed) == [1, 1, 1, 1])
        window.failed = true
        service.register(windowID: 7)
        #expect(service.deferOpen(.init(url: url + "5")))
        #expect(!service.hasPending)
        #expect(window.launches == (1...5).map { "\(url)\($0)" })
        #expect(window.grants == ["grant", nil, nil, nil, nil])
    }
}
#endif
