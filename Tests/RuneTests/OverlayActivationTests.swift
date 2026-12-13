// SPDX-License-Identifier: MIT
import Foundation
import Testing
@testable import Rune

@Suite("Overlay token exchange") @MainActor struct OverlayActivationTests {
    private final class Replies: @unchecked Sendable {
        let lock = NSLock()
        private var values: [String?] = []
        var snapshot: [String?] { lock.withLock { values } }
        func reply(_ token: String?) { lock.withLock { values.append(token) } }
    }

    @Test func timeoutCancellationAndOutOfOrderReplies() {
        let queue = OverlayActivationQueue()
        let out = Replies()
        var disposed = [Int]()
        for (index, answer) in [LayerShellActivation.TokenPoll.pending, .done("carried"), .done(""), .done(nil)].enumerated() {
            queue.begin(OverlayActivationReply(out.reply), now: 7) { answer }
                    dispose: { disposed.append(index) }
        }
        queue.poll(now: 8.999)
        #expect(queue.pending)
        #expect(out.snapshot == ["carried", nil, nil])
        #expect(disposed == [1, 2, 3])
        queue.poll(now: 9)
        #expect(!queue.pending)
        #expect(disposed == [1, 2, 3, 0])
        queue.begin(OverlayActivationReply(out.reply), now: 10) { .done("too late") }
                dispose: { disposed.append(4) }
        queue.cancel()
        queue.cancel()
        queue.poll(now: 20)
        #expect(out.snapshot == ["carried", nil, nil, nil, nil])
        #expect(disposed == [1, 2, 3, 0, 4])
    }

    @Test func completionMayRequestAnotherTokenAfterTearingDownItsWire() {
        let queue = OverlayActivationQueue()
        let out = Replies()
        let reply = OverlayActivationReply { value in
            out.reply(value)
            MainActor.assumeIsolated {
                #expect(!queue.pending)
                queue.begin(OverlayActivationReply(out.reply), now: 2) { .done("nested") } dispose: {}
            }
        }
        queue.begin(reply, now: 1) { .done("first") } dispose: { out.reply("disposed") }
        queue.poll(now: 3)
        #expect(queue.pending)
        reply.finish("duplicate")
        queue.poll(now: 3.1)
        #expect(!queue.pending)
        #expect(out.snapshot == ["disposed", "first", "nested"])
    }

    @Test func abandonedStartupAndClosedHandlesAnswerExactlyOnce() {
        let out = Replies()
        let abandoned = OverlayHandle<Int>(pending: ())
        abandoned.activationToken(out.reply)
        #expect(out.snapshot.isEmpty)
        abandoned.close()
        abandoned.activationToken(out.reply)
        #expect(out.snapshot == [nil, nil])

        let spec = OverlaySpec<Int>(name: "tokens", size: Vec2(30, 10), makeState: { 1 }) { _, _ in el() }
        let handle = OverlayHandle<Int>(pending: ())
        handle.activationToken(out.reply)
        handle.setActivationToken("test")
        handle.activationToken(out.reply)
        handle.connect(ConfiguredOverlay(spec: spec), to: .canvas)
        handle.close()
        handle.activationToken(out.reply)
        #expect(out.snapshot == [nil, nil, nil, "test", nil])
    }
}
