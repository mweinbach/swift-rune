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
        case increaseWorkload(cpu: Bool, gpu: Bool)
        case spikeWorkload(cpu: Bool, gpu: Bool)
        case reportWorkDuration(WorkDurationSample)
        case closeSession
    }

    private(set) var targetNanos: Int64 = 8_333_333
    private(set) var unavailable = false
    private var uiThread: Int32 = 0
    private var presentThread: Int32 = 0
    private var lastActivity: Double?
    private var lastWake: Double?
    private var lastGesture: Double?
    private var lastSpike: Double?
    private var timings = GpuTimings()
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

    struct WorkDurationSample: Equatable {
        let workPeriodStart: Int64
        let total: Int64
        let cpu: Int64
        let gpu: Int64
    }

    static func frameWorkDurationSample(
        workPeriodStart: Int64, drawWall: UInt64, waitPresent: UInt64, submit: UInt64, gpu: UInt64?
    ) -> WorkDurationSample {
        let start = max(1, workPeriodStart)
        guard let rawGpu = gpu, rawGpu > 0 else {
            let cpu = frameWorkDuration(drawWall: drawWall, waitPresent: waitPresent, submit: submit)
            return WorkDurationSample(workPeriodStart: start, total: cpu, cpu: cpu, gpu: 0)
        }
        let gpu = min(rawGpu, 100_000_000)
        let ui = drawWall - min(waitPresent, drawWall)
        let cpu = min(100_000_000, max(1, min(ui, 100_000_000) + min(submit, 100_000_000)))
        let total = min(100_000_000, max(drawWall, cpu + gpu))
        return WorkDurationSample(workPeriodStart: start, total: Int64(total), cpu: Int64(cpu), gpu: Int64(gpu))
    }

    /// Timestamp queries can complete out of order. Keep an original wall-clock
    /// measurement until its own query arrives or the slot is needed again.
    struct GpuTimings {
        private struct Pending {
            let sequence: UInt64
            let start: Int64
            let drawWall: UInt64
            let waitPresent: UInt64
            let submit: UInt64

            func sample(gpu: UInt64?) -> WorkDurationSample {
                AndroidPerfHintTracker.frameWorkDurationSample(
                    workPeriodStart: start, drawWall: drawWall, waitPresent: waitPresent, submit: submit, gpu: gpu)
            }
        }

        private var pending = [Pending?](repeating: nil, count: 8)
        private var next = 0

        mutating func record(
            sequence: UInt64, start: Int64, drawWall: UInt64, waitPresent: UInt64, submit: UInt64
        ) -> WorkDurationSample? {
            let evicted = pending[next]?.sample(gpu: nil)
            pending[next] = Pending(sequence: sequence, start: start, drawWall: drawWall,
                                    waitPresent: waitPresent, submit: submit)
            next = (next + 1) % pending.count
            return evicted
        }

        mutating func takeMatched(sequence: UInt64, gpu: UInt64) -> WorkDurationSample? {
            guard gpu > 0, let index = pending.firstIndex(where: { $0?.sequence == sequence }) else { return nil }
            defer { pending[index] = nil }
            return pending[index]?.sample(gpu: gpu)
        }

        mutating func clear() {
            for index in pending.indices { pending[index] = nil }
            next = 0
        }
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
        let allowed = lastWake.map { now - $0 >= 0.25 } ?? true
        if idle && allowed {
            lastWake = now
            lastActivity = now
            actions.append(.increaseWorkload(cpu: true, gpu: true))
        }
        return actions
    }

    /// Crossing touch slop is independent of the initial touch wake.
    mutating func gestureStart(now: Double, ui: Int32, present: Int32? = nil) -> [Action] {
        var actions: [Action] = []
        guard ensureSession(ui: ui, present: present, actions: &actions) else { return [] }
        if lastGesture.map({ now - $0 >= 0.25 }) ?? true {
            lastGesture = now
            lastActivity = now
            actions.append(.increaseWorkload(cpu: true, gpu: true))
        }
        return actions
    }

    mutating func workloadSpike(now: Double, ui: Int32, present: Int32? = nil) -> [Action] {
        var actions: [Action] = []
        guard ensureSession(ui: ui, present: present, actions: &actions) else { return [] }
        if lastSpike.map({ now - $0 >= 0.25 }) ?? true {
            lastSpike = now
            lastActivity = now
            actions.append(.spikeWorkload(cpu: true, gpu: true))
        }
        return actions
    }

    mutating func complete(
        now: Double, drew: Bool, ui: Int32, present: Int32? = nil,
        workPeriodStart: Int64 = 1, drawWall: UInt64, waitPresent: UInt64 = 0, submit: UInt64 = 0,
        armedSequence: UInt64? = nil, completed: [(UInt64, UInt64)] = []
    ) -> [Action] {
        var actions: [Action] = []
        guard drew, ensureSession(ui: ui, present: present, actions: &actions) else { return [] }
        lastActivity = now
        for (sequence, gpu) in completed {
            if let matched = timings.takeMatched(sequence: sequence, gpu: gpu) {
                actions.append(.reportWorkDuration(matched))
            }
        }
        if let armedSequence {
            if let evicted = timings.record(sequence: armedSequence, start: workPeriodStart,
                                            drawWall: drawWall, waitPresent: waitPresent, submit: submit) {
                actions.append(.reportWorkDuration(evicted))
            }
        } else {
            actions.append(.reportWorkDuration(Self.frameWorkDurationSample(
                workPeriodStart: workPeriodStart, drawWall: drawWall, waitPresent: waitPresent,
                submit: submit, gpu: nil)))
        }
        return actions
    }

    mutating func suspend() -> [Action] {
        let active = isActive
        lastActivity = nil
        lastWake = nil
        lastGesture = nil
        lastSpike = nil
        timings.clear()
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
    private var windowIdentity: UInt?
    private var startNanos: Int64 = 0
    private var armedSequence: UInt64?
    private var completed: [(UInt64, UInt64)] = []
    // Multiple page runtimes can reuse an EGL renderer with outstanding queries.
    @MainActor private static var nextSequence: UInt64 = 0

    deinit { rune_android_perf_close(session) }

    func start(at now: Double, displayHz: () -> Float) {
        guard !tracker.unavailable else { return }
        startNanos = rune_android_perf_now()
        if let window = rune_android_frame_window(), windowIdentity != UInt(bitPattern: window) {
            windowIdentity = UInt(bitPattern: window)
            rune_android_perf_surface(session, window)
        }
        if now >= nextRateSample {
            let hz = displayHz()
            apply(tracker.setTarget(hz: hz))
            nextRateSample = now + 0.25
        }
        apply(tracker.start(now: now, ui: rune_android_current_tid()))
    }

    func gestureWake(at now: Double) {
        guard !tracker.unavailable else { return }
        apply(tracker.start(now: now, ui: rune_android_current_tid()))
    }

    func gestureStart(at now: Double) {
        guard !tracker.unavailable else { return }
        apply(tracker.gestureStart(now: now, ui: rune_android_current_tid()))
    }

    func workloadSpike(at now: Double) {
        guard !tracker.unavailable else { return }
        apply(tracker.workloadSpike(now: now, ui: rune_android_current_tid()))
    }

    @MainActor
    func timeGPU(on renderer: PortableGLRenderer, _ draw: () throws -> Void) rethrows {
        guard tracker.isActive, rune_android_perf_supports_v2() != 0, !renderer.gpuTracker.isLost else {
            return try draw()
        }
        for sample in renderer.pollGpuTimer() where sample.gpuUs > 0 {
            completed.append((sample.frameSeq, UInt64(sample.gpuUs) * 1_000))
        }
        Self.nextSequence &+= 1
        let sequence = Self.nextSequence
        guard renderer.beginGpuTimer(frameSeq: sequence) else { return try draw() }
        do {
            try draw()
            renderer.resolveGpuTimer()
            armedSequence = sequence
        } catch {
            renderer.abortGpuTimer()
            throw error
        }
    }

    func complete(since start: Double) {
        guard !tracker.unavailable else { return }
        // EGL work and submission use a single UI thread in the Swift hosts.
        let now = ProcessInfo.processInfo.systemUptime
        let nanos = UInt64(min(0.1, max(0, now - start)) * 1e9)
        apply(tracker.complete(now: now, drew: true, ui: rune_android_current_tid(),
                               workPeriodStart: startNanos, drawWall: nanos,
                               armedSequence: armedSequence, completed: completed))
        armedSequence = nil
        completed.removeAll(keepingCapacity: true)
    }

    func suspend() {
        nextRateSample = 0
        windowIdentity = nil
        armedSequence = nil
        completed.removeAll(keepingCapacity: true)
        apply(tracker.suspend())
    }

    private func open(_ threads: [Int32], target: Int64) {
        rune_android_perf_close(session)
        let window = rune_android_frame_window()
        windowIdentity = window.map { UInt(bitPattern: $0) }
        session = rune_android_perf_open_surface(threads, threads.count, target, window)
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
            case .increaseWorkload(let cpu, let gpu):
                rune_android_perf_boost(session, cpu ? 1 : 0, gpu ? 1 : 0, 0)
            case .spikeWorkload(let cpu, let gpu):
                rune_android_perf_boost(session, cpu ? 1 : 0, gpu ? 1 : 0, 1)
            case .reportWorkDuration(let sample):
                rune_android_perf_sample(session, sample.workPeriodStart, sample.total, sample.cpu, sample.gpu)
            case .closeSession:
                rune_android_perf_close(session)
                session = nil
            }
        }
    }
}
#endif
