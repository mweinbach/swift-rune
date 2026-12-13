#if canImport(Dispatch) && !os(WASI)
import Dispatch
import Foundation

/// A benchmark can retain this measurement after the render thread has
/// consumed the worker's last pipeline. The quiet wait is not timed.
public final class EffectWarmTiming: @unchecked Sendable {
    public struct Sample: Sendable, Equatable {
        public let wallMs: Double
        public let cpuMs: Double
    }
    private let lock = NSLock()
    private var result: Sample?
    public var sample: Sample? { lock.withLock { result } }
    fileprivate func publish(_ value: Sample?) { lock.withLock { result = value } }

    /// GL links the layer programs on its owning thread.
    func measure(_ build: () throws -> Void) rethrows {
        let wall = ContinuousClock.now
        let cpu = threadCpuMark()
        publish(nil)
        try build()
        let elapsed = (ContinuousClock.now - wall).components
        publish(Sample(wallMs: Double(elapsed.seconds) * 1e3 + Double(elapsed.attoseconds) * 1e-15,
                       cpuMs: (cpu.flatMap(threadCpuSince) ?? 0) / 1e6))
    }

    /// Ordinary frame sampling never blocks on Windows cycle calibration.
    /// Call before running measurements that require the calibrated clock.
    public static func calibrateCpuClock() {
        #if os(Windows)
        _ = threadCpuMs()
        #endif
    }
}

/// A renderer owns its scheduling state on the drawing thread. Only Job
/// crosses threads. Its compiler receives a snapshot of immutable shader
/// inputs, never a reference to live renderer caches or the window.
final class EffectWarmWorker<Product: Sendable> {
    typealias Build = @Sendable (PrewarmEffects) throws -> Product
    typealias Answer = Result<Product, Error>
    typealias Completion = @Sendable (Bool) -> Void

    private var state = EffectWarmState<PrewarmEffects, UInt64>.idle
    private var generation: UInt64 = 0
    private var current: Job?
    private var draining: [Job] = []
    private let quiet: Double
    private let limit: Double
    private(set) var wanted: PrewarmEffects = .none
    let timing = EffectWarmTiming()

    init(quiet: Double = EffectWarmPace.quietSeconds, limit: Double = EffectWarmPace.limitSeconds) {
        self.quiet = quiet
        self.limit = limit
    }

    deinit { shutdown() }

    func setWanted(_ effects: PrewarmEffects) {
        guard effects != wanted else { return }
        shaderChanged()
        wanted = effects
    }

    var active: Bool { current?.running == true }
    var needsStart: Bool {
        guard case .idle = state else { return false }
        return !wanted.isEmpty
    }

    /// Call on a presented command buffer only. The worker must not
    /// compete with the first submission or a one-shot offscreen draw.
    func afterFrame(built: PrewarmEffects, build: @escaping Build) -> Completion? {
        guard needsStart else { return nil }
        let plan = EffectWarmMachine.normalizedWanted(wanted).intersection(.allEffects).subtracting(built)
        let effects = EffectWarmMachine.step(state: &state, event: .firstFrameFinished(hasWork: !plan.isEmpty))
        guard effects.contains(.spawnWorker) else { return nil }
        generation &+= 1
        timing.publish(nil)
        let job = Job(plan: plan, quiet: quiet, limit: limit, timing: timing, build: build)
        current = job
        _ = EffectWarmMachine.step(state: &state, event: .workerSpawned(token: generation))
        return { [weak job] completed in job?.start(completed: completed) }
    }

    func noteFrame() {
        current?.noteFrame()
    }

    /// A frame can claim a build while the worker is waiting. Once the
    /// worker starts that effect a frame waits only for its own result.
    func harvest(_ effect: PrewarmEffects) -> Answer? {
        current?.take(effect, required: true)
    }

    @discardableResult
    func poll(_ apply: (PrewarmEffects, Answer) -> Void) -> Bool {
        draining.removeAll { !$0.running }
        guard let job = current else { return false }
        let done = job.finished
        var answered: PrewarmEffects = []
        for effect in Job.order {
            if let result = job.take(effect, required: false) {
                answered.insert(effect)
                apply(effect, result)
            }
        }
        if done {
            _ = EffectWarmMachine.step(state: &state, event: .workerFinished(answered))
            _ = EffectWarmMachine.step(state: &state, event: .allConsumed)
            current = nil
        }
        return !answered.isEmpty
    }

