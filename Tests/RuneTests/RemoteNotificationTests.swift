import Foundation
import Testing
@testable import Rune

@Suite("iOS APNs registration, delivery and completion")
struct RemoteNotificationTests {
    private final class Completions: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [RemoteNotificationFetchResult] = []
        var results: [RemoteNotificationFetchResult] { lock.withLock { storage } }
        func add(_ result: RemoteNotificationFetchResult) { lock.withLock { storage.append(result) } }
        func push(_ message: String) -> IncomingRemoteNotification {
            IncomingRemoteNotification(userInfoJSON: message, completion: RemoteNotificationCompletion { [self] in add($0) })
        }
    }

    private struct State {
        var tokens: [RemoteNotificationToken] = []
        var payloads: [String] = []
        var held: RemoteNotificationCompletion?
    }

    private func app() -> App<State> {
        App(title: "Push", size: Vec2(390, 844), state: State()) { _, _ in el() }
            .onRemoteNotificationToken { state, token, _ in state.tokens.append(token) }
            .onRemoteNotification { state, json, done, _ in
                state.payloads.append(json)
                switch json {
                case "hold": state.held = done
                case "read": done.finish(.newData)
                case "failed": done.finish(.failed)
                default: break
                }
            }
    }

    @Test func completionCanBeTransferredAndFinishesOnlyOnce() {
        #expect(RemoteNotificationFetchResult() == .noData)
        #expect(RemoteNotificationFetchResult.newData.rawValue == 0)
        #expect(RemoteNotificationFetchResult.noData.rawValue == 1)
        #expect(RemoteNotificationFetchResult.failed.rawValue == 2)
        let log = Completions()
        do {
            let done = RemoteNotificationCompletion { log.add($0) }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: 32) { _ in done.finish(.failed) }
            #else
            done.finish(.failed)
            #endif
            done.finish(.newData)
        }
        #expect(log.results == [.failed])
        func abandon() {
            let done = RemoteNotificationCompletion { log.add($0) }
            withExtendedLifetime(done) {}
        }
        abandon()
        #expect(log.results == [.failed, .noData])
    }

    @Test func coldAndWarmEventsPreservePerChannelFIFOAndEscapingFetches() {
        let inbox = RemoteNotificationInbox(), log = Completions()
        #expect(inbox.tokens.receive(.success([1, 2])))
        #expect(inbox.tokens.receive(.failure(RemoteNotificationError("  retry  "))))
        #expect(inbox.notifications.receive(log.push("read")))
        let application = app()
        let host = RemoteNotificationHost(application, inbox: inbox) {}
        let runtime = application.makeRuntime()
        inbox.settle()
        #expect(host.hasPending)
        #expect(inbox.tokens.receive(.success([0, 255, 17])))
        #expect(inbox.notifications.receive(log.push("hold")))
        #expect(host.drain(runtime, at: 0))
        #expect(!host.hasPending)
        #expect(!host.drain(runtime, at: 0))
        #expect(runtime.state.tokens == [.success([1, 2]), .failure(RemoteNotificationError("retry")), .success([0, 255, 17])])
        #expect(runtime.state.payloads == ["read", "hold"])
        #expect(log.results == [.newData])
        runtime.state.held?.finish(.failed)
        #expect(log.results == [.newData, .failed])
        #expect(inbox.notifications.receive(log.push("unhandled")))
        #expect(host.drain(runtime, at: 0.5))
        #expect(log.results == [.newData, .failed, .noData])
    }

    @Test func missingListenersSettleLateEmbeddersAndShutdown() {
        let inbox = RemoteNotificationInbox(), log = Completions()
        #expect(inbox.notifications.receive(log.push("before")))
        inbox.settle()
        #expect(log.results == [.noData])
        #expect(!inbox.notifications.receive(log.push("after")))
        #expect(log.results == [.noData, .noData])
        #expect(!inbox.tokens.receive(.success([2])))
        let application = app()
        let first = RemoteNotificationHost(application, inbox: inbox) {}
        let second = RemoteNotificationHost(application, inbox: inbox) {}
        #expect(inbox.notifications.receive(log.push("pending")))
        #expect(first.hasPending && !second.hasPending)
        first.shutdown()
        #expect(log.results == [.noData, .noData, .noData])
        #expect(inbox.tokens.receive(.success([3])))
        #expect(inbox.notifications.receive(log.push("read")))
        let runtime = application.makeRuntime()
        #expect(second.drain(runtime))
        #expect(runtime.state.tokens == [.success([3])])
        #expect(runtime.state.payloads == ["read"])
        #expect(log.results.last == .newData)
        second.shutdown()
        #expect(!inbox.tokens.receive(.success([4])))
    }

    @Test func reentrantCompletionCanSendWhileSettling() {
        let inbox = RemoteNotificationInbox(), log = Completions()
        inbox.notifications.receive(IncomingRemoteNotification(
            userInfoJSON: "drop", completion: RemoteNotificationCompletion { outcome in
                log.add(outcome)
                _ = inbox.notifications.receive(log.push("nested"))
            }
        ))
        inbox.settle()
        #expect(log.results == [.noData, .noData])
    }

    @Test func registrationCoalescesAndHeadlessDispatchIsSilent() {
        var first = Tx(), second = Tx()
        #expect(!first.requestsRemoteNotifications)
        second.registerRemoteNotifications()
        first.merge(second)
        first.merge(Tx())
        #expect(first.requestsRemoteNotifications)
        let runtime = app().makeRuntime()
        runtime.update { _, tx in tx.registerRemoteNotifications() }
        #expect(runtime.state.tokens.isEmpty)
        #expect(runtime.state.payloads.isEmpty)
        #if !os(iOS)
        let log = Completions()
        #expect(!IOSRemoteNotifications.handleRemoteNotificationToken(.success([1])))
        #expect(!IOSRemoteNotifications.handleRemoteNotification("{}") { log.add($0) })
        #expect(log.results == [.noData])
        #endif
    }

    @Test func registrationErrorsAndNativeUserInfoNormalize() throws {
        #expect(RemoteNotificationError(" \n ").message == "remote notification registration failed")
        #expect(RemoteNotificationError(nil).message == "remote notification registration failed")
        #expect(RemoteNotificationError(" ok ").message == "ok")
        #expect(IOSRemoteNotifications.payloadJSON(Data()) == "{}")
        #expect(IOSRemoteNotifications.payloadJSON(Data([255])) == "{}")
        #expect(IOSRemoteNotifications.payloadJSON(Data("é".utf8)) == "é")
        let raw: [AnyHashable: Any] = ["aps": ["content-available": 1], "silent": true,
                                       "extra": [1, "hello", Double.infinity] as [Any], 7: NSNull()]
        let json = IOSRemoteNotifications.payloadJSON(raw)
        let content = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(content["silent"] as? Bool == true)
        #expect((content["aps"] as? [String: Int])?["content-available"] == 1)
        #expect(content["7"] is NSNull)
        let extra = try #require(content["extra"] as? [Any])
        #expect(extra[0] as? Int == 1)
        #expect(extra[1] as? String == "hello")
        #expect(extra[2] is NSNull)
    }
}
