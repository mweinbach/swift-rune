import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Browser live publications")
struct WebLiveWakeTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var total: Int { lock.withLock { value } }
    }

    @Test func liveWakesCoalesceWithoutWakingTheApplication() throws {
        let offset = Live<Vec2>(.zero)
        let host = WebAppHost(spec: AppSpec(size: Vec2(160, 40), state: offset) { offset, _ in
            el().sizeFull().child(el().key("sprite").size(12, 8).bg(.white).liveOffset(offset.binding))
        })
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        _ = try host.renderGPUFrame(at: 0)
        session.finishGPU(true)
        let commits = host.runtime.viewCommitCount
        let app = Counter()
        let live = Counter()
        host.runtime.waker.setCallback { app.increment() }
        host.liveWaker.setCallback { live.increment() }
        #expect(!session.livePending())
        for i in 1...3 {
            offset.set(Vec2(Float(i * 10), 0))
            offset.set(Vec2(Float(i * 10 + 1), 0))
            #expect(live.total == i)
            #expect(app.total == 0)
            #expect(session.livePending())
            let frame = try host.renderGPUFrame(at: Double(i) * 0.05, allowCycle: true)
            #expect(frame.instances.contains { $0.rect.x == Float(i * 10 + 1) })
            session.finishGPU(true)
            #expect(!session.livePending())
            #expect(host.runtime.viewCommitCount == commits)
        }
    }

    @Test func timerPublicationIsPresentedWithoutAPollAtTheNextDisplayCallback() throws {
        let offset = Live<Vec2>(.zero)
        let app = App(size: Vec2(160, 40), state: 0) { _, _ in
            el().sizeFull().child(el().size(12, 8).bg(.white).liveOffset(offset.binding))
        }.poll { count, now, tx in
            guard now > 0 else { return false }
            count += 1
            offset.set(Vec2(Float(count * 8), 0))
            tx.wakeAfter(0.08)
            return false
        }
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        session.enableGPUPose()
        _ = try session.renderFrame(at: 0)
        session.finishGPU(true)
        host.runtime.wakeAt(0.25)
        for step in 1...3 {
            let due = try #require(host.runtime.pollWakeDeadline())
            #expect(session.pollVisible(at: due) == 0)
            #expect(host.runtime.state == step)
            #expect(session.livePending())
            #expect(!session.needsLiveWake())
            let frame = try #require(try session.renderFrame(at: due + 0.01))
            #expect(frame.instances.contains { $0.rect.x == Float(step * 8) })
            #expect(host.runtime.state == step)
            session.finishGPU(true)
            #expect(!session.livePending())
            #expect(session.nextDelay(at: due + 0.01) > 0)
        }
    }

    @Test func activationPollAndFirstDrawCoalesceToTheLatestPublication() throws {
        struct Model {
            let offset = Live<Vec2>(.zero)
            var armed = false
            var samples: [Bool] = []
        }
        var spec = AppSpec(size: Vec2(160, 40), state: Model()) { state, _ in
            el().sizeFull().child(el().size(12, 8).bg(.white).liveOffset(state.offset.binding))
                .onPress { state, _ in state.armed = true }
        }
        spec.poll = { state, _, tx in
            guard state.armed else { return false }
            state.samples.append(tx.inputWaiting())
            state.offset.set(Vec2(Float(state.samples.count * 8), 0))
            return false
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        _ = try host.renderGPUFrame(at: 0)
        host.handlePointerDown(x: 120, y: 20, at: 0.1)
        host.handlePointerUp(x: 120, y: 20, at: 0.11)
        #expect(host.runtime.state.samples == [true])
        #expect(!session.livePending())
        let frame = try host.renderGPUFrame(at: 0.12)
        #expect(host.runtime.state.samples == [true, false])
        #expect(frame.instances.contains { $0.rect.x == 16 })
        #expect(!session.livePending())
    }

    #if !os(WASI)
    @Test func nativeEmbedCanKeepItsExistingWakeCallback() throws {
        let offset = Live<Vec2>(.zero)
        let host = WebAppHost(spec: AppSpec(size: Vec2(160, 40), state: offset) { offset, _ in
            el().size(20, 8).bg(.white).liveOffset(offset.binding)
        })
        _ = try host.renderFrame(at: 0)
        let app = Counter()
        host.runtime.waker.setCallback { app.increment() }
        offset.set(Vec2(10, 0))
        #expect(app.total == 1)
        #expect(host.runtime.livePending)
    }
    #endif
}
