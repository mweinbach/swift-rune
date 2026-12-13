import Foundation
import Testing
@testable import Rune

@Suite struct DesktopPointerTests {
    typealias Event = DesktopPointerEvent
    typealias Map = DesktopPointerMapping

    @Test func desktopCoordinatesPreserveNegativeValuesAndPrimaryScale() {
        #expect(Event.moveTo(-50, -127).position.0 == -50)
        #expect(Event.moveTo(4, 3).button == nil)
        #expect(Event.down(4, 3, .primary).button == .primary)
        #expect(Event.up(4, 3, .forward).button == .forward)
        #expect(Map.appKit(x: -320, y: 1050, top: 900, kind: .move) == .moveTo(-320, -150))
        var metrics = DesktopPointerMetrics(displays: [
            DisplayInfo(position: (-1920, 0), scale: 1, primary: false),
            DisplayInfo(position: (1920, 100), scale: 2),
        ])
        #expect(metrics.event(960, 540, .move) == .moveTo(-480, 220))
        metrics.scale = .nan
        #expect(metrics.event(960, 540, .move) == .moveTo(-960, 440))
        metrics.scale = 0
        #expect(metrics.event(1920, 0, .move) == .moveTo(0, -100))
    }

    @Test func platformButtonsAndWheelFiltering() {
        #expect((0...5).map(Map.macButton) == [.primary, .secondary, .middle, .back, .forward, .other(5)])
        let expected: [PointerButton?] = [nil, .primary, .middle, .secondary, nil, nil, nil, nil, .back, .forward, .other(10)]
        #expect((0...10).map(Map.x11Button) == expected)
        #expect(Map.windows(0x200, 0) == .move)
        #expect(Map.windows(0x20a, 0) == nil)
        for (down, button) in [(UInt32(0x201), PointerButton.primary), (0x204, .secondary), (0x207, .middle)] {
            #expect(Map.windows(down, 0) == .down(button))
            #expect(Map.windows(down + 1, 0) == .up(button))
        }
        #expect(Map.windows(0x20b, 1 << 16) == .down(.back))
        #expect(Map.windows(0x20c, 2 << 16) == .up(.forward))
        #expect(Map.windows(0x20b, 3 << 16) == .down(.other(3)))
    }

    @Test func waylandLoopTakesPrecedenceEvenWhenXWaylandIsInstalled() {
        var env = ["DISPLAY": ":1"]
        #expect(Map.supportsX11(wayland: false, environment: env))
        env["WAYLAND_DISPLAY"] = "wayland-0"
        #expect(!Map.supportsX11(wayland: false, environment: env))
        env["XDG_SESSION_TYPE"] = " X11  "
        #expect(Map.supportsX11(wayland: false, environment: env))
        #expect(!Map.supportsX11(wayland: true, environment: env))
        env["XDG_SESSION_TYPE"] = "WAYLAND"
        #expect(!Map.supportsX11(wayland: false, environment: env))
        #expect(!Map.supportsX11(wayland: false, environment: ["DISPLAY": " "]))
    }

    @Test func diagnostics() {
        #expect(DesktopPointerError.backend("probe").description == "desktop pointer backend error: probe")
        #expect(DesktopPointerError.notRunning.description == "desktop pointer observation requires a running native Rune event loop")
        #expect(DesktopPointerError.permissionDenied.description == "permission denied to observe global desktop pointer events")
        #expect(DesktopPointerError.unsupported.description == "desktop pointer observation is unsupported on this platform or session")
    }

    #if os(Windows) || os(macOS) || os(Linux)
    @Test func ringPreservesMotionUntilFullAndPrioritizesEdges() {
        var ring = DesktopPointerRing(capacity: 4)
        let down = Event.down(1, 0, .primary)
        let up = Event.up(1, 0, .primary)
        func push(_ event: Event) { ring.push(event, sequence: 1) }
        push(.moveTo(1, 1)); push(.moveTo(2, 2)); push(down); push(.moveTo(3, 3))
        #expect(ring.samples.count == 4)
        push(.moveTo(4, 4))
        #expect(ring.samples.map(\.event) == [.moveTo(1, 1), .moveTo(2, 2), down, .moveTo(4, 4)])
        push(up)
        #expect(ring.samples.map(\.event) == [.moveTo(2, 2), down, .moveTo(4, 4), up])
        push(down); push(up); push(.moveTo(10, 10))
        #expect(ring.samples.map(\.event) == [down, up, down, up])
        push(down)
        #expect(ring.take().map(\.event) == [up, down, up, down])
        #expect(ring.samples.isEmpty)
    }

