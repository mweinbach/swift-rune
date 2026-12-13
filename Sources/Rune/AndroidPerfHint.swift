import Foundation
#if os(Android)
import CRuneAndroid
#endif

/// UI and presentation threads share a work deadline. Keep the native
/// session out of this state machine so wake and pause policy is testable.
struct AndroidPerfHintTracker {
    enum Action: Equatable {
        case openSession(threads: [Int32], target: Int64)
        case setThreads([Int32])
        case updateTarget(Int64)
        case resetWorkload(cpu: Bool, gpu: Bool)
        case reportDuration(Int64)
        case closeSession
    }

    private(set) var targetNanos: Int64 = 8_333_333
    private(set) var unavailable = false
    private var uiThread: Int32 = 0
    private var presentThread: Int32 = 0
    private var lastActivity: Double?
    private var lastReset: Double?
    var isActive: Bool { uiThread > 0 || presentThread > 0 }

    static func targetDuration(hz: Float) -> Int64? {
        guard hz.isFinite, (24...360).contains(hz) else { return nil }
        return min(33_333_333, max(4_166_667, Int64((1e9 / Double(hz)).rounded())))
    }

    static func frameWorkDuration(drawWall: UInt64, waitPresent: UInt64, submit: UInt64) -> Int64 {
        let uiWork = drawWall - min(drawWall, waitPresent)
        let (combined, overflow) = uiWork.addingReportingOverflow(submit)
        return Int64(min(100_000_000, max(1, drawWall, overflow ? .max : combined)))
    }

    mutating func setTarget(hz: Float) -> [Action] {
        guard let target = Self.targetDuration(hz: hz), target != targetNanos else { return [] }
        targetNanos = target
        return isActive ? [.updateTarget(target)] : []
    }

    private mutating func ensureSession(
        ui: Int32, present: Int32?, actions: inout [Action]
    ) -> Bool {
        guard !unavailable else { return false }
        var first = max(0, ui)
        var second = max(0, present ?? 0)
        if first == second { second = 0 }
        if first == 0 { swap(&first, &second) }
        guard first > 0 else { return false }
        if uiThread != first || presentThread != second {
            let threads = second > 0 ? [first, second] : [first]
            actions.append(isActive ? .setThreads(threads) : .openSession(threads: threads, target: targetNanos))
            uiThread = first
            presentThread = second
        }
        return true
    }

    /// Called both on a gesture wake and at the start of a display frame.
    mutating func start(now: Double, ui: Int32, present: Int32? = nil) -> [Action] {
        var actions: [Action] = []
        guard ensureSession(ui: ui, present: present, actions: &actions) else { return [] }
        let idle = lastActivity.map { now - $0 >= 0.5 } ?? true
        let allowed = lastReset.map { now - $0 >= 0.25 } ?? true
        if idle && allowed {
            lastReset = now
            lastActivity = now
            actions.append(.resetWorkload(cpu: true, gpu: true))
        }
        return actions
    }

    mutating func complete(
        now: Double, drew: Bool, ui: Int32, present: Int32? = nil,
        drawWall: UInt64, waitPresent: UInt64 = 0, submit: UInt64 = 0
    ) -> [Action] {
        var actions: [Action] = []
        guard drew, ensureSession(ui: ui, present: present, actions: &actions) else { return [] }
        lastActivity = now
        actions.append(.reportDuration(Self.frameWorkDuration(
            drawWall: drawWall, waitPresent: waitPresent, submit: submit)))
        return actions
    }

    mutating func suspend() -> [Action] {
        let active = isActive
        lastActivity = nil
        lastReset = nil
        uiThread = 0
        presentThread = 0
        return active ? [.closeSession] : []
    }

    mutating func markUnavailable() {
        unavailable = true
        uiThread = 0
        presentThread = 0
    }
}

#if os(Android)
final class AndroidPerfHint {
    private var tracker = AndroidPerfHintTracker()
    private var session: UnsafeMutableRawPointer?
    private var nextRateSample = 0.0

    deinit { rune_android_perf_close(session) }

    func start(at now: Double, displayHz: () -> Float) {
        guard !tracker.unavailable else { return }
        if now >= nextRateSample {
            let hz = displayHz()
            apply(tracker.setTarget(hz: hz))
            nextRateSample = now + 0.25
        }
        apply(tracker.start(now: now, ui: rune_android_current_tid()))
    }

    func complete(since start: Double) {
        guard !tracker.unavailable else { return }
        // Both EGL paths render on the UI thread, with no second presenter
        // thread to add and no compositor wait to count a second time.
        let now = ProcessInfo.processInfo.systemUptime
        let nanos = UInt64(min(0.1, max(0, now - start)) * 1e9)
        apply(tracker.complete(now: now, drew: true, ui: rune_android_current_tid(), drawWall: nanos))
    }

    func suspend() {
        nextRateSample = 0
        apply(tracker.suspend())
    }

    private func open(_ threads: [Int32], target: Int64) {
        rune_android_perf_close(session)
        session = rune_android_perf_open(threads, threads.count, target)
        if session == nil { tracker.markUnavailable() }
    }

    private func apply(_ actions: [AndroidPerfHintTracker.Action]) {
        for action in actions {
            switch action {
            case .openSession(let threads, let target): open(threads, target: target)
            case .setThreads(let threads):
                if rune_android_perf_threads(session, threads, threads.count) == 0 {
                    open(threads, target: tracker.targetNanos)
                }
            case .updateTarget(let nanos): rune_android_perf_target(session, nanos)
            case .resetWorkload(let cpu, let gpu): rune_android_perf_reset(session, cpu ? 1 : 0, gpu ? 1 : 0)
            case .reportDuration(let nanos): rune_android_perf_duration(session, nanos)
            case .closeSession:
                rune_android_perf_close(session)
                session = nil
            }
        }
    }
}
#endif
