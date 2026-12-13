import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Dynamic overlay builders and pre-start commands")
struct DeferredOverlayTests {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var raw: Int = 0
        func add() { lock.withLock { raw += 1 } }
        var count: Int { lock.withLock { raw } }
    }

    nonisolated static func panel(_ name: String = "floating") -> OverlaySpec<Int> {
        OverlaySpec(name: name, size: Vec2(90, 40), edge: .top, margin: 10,
                    makeState: { 3 }) { _, _ in el().sizeFull().bg(.white) }
    }

    private func root() -> App<Int> {
        App(title: "Parent", size: Vec2(320, 240), state: 0) { _, _ in el().sizeFull() }
    }

    @Test func deferredStartAppliesGeometryUpdatesAndPresentationInOrder() throws {
        let app = root()
        let calls = Counter()
        let handle = app.handle().overlay {
            calls.add()
            return (Self.panel(), 4)
        }
        #expect(calls.count == 0 && !handle.isConnected && handle.availability == .pending)
        #expect(handle.readStateIfReady { $0 } == nil)
        handle.resize(Vec2(130, 48))
        handle.update { $0 += 2 }
        handle.updateTx { value, _ in value *= 3 }
        handle.show()
        handle.afterPresented { value, outcome, _ in if case .presented = outcome { value += 7 } }
        let root = app.headlessRuntime()
        #expect(calls.count == 0)
        _ = root.frame(at: 0)
        #expect(handle.isConnected && calls.count == 1 && handle.isVisible)
        #expect(handle.size == Vec2(130, 48))
        #expect(handle.options.wheelCurve == root.wheelCurve)
        #expect(handle.readStateIfReady { $0 } == 25)
        _ = root.frame(at: 0.5)
        #expect(handle.readState { $0 } == 25)
        handle.afterHidden { state, _ in state *= 2 }
        handle.hide()
        _ = root.frame(at: 0.6)
        #expect(!handle.isVisible && handle.readState { $0 } == 50)
        handle.close()
        #expect(handle.isClosed && !handle.isConnected)
        #expect(handle.readStateIfReady { $0 } == nil)
    }

    @Test func closedOwnerOrEarlyCloseDoesNotRunBuildersOrUpdates() {
        let app = root()
        let calls = Counter()
        let handle = app.handle().overlay { calls.add(); return Self.panel() }
        handle.update { _ in calls.add() }
        handle.close()
        handle.show()
        let rt = app.headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(handle.isClosed && calls.count == 0)
        let pending = app.handle().overlay { calls.add(); return Self.panel() }
        pending.show()
        app.handle().shared.closeHost()
        #expect(pending.isClosed && !pending.isConnected)
        let late = app.handle().overlay { calls.add(); return Self.panel() }
        late.update { _, _ in calls.add() }
        late.show()
        _ = rt.frame(at: 1)
        #expect(late.isClosed && !late.isConnected && calls.count == 0)
    }

    @Test func workerCanQueueBeforeHostAndDuringFrameWithoutRecursing() async throws {
        let app = root()
        let owner = app.handle()
        let calls = Counter()
        let handle = await Task.detached {
            let outer = owner.overlay {
                calls.add()
                let inner = owner.overlay { calls.add(); return Self.panel("inner") }
                inner.show()
                return Self.panel("outer")
            }
            outer.updateUrgent { value, _ in value += 2 }
            outer.show()
            return outer
        }.value
        #expect(!handle.isConnected && calls.count == 0)
        let rt = app.headlessRuntime()
        _ = rt.frame(at: 0)
        #expect(handle.isConnected && handle.isVisible && calls.count == 1)
        #expect(handle.readStateIfReady { $0 } == 5)
        _ = rt.frame(at: 0.5)
        #expect(calls.count == 2)
        owner.shared.closeHost()
        #expect(handle.isClosed)
    }

    @Test func browserOverlayAppearsOnDemandAndClosesWithPage() throws {
        let app = root()
        let host = WebAppHost(app: app)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0, force: true)
        let handle = app.handle().overlay { Self.panel() }
        handle.show()
        handle.update { state, _ in state = 12 }
        handle.afterPresented { value, result, _ in if case .presented = result { value += 1 } }
        _ = try session.renderFrame(at: 0.1, force: true)
        #expect(handle.isVisible && handle.availability == .available)
        #expect(handle.readStateIfReady { $0 } == 13)
        #expect(host.inCanvas?.hasVisible == true)
        handle.hide()
        _ = try session.renderFrame(at: 0.2, force: true)
        #expect(host.inCanvas?.hasVisible == false)
        session.closeCanvas()
        #expect(handle.isClosed)
        let rejected = app.handle().overlay { Self.panel("late") }
        #expect(rejected.isClosed)
    }
}