    private final class Mock: @unchecked Sendable {
        private let lock = NSLock()
        var starts = 0, stops = 0, wakes = 0
        var events: [Event] = []
        var sub: DesktopPointerSubscription?
        var failure = false
        private var sink: DesktopPointerHub.Sink?

        func install(_ sink: @escaping DesktopPointerHub.Sink) throws(DesktopPointerError) -> DesktopPointerHub.Stop {
            starts += 1
            if failure { throw .permissionDenied }
            lock.withLock { self.sink = sink }
            return { [self] in lock.withLock { stops += 1; self.sink = nil } }
        }
        func emit(_ event: Event) { lock.withLock { sink }?(event) }
    }

    private final class OwnerQueue: @unchecked Sendable {
        let queued = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        private let owner = Thread.current
        private let lock = NSLock()
        private var pending: [DesktopPointerHub.Stop] = []

        func isOwner() -> Bool { owner === Thread.current }
        func enqueue(_ work: @escaping DesktopPointerHub.Stop) {
            lock.withLock { pending.append(work) }
            queued.signal()
        }
        func drain() {
            let items = lock.withLock { let items = pending; pending = []; return items }
            for item in items { item() }
        }
    }

    @Test func concurrentSubscriptionCanFinishPendingOwnerWorkInline() throws {
        let owner = OwnerQueue()
        let mock = Mock()
        let hub = DesktopPointerHub(direct: true, start: mock.install, onOwnerThread: owner.isOwner,
                                    scheduleOnOwner: owner.enqueue)
        hub.begin()
        defer { hub.shutdown() }
        DispatchQueue.global().async {
            mock.sub = try? hub.subscribe { _ in }
            owner.finished.signal()
        }
        try #require(owner.queued.wait(timeout: .now() + 3) == .success)
        let second = try hub.subscribe { sample in mock.events.append(sample) }
        try #require(owner.finished.wait(timeout: .now() + 3) == .success)
        owner.drain()
        #expect(mock.starts == 1)
        #expect(mock.sub != nil)
        mock.emit(.moveTo(3, 4))
        #expect(mock.events == [.moveTo(3, 4)])
        second.cancel()
        DispatchQueue.global().async {
            mock.sub = nil
            owner.finished.signal()
        }
        try #require(owner.finished.wait(timeout: .now() + 3) == .success)
        #expect(mock.stops == 0)
        hub.shutdown()
        #expect(mock.stops == 1)
        owner.drain()
        #expect(mock.stops == 1)
    }

    @Test func pendingSubscriptionIsCancelledWithoutStartingANewLoopMonitor() throws {
        let owner = OwnerQueue()
        let mock = Mock()
        let hub = DesktopPointerHub(direct: true, start: mock.install, onOwnerThread: owner.isOwner,
                                    scheduleOnOwner: owner.enqueue)
        hub.begin()
        defer { hub.shutdown() }
        DispatchQueue.global().async {
            #expect(throws: DesktopPointerError.notRunning) { try hub.subscribe { _ in } }
            owner.finished.signal()
        }
        try #require(owner.queued.wait(timeout: .now() + 3) == .success)
        hub.shutdown()
        hub.begin()
        owner.drain()
        try #require(owner.finished.wait(timeout: .now() + 3) == .success)
        #expect(!hub.watching)
        #expect(mock.starts == 0)
    }

