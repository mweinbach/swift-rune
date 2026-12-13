#if !os(WASI)
import Dispatch
import Foundation
import RuneRef
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Coalesced application wake, separate from the server mailbox. Merely
/// querying a parked window must never advance its clock or frame count.
final class InspectionWake: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false
    var signaled: Bool { lock.withLock { pending } }
    func signal() { lock.withLock { pending = true } }
    func take() -> Bool {
        lock.withLock {
            defer { pending = false }
            return pending
        }
    }
}

private final class InspectionTermination {
    let stop = InspectionWake()
    #if canImport(Darwin) || canImport(Glibc)
    private var source: DispatchSourceSignal?
    #endif

    init(wake: HeadlessWakeSignal) {
        #if canImport(Darwin) || canImport(Glibc)
        // Leave a host's existing termination handler in place.
        let previous = signal(SIGTERM, SIG_IGN)
        guard previous == nil else {
            signal(SIGTERM, previous)
            return
        }
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler { [stop] in
            stop.signal()
            wake.notify()
        }
        source.resume()
        self.source = source
        #endif
    }

    deinit {
        #if canImport(Darwin) || canImport(Glibc)
        if let source {
            source.cancel()
            signal(SIGTERM, SIG_DFL)
        }
        #endif
    }
}

private extension InspectionTarget {
    func inspectHidden(at time: Double) {
        _ = inspectionRuntime.hiddenWake(at: time)
    }

    var requiresInspectionFrame: Bool {
        let rt = inspectionRuntime
        // An unanswered popup parks until the next inspector event.
        return rt.hasPendingCommit || rt.hasPendingActions || rt.hasPendingWindowFrame ||
            rt.hasPendingFrameCaptures || rt.hasCaptureAnswers || (rt.hasPendingInput && !inspectPopup)
    }
}

private extension InspectionWindow {
    func nextDraw(at now: Double, interval: Double) -> Double? {
        guard shown else { return nil }
        guard frame > 0 && !redraw && clock.pending == 0 && !target.requiresInspectionFrame else { return now }
        guard clock.mode == .wall else { return nil }
        let previous = lastWall ?? now
        let tick = animating ? previous + interval : nil
        guard let deadline = target.inspectWake else { return tick }
        let dt = deadline - target.inspectClock
        let wake = previous + (dt > 0 ? dt : interval)
        return min(wake, tick ?? wake)
    }
}

enum InspectionHeadless {
    static func run(socket: String, pool: HeadlessWindowPool, desktop: VirtualDesktop,
                    args: ToolingArgs) throws -> HeadlessRunner.Output {
        let signal = pool.wake
        let server = try InspectionServer(path: socket, wake: Waker { signal.notify() })
        let session = InspectionSession(server: server, defaultKey: args.windowName, headless: true)
        let termination = InspectionTermination(wake: signal)
        defer {
            session.shutdown()
            withExtendedLifetime(termination) {}
        }
        let start = RuneExecutionContext.hostUptime
        session.requestQuit = { [weak pool] reason in
            guard let pool else { return true }
            let t = RuneExecutionContext.hostUptime - start
            if pool.handleQuitRequest(reason, at: t) { pool.beginQuit(reason, at: t) }
            return pool.exited
        }
        session.applyPreferences = { [weak pool] patch in pool?.applyPreferences(patch) }

        let interval = 1 / args.fps
        let deadline = [args.durationOverride, args.maxDuration].compactMap { $0 }.min().map { start + $0 }
        var slots: [InspectionWindow] = []
        func synchronize(at now: Double) throws {
            pool.drainAll(args: args, desktop: desktop, t: now - start, currentFrame: nil)
            try pool.checkOpened()
            for (i, host) in pool.windows.enumerated() {
                if i == slots.count {
                    if !host.finished { host.bindCapture(try OffscreenGPURenderer.selected(for: args)) }
                    let new = host.makeInspectionWindow()
                    slots.append(new)
                    session.register(new)
                }
                let slot = slots[i]
                if host.finished {
                    if !slot.closed { slot.finish() }
                    continue
                }
                if host.visible && !slot.visible { slot.requestDraw() }
                slot.visible = host.visible
                slot.hostBusy = host.pending || host.textIdleOwed || host.inspectionWake?.signaled == true
            }
        }

        // The first request can safely use find or tree even if the app opens
        // a child from onReady. All visible windows have a committed layout.
        var startup = true
        while !termination.stop.signaled && !session.quitting && !pool.exited {
            let now = RuneExecutionContext.hostUptime
            if !startup, let deadline, now >= deadline { break }
            try synchronize(at: now)
            if session.open.isEmpty { break }
            if !startup {
                session.drain(at: now)
                if session.quitting { break }
                try synchronize(at: now)
            }
            for (index, host) in pool.windows.enumerated() where !host.finished {
                let window = slots[index]
                let woken = host.inspectionWake?.take() == true
                guard host.visible else {
                    if woken {
                        let delta = window.clock.mode == .wall ? max(0, now - (window.lastWall ?? now)) : 0
                        window.target.inspectHidden(at: window.target.inspectClock + delta)
                        window.lastWall = now
                    }
                    continue
                }
                if !woken && (window.nextDraw(at: now, interval: interval) ?? .infinity) > now { continue }
                let next = window.timeForFrame(at: now)
                let dt = max(0, next - window.target.inspectClock)
                if let draw = window.drawSurface {
                    let pixels = try draw(next, Float(dt), window.hasSnapshots)
                    window.presented(at: now) {
                        guard let pixels else { throw CaptureError.unsupportedSurface }
                        return pixels
                    }
                } else {
                    host.step(dt: dt, desktop: desktop, realT: now - start)
                    window.presented(at: now, capture: host.capture)
                }
                if host.hasOnReady { host.runOnReady() }
            }
            let after = RuneExecutionContext.hostUptime
            try synchronize(at: after)
            session.poll(at: after)
            if startup {
                if !session.open.contains(where: { $0.shown && $0.frame == 0 }) { startup = false }
                continue
            }
            if session.open.isEmpty || session.quitting || termination.stop.signaled { break }
            // Prepare between turns even when a slow animated frame has
            // already overrun the next presentation deadline.
            if pool.runTextIdleTurns({ slots.indices.contains($0) && slots[$0].frame > 0 }) {
                continue
            }
            var due = min(deadline ?? .infinity, session.nextDeadline ?? .infinity)
            if let cleanup = pool.cleanupDeadline { due = min(due, start + cleanup) }
            for slot in slots where !slot.closed {
                if let draw = slot.nextDraw(at: after, interval: interval) { due = min(due, draw) }
            }
            let delay = due - RuneExecutionContext.hostUptime
            if delay > 0 { signal.wait(timeout: min(delay, 86_400)) }
        }
        let selected = session.window(nil) ?? slots.first
        let tree = selected.map { $0.target.inspectTree($0)["tree"] } ?? nil
        let data = try JSONSerialization.data(withJSONObject: tree ?? InspectionObject(), options: [.sortedKeys])
        return HeadlessRunner.Output(finalFrame: Frame(width: 1, height: 1, rgba: [0, 0, 0, 0]),
                                     treeJSON: data, windowKeys: pool.windows.map(\.key))
    }
}
#endif