    func wait() { current?.wait() }

    func shaderChanged() {
        _ = EffectWarmMachine.step(state: &state, event: .shaderChanged)
        if let job = current {
            job.cancel()
            if job.running { draining.append(job) }
        }
        current = nil
        draining.removeAll { !$0.running }
    }

    func shutdown() {
        _ = EffectWarmMachine.step(state: &state, event: .shutdown)
        current?.cancel()
        current?.wait()
        current = nil
        for job in draining { job.wait() }
        draining = []
    }

    private final class Job: @unchecked Sendable {
        static var order: [PrewarmEffects] { [.isolation, .plusLighter, .layerBlur, .backdropBlur] }
        private let condition = NSCondition()
        private let link = EffectWarmPace.Link()
        private let plan: PrewarmEffects
        private let timing: EffectWarmTiming
        private let quiet, limit: Double
        private var build: Build?
        private var active = false
        private var cancelled = false
        private var done = false
        private var lastFrame = 0.0
        private var reported: PrewarmEffects = []
        private var answers: [PrewarmEffects: Answer] = [:]

        init(plan: PrewarmEffects, quiet: Double, limit: Double, timing: EffectWarmTiming, build: @escaping Build) {
            self.plan = plan
            self.timing = timing
            self.quiet = quiet
            self.limit = limit
            self.build = build
        }

        var running: Bool { condition.withLock { active } }
        var finished: Bool { condition.withLock { done } }

        func start(completed: Bool) {
            condition.lock()
            guard !active, !done, !cancelled, let build else { condition.unlock(); return }
            self.build = nil
            guard completed else {
                done = true
                condition.broadcast()
                condition.unlock()
                return
            }
            active = true
            lastFrame = ProcessInfo.processInfo.systemUptime
            condition.unlock()
            DispatchQueue.global(qos: .utility).async { [self] in run(build) }
        }

        func cancel() {
            condition.lock()
            cancelled = true
            build = nil
            if !active { done = true }
            condition.broadcast()
            condition.unlock()
        }

        func wait() {
            condition.lock()
            while active { condition.wait() }
            condition.unlock()
        }

        func noteFrame() {
            condition.lock()
            if active && !cancelled {
                lastFrame = ProcessInfo.processInfo.systemUptime
                link.noteFrame()
                condition.signal()
            }
            condition.unlock()
        }

        func take(_ effect: PrewarmEffects, required: Bool) -> Answer? {
            guard plan.contains(effect) else { return nil }
            condition.lock()
            defer { condition.unlock() }
            if required, !reported.contains(effect), !cancelled, link.frameBegunOrClaim(effect) {
                while active && !cancelled && !reported.contains(effect) { condition.wait() }
            }
            return answers.removeValue(forKey: effect)
        }

        private func run(_ compile: Build) {
            defer {
                condition.lock()
                active = false
                done = true
                condition.broadcast()
                condition.unlock()
            }
            condition.lock()
            let start = ProcessInfo.processInfo.systemUptime
            while !cancelled {
                let now = ProcessInfo.processInfo.systemUptime
                guard let remaining = EffectWarmPace.restLeft(stillSeconds: now - lastFrame,
                    waitedSeconds: now - start, quietSeconds: quiet, limitSeconds: limit) else { break }
                _ = condition.wait(until: Date(timeIntervalSinceNow: remaining))
            }
            let ready = !cancelled
            condition.unlock()
            guard ready else { return }

            let wall = ContinuousClock.now
            let cpu = threadCpuMark()
            for effect in Self.order where plan.contains(effect) {
                let begin = condition.withLock { !cancelled && link.workerStart(effect) }
                guard begin else { continue }
                let result = Result { try compile(effect) }
                condition.lock()
                if !cancelled {
                    answers[effect] = result
                    reported.insert(effect)
                }
                condition.broadcast()
                condition.unlock()
            }
            let elapsed = (ContinuousClock.now - wall).components
            let sample = EffectWarmTiming.Sample(
                wallMs: Double(elapsed.seconds) * 1e3 + Double(elapsed.attoseconds) * 1e-15,
                cpuMs: (cpu.flatMap(threadCpuSince) ?? 0) / 1e6
            )
            // Replacement cancels under this lock before a new job can
            // clear the timing slot. A draining job cannot overwrite it.
            condition.withLock {
                if !cancelled { timing.publish(sample) }
            }
        }
    }
}
#endif