    @Test func snapshotKeepsItsLastPrimaryAcrossEmptyReads() {
        let mock = Mock()
        let hub = DesktopPointerHub(start: mock.install)
        hub.begin()
        hub.updateDisplays([DisplayInfo(position: (75, 100), scale: .nan)])
        #expect(hub.primary.scale == 1)
        hub.updateDisplays([DisplayInfo(position: (20, 100), scale: 2)])
        hub.updateDisplays([])
        #expect(hub.primary.event(10, 80, .move) == .moveTo(-5, -10))
        hub.shutdown()
        #expect(hub.primary.event(10, 80, .move) == .moveTo(10, 80))
    }

    @Test func backendIsLazySharedAndRetryable() throws {
        let mock = Mock()
        let hub = DesktopPointerHub(start: mock.install)
        #expect(throws: DesktopPointerError.notRunning) { try hub.subscribe { _ in } }
        hub.begin()
        mock.failure = true
        #expect(throws: DesktopPointerError.permissionDenied) { try hub.subscribe { _ in } }
        mock.failure = false
        let first = try hub.subscribe { _ in throw DesktopPointerError.backend("isolated") }
        let second = try hub.subscribe { event in mock.events.append(event) }
        #expect(mock.starts == 2)
        mock.emit(.moveTo(1, 1))
        hub.drain()
        #expect(mock.events == [.moveTo(1, 1)])
        first.cancel()
        #expect(mock.stops == 0)
        hub.shutdown()
        #expect(mock.stops == 1)
        second.cancel()
        #expect(mock.stops == 1)
        #expect(throws: DesktopPointerError.notRunning) { try hub.subscribe { _ in } }
    }

    @Test func queueWakeAndMidDrainSubscriptionDoNotReplayOldSamples() throws {
        let mock = Mock()
        let hub = DesktopPointerHub(start: mock.install)
        hub.begin(wake: Waker { mock.wakes += 1 })
        let first = try hub.subscribe { _ in
            if mock.sub == nil {
                mock.sub = try hub.subscribe { event in mock.events.append(event) }
            }
        }
        mock.emit(.moveTo(1, 0))
        mock.emit(.moveTo(2, 0))
        hub.drain()
        #expect(mock.events.isEmpty)
        #expect(mock.wakes == 1)
        mock.emit(.moveTo(3, 0))
        mock.emit(.moveTo(4, 0))
        hub.drain()
        #expect(mock.events == [.moveTo(3, 0), .moveTo(4, 0)])
        #expect(mock.wakes == 2)
        mock.sub = nil
        first.cancel()
        #expect(mock.stops == 1)
    }

    @Test func reentrantCancellationStopsTheRemainingBatch() throws {
        let mock = Mock()
        let hub = DesktopPointerHub(start: mock.install)
        hub.begin()
        mock.sub = try hub.subscribe { event in
            mock.events.append(event)
            mock.sub = nil
        }
        mock.emit(.moveTo(1, 0)); mock.emit(.moveTo(2, 0))
        hub.drain()
        #expect(mock.events == [.moveTo(1, 0)])
        #expect(mock.stops == 1)
    }

    @Test func cancellationWaitsUntilInFlightCallbackReleasesCaptures() throws {
        final class Lifetime: Sendable {
            let release: DispatchSemaphore
            init(_ release: DispatchSemaphore) { self.release = release }
            deinit { release.signal() }
        }
        let mock = Mock()
        let hub = DesktopPointerHub(start: mock.install)
        hub.begin()
        let started = DispatchSemaphore(value: 0)
        let finish = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        let sub = try hub.subscribe { [token = Lifetime(released)] _ in
            started.signal()
            _ = finish.wait(timeout: .now() + 5)
            withExtendedLifetime(token) {}
        }
        mock.emit(.moveTo(1, 0))
        DispatchQueue.global().async { hub.drain() }
        #expect(started.wait(timeout: .now() + 2) == .success)
        DispatchQueue.global().async { sub.cancel(); completed.signal() }
        #expect(completed.wait(timeout: .now() + 0.025) == .timedOut)
        finish.signal()
        #expect(completed.wait(timeout: .now() + 2) == .success)
        #expect(released.wait(timeout: .now()) == .success)
        #expect(mock.stops == 1)
    }
    #endif
}
