import Foundation
import Rune
#if os(WASI)
import WASILibc
#endif

/// Monotonic seconds matching FrameStageEmitter on each platform.
@inline(__always)
func monitorNow() -> Double {
    #if os(WASI)
    var ticks: UInt64 = 0
    guard __wasi_clock_time_get(1, 1, &ticks) == 0 else { return 0 }
    return Double(ticks) * 1e-9
    #elseif os(Windows)
    return Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    #else
    return ProcessInfo.processInfo.systemUptime
    #endif
}

/// A shared, nonblocking handle for instrumenting work inside a redraw.
/// Stale tokens are ignored after a reset, monitor drop or new redraw.
public final class HostSpanHandle: @unchecked Sendable {
    private let gate: FrameGate
    private let lock = NSLock()
    private let scratch: HostSpanScratch

    init(gate: FrameGate, table: HostSpanTable = .empty) {
        self.gate = gate
        self.scratch = HostSpanScratch(table)
    }

    @inline(__always)
    private func withLock<T>(_ fallback: T, _ body: (HostSpanScratch) -> T) -> T {
        guard lock.try() else { return fallback }
        defer { lock.unlock() }
        return body(scratch)
    }

    public var isEnabled: Bool { gate.enabled }

    /// Run even when recording is disabled. The clock is sampled only when
    /// there is an active attempt and a span can be entered.
    public func recordHostSpan<Result>(_ id: HostSpanId, _ body: () throws -> Result) rethrows -> Result {
        try recordHostSpan(id, clock: monitorNow, body)
    }

    public func recordHostSpan<Result>(_ id: HostSpanId, start: Double, end: Double,
                                       _ body: () throws -> Result) rethrows -> Result {
        guard let token = enterSpan(id, at: start) else { return try body() }
        defer { finish(token, clock: { end }) }
        return try body()
    }

    func recordHostSpan<Result>(_ id: HostSpanId, clock: () -> Double,
                                _ body: () throws -> Result) rethrows -> Result {
        guard gate.enabled, withLock(false, { $0.isCollecting }),
              let token = enterSpan(id, at: clock()) else { return try body() }
        defer { finish(token, clock: clock) }
        return try body()
    }

    private func finish(_ token: HostSpanToken, clock: () -> Double) {
        guard gate.enabled, withLock(false, { $0.isTokenActive(token) }) else { return }
        let end = clock()
        withLock(()) { $0.exit(token, at: end) }
    }

    public func enterSpan(_ id: HostSpanId, at: Double) -> HostSpanToken? {
        guard gate.enabled else { return nil }
        return withLock(nil) { $0.enter(id, at: at) }
    }

    public func exitSpan(_ token: HostSpanToken, at: Double) {
        if gate.enabled { withLock(()) { $0.exit(token, at: at) } }
    }

    public func notePollPass() {
        if gate.enabled { withLock(()) { $0.notePollPass() } }
    }

    public func recordSystemSample(_ name: String, duration: Duration) {
        if gate.enabled && !name.isEmpty {
            withLock(()) { $0.recordSystemSample(name, duration: duration) }
        }
    }

    var isAccumAllocated: Bool { withLock(false) { $0.isAccumAllocated } }
    var table: HostSpanTable { withLock(.empty) { $0.table } }
    func setTable(_ table: HostSpanTable) -> Bool { withLock(false) { $0.setTable(table) } }
    func reset() { withLock(()) { $0.reset() } }
    func releaseScratch() { withLock(()) { $0.releaseScratch() } }
    func onStage(_ event: FrameStageEvent) { withLock(()) { $0.onStage(event) } }
    func onInterrupted() { withLock(()) { $0.onInterrupted() } }

    func detach() {
        lock.lock()
        scratch.detach()
        lock.unlock()
    }

    func takeForEncoded(_ seq: UInt64) -> HostAttribution {
        withLock(.unavailable(.noAttempt)) { $0.takeForEncoded(seq) }
    }
}
