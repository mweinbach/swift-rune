#if !os(WASI)
import Foundation

public enum SubmitError: Error, Sendable, Equatable {
    case channelFullNeedsSnapshot, disconnected
}

public enum ThreadedPacing: Sendable, Equatable {
    case displayClock(epoch: Double)
    case manual

    fileprivate var nowS: Double {
        switch self {
        case let .displayClock(epoch): max(0, ProcessInfo.processInfo.systemUptime - epoch)
        case .manual: 0
        }
    }
}

private enum PresenterCommand: Sendable {
    case snapshot(SceneSnapshot, Double)
    case patch(ScenePatch, Double)
    case overflow
    case advanceTo(Double)
    case surfaceChanged(SurfaceGeneration)
    case deviceLost(DeviceGeneration)
    case confirmPresented(FrameId, Double)
    case markDiscarded(FrameId)
    case setTargetPresent(FrameId, Double)
    case retireGpuFrame(FrameId)
    case recordGpuMs(Double)
    case sync(UInt64)

    var isPatch: Bool { if case .patch = self { return true }; return false }
    var evictable: Bool {
        switch self {
        case .confirmPresented, .setTargetPresent, .recordGpuMs, .retireGpuFrame: true
        default: false
        }
    }
}

private struct PresenterInbox {
    var commands: [PresenterCommand] = []
    var pendingPatches = 0
    var capacity: Int
    var shutdown = false
    var nextTicket: UInt64 = 0

    mutating func enqueue(_ command: PresenterCommand) -> SubmitError? {
        guard !shutdown else { return .disconnected }
        switch command {
        case .snapshot:
            commands.removeAll {
                switch $0 {
                case .snapshot, .patch, .overflow, .advanceTo: true
                default: false
                }
            }
            pendingPatches = 0
        case let .patch(patch, time):
            if pendingPatches >= capacity {
                if case var .patch(tail, _) = commands.last, tail.tryCoalescePropertyOnly(patch) != nil {
                    commands[commands.count - 1] = .patch(tail, time)
                    return nil
                }
                commands.removeAll { $0.isPatch }
                pendingPatches = 0
                if case .overflow = commands.last { return .channelFullNeedsSnapshot }
                commands.append(.overflow)
                return .channelFullNeedsSnapshot
            }
            pendingPatches += 1
        case let .surfaceChanged(generation):
            for i in commands.indices.reversed() {
                if case let .surfaceChanged(previous) = commands[i] {
                    commands[i] = .surfaceChanged(max(previous, generation))
                    return nil
                }
            }
        case let .deviceLost(generation):
            for i in commands.indices.reversed() {
                if case let .deviceLost(previous) = commands[i] {
                    commands[i] = .deviceLost(max(previous, generation))
                    return nil
                }
            }
        case .sync: break
        default:
            if case let .advanceTo(time) = command, case let .advanceTo(previous) = commands.last {
                if time.isFinite { commands[commands.count - 1] = .advanceTo(max(time, previous)) }
                return nil
            }
            if commands.count - pendingPatches >= 1_024 {
                if let i = commands.firstIndex(where: { $0.evictable }) {
                    commands.remove(at: i)
                } else if command.evictable {
                    return nil
                }
            }
        }
        commands.append(command)
        return nil
    }
}

private struct PresenterPublication {
    var state = PresentState.uninitialized
    var history: PresentedFrameRing
    var targets = TargetRegistry()
    var targetsGen: UInt64 = 0
    var stats = PresentCadenceStats()
    var feedback: [PresenterFeedback] = []
    var released = ReleasedFenceQueue()
    var activeFences = 0
    var workerWakeups: UInt64 = 0
    var syncDone: UInt64 = 0
    var stopped = false
}

/// Each mutable value is protected by its own condition. No callbacks occur
/// under either lock, and a worker never retains its public presenter object.
private final class PresenterWorker: @unchecked Sendable {
    private let wake = NSCondition()
    private var inbox: PresenterInbox
    private let changed = NSCondition()
    private var published: PresenterPublication

    init(config: PresenterConfig) {
        inbox = PresenterInbox(capacity: max(1, config.channelCapacity))
        let history = PresentedFrameRing(capacity: config.safeHistoryCapacity,
                                         maxExtrapolationS: config.safeMaxExtrapolationS,
                                         maxConfirmLagS: config.safeMaxConfirmLagS, countSharedFrames: false)
        published = PresenterPublication(history: history)
    }

    func submit(_ command: PresenterCommand) throws(SubmitError) {
        wake.lock()
        let failure = inbox.enqueue(command)
        wake.signal()
        wake.unlock()
        if let failure { throw failure }
    }

    func read<T, Failure: Error>(_ body: (inout PresenterPublication) throws(Failure) -> T) throws(Failure) -> T {
        changed.lock()
        defer { changed.unlock() }
        return try body(&published)
    }

    func sync() -> Bool {
        wake.lock()
        if inbox.shutdown {
            wake.unlock()
            return false
        }
        inbox.nextTicket = presentAdding(inbox.nextTicket)
        let ticket = inbox.nextTicket
        inbox.commands.append(.sync(ticket))
        wake.signal()
        wake.unlock()

        changed.lock()
        defer { changed.unlock() }
        while published.syncDone < ticket && !published.stopped { changed.wait() }
        return published.syncDone >= ticket
    }

    func shutdown(wait: Bool) {
        wake.lock()
        inbox.shutdown = true
        wake.broadcast()
        wake.unlock()
        guard wait else { return }
        changed.lock()
        while !published.stopped { changed.wait() }
        changed.unlock()
    }

    private func waitForWork(_ engine: InlinePresenter, pacing: ThreadedPacing)
        -> (commands: [PresenterCommand], tick: (AttemptToken, Double)?)? {
        wake.lock()
        defer { wake.unlock() }
        while !inbox.shutdown {
            if !inbox.commands.isEmpty {
                let batch = inbox.commands
                inbox.commands = []
                inbox.pendingPatches = 0
                return (batch, nil)
            }
            if case .displayClock = pacing, let (attempt, due) = engine.state.nextWake {
                let now = pacing.nowS
                if now + 1e-6 >= due { return ([], (attempt, now)) }
                _ = wake.wait(until: Date(timeIntervalSinceNow: min(1, max(0, due - now))))
            } else {
                wake.wait()
            }
        }
        return nil
    }

    func run(config: PresenterConfig, viewport: PresentRect, dpiScale: Float,
             pacing: ThreadedPacing, onFrame: PresenterFrameObserver?) {
        let engine = InlinePresenter(config: config, viewport: viewport, dpiScale: dpiScale, measureCPU: pacing != .manual)
        engine.enableRingDeltas()
        var wakeups: UInt64 = 0
        var frames: [PresentedFrame] = []
        while let (commands, tick) = waitForWork(engine, pacing: pacing) {
            wakeups = presentAdding(wakeups)
            var highestTicket: UInt64 = 0
            var pendingTime: Double?
            func flush() {
                if let time = pendingTime, let frame = engine.flushDeferredFrame(time) { frames.append(frame) }
                pendingTime = nil
            }
            for command in commands {
                if !command.isPatch { flush() }
                switch command {
                case let .snapshot(snapshot, time):
                    if let frame = engine.applySnapshot(snapshot, nowS: time) { frames.append(frame) }
                case let .patch(patch, time):
                    do {
                        try engine.applyPatch(patch, nowS: time, emitNow: false)
                        pendingTime = time
                    } catch {
                        // The engine already requested a snapshot for a sequence gap.
                        continue
                    }
                case .overflow: engine.notifyChannelOverflow()
                case let .advanceTo(time): frames.append(contentsOf: engine.advanceTo(time))
                case let .surfaceChanged(generation): engine.notifySurfaceChanged(generation)
                case let .deviceLost(generation): engine.notifyDeviceLost(generation)
                case let .confirmPresented(id, time): engine.confirmPresented(id, actualPresentS: time)
                case let .markDiscarded(id): engine.markDiscarded(id)
                case let .setTargetPresent(id, time): engine.setFrameTargetPresent(id, targetPresentS: time)
                case let .retireGpuFrame(id): engine.retireGpuFrame(id)
                case let .recordGpuMs(ms): engine.recordGpuMs(ms)
                case let .sync(ticket): highestTicket = max(highestTicket, ticket)
                }
            }
            flush()
            if let (token, time) = tick {
                if let frame = engine.tick(token, nowS: time) { frames.append(frame) }
            } else if case .displayClock = pacing, let (token, due) = engine.state.nextWake {
                let now = pacing.nowS
                if now + 1e-6 >= due, let frame = engine.tick(token, nowS: now) { frames.append(frame) }
            }
            if let onFrame {
                do {
                    for frame in frames { try onFrame(frame) }
                } catch {
                    shutdown(wait: false)
                    break
                }
            }
            frames.removeAll(keepingCapacity: frames.capacity <= 64)
            publish(engine, wakeups: wakeups, ticket: highestTicket, stopped: false)
        }
        engine.shutdown()
        publish(engine, wakeups: wakeups, ticket: 0, stopped: true)
    }

    private func publish(_ engine: InlinePresenter, wakeups: UInt64, ticket: UInt64, stopped: Bool) {
        let feedback = engine.drainFeedback()
        let changes = engine.drainRingDeltas()
        var retiredTargets: TargetRegistry?
        changed.lock()
        published.state = engine.state
        for delta in changes { published.history.applyDelta(delta) }
        if published.targetsGen != engine.targetsGen {
            retiredTargets = published.targets
            published.targets = engine.targets
            published.targetsGen = engine.targetsGen
        }
        published.stats = engine.stats
        published.activeFences = engine.activeFenceCount
        published.workerWakeups = wakeups
        for event in feedback {
            if case let .resourcesReleased(fences) = event {
                published.released.pushFiltering(fences) { engine.fenceRefCount($0) == 0 }
            } else {
                pushPresenterFeedback(event, into: &published.feedback)
            }
        }
        published.released.retain { engine.fenceRefCount($0) == 0 }
        published.syncDone = max(published.syncDone, ticket)
        published.stopped = stopped
        changed.broadcast()
        changed.unlock()
        withExtendedLifetime(retiredTargets) {}
    }
}

/// A dedicated scene worker with bounded patch submissions, ordered barrier
/// tickets and delta publication. Manual pacing never samples wall-clock time.
public final class ThreadedPresenter: @unchecked Sendable {
    public let config: PresenterConfig
    public let pacing: ThreadedPacing
    private let worker: PresenterWorker
    private let thread: Thread

    public init(config: PresenterConfig = PresenterConfig(), viewport: PresentRect, dpiScale: Float,
                pacing: ThreadedPacing = .displayClock(epoch: ProcessInfo.processInfo.systemUptime),
                onFrame: PresenterFrameObserver? = nil) {
        self.config = config
        self.pacing = pacing
        let worker = PresenterWorker(config: config)
        self.worker = worker
        thread = Thread {
            worker.run(config: config, viewport: viewport, dpiScale: dpiScale, pacing: pacing, onFrame: onFrame)
        }
        thread.name = "rune present-scene"
        thread.start()
    }

    deinit { shutdown() }

    public static func spawn(config: PresenterConfig, viewport: PresentRect, dpiScale: Float) -> ThreadedPresenter {
        ThreadedPresenter(config: config, viewport: viewport, dpiScale: dpiScale)
    }

    public static func spawnWith(config: PresenterConfig, viewport: PresentRect, dpiScale: Float,
                                 pacing: ThreadedPacing, onFrame: PresenterFrameObserver? = nil) -> ThreadedPresenter {
        ThreadedPresenter(config: config, viewport: viewport, dpiScale: dpiScale, pacing: pacing, onFrame: onFrame)
    }

    public var nowS: Double { pacing.nowS }
    public var state: PresentState { worker.read { $0.state } }
    public var isIdle: Bool { state.isIdle }
    public var latestFrame: PresentedFrame? { worker.read { $0.history.latest } }
    public var recentFrames: [PresentedFrame] { worker.read { $0.history.materializeAll() } }
    public var stats: PresentCadenceStats { worker.read { $0.stats } }
    public var workerWakeups: UInt64 { worker.read { $0.workerWakeups } }
    public var activeFenceCount: Int { worker.read { $0.activeFences } }
    public var hasFenceBackpressure: Bool { worker.read { $0.released.hasBackpressure } }
    public var pendingReleasedFenceCount: Int { worker.read { $0.released.pendingCount } }

    public func frameStatus(_ id: FrameId) -> FrameStatus? { worker.read { $0.history.statusOf(id) } }
    public func frameTiming(_ id: FrameId) -> PresenterFrameTiming? { worker.read { $0.history.timingOf(id) } }
    public func hitTest(_ query: HitQuery) -> HitOutcome {
        worker.read { $0.history.hitTest(query, targets: $0.targets) }
    }
    func selectFrameForQuery(_ query: HitQuery) throws(HitRejectReason)
        -> (PresentedFrame, HitTimestampTrust, TargetRegistry) {
        try worker.read { published throws(HitRejectReason) in
            let (frame, trust) = try published.history.selectFrameForQuery(query)
            return (frame, trust, published.targets)
        }
    }

    public func submitSnapshot(_ snapshot: SceneSnapshot, nowS: Double) throws(SubmitError) {
        try worker.submit(.snapshot(snapshot, nowS))
    }

    public func submitPatch(_ patch: ScenePatch, nowS: Double) throws(SubmitError) {
        try worker.submit(.patch(patch, nowS))
    }

    public func advanceTo(_ nowS: Double) throws(SubmitError) { try worker.submit(.advanceTo(nowS)) }

    public func notifySurfaceChanged(_ generation: SurfaceGeneration) throws(SubmitError) {
        try worker.submit(.surfaceChanged(generation))
    }

    public func notifyDeviceLost(_ generation: DeviceGeneration) throws(SubmitError) {
        try worker.submit(.deviceLost(generation))
    }

    public func setFrameTargetPresent(_ id: FrameId, targetPresentS: Double) throws(SubmitError) {
        try worker.submit(.setTargetPresent(id, targetPresentS))
    }

    public func recordFrameEncodedTarget(_ id: FrameId, encoded: FrameEncoded) throws(SubmitError) -> Bool {
        guard case let .displayClock(epoch) = pacing, let target = encoded.presentsAt else { return false }
        try setFrameTargetPresent(id, targetPresentS: max(0, target - epoch))
        return true
    }

    public func confirmPresented(_ id: FrameId, actualPresentS: Double) throws(SubmitError) {
        try worker.submit(.confirmPresented(id, actualPresentS))
    }

    public func markDiscarded(_ id: FrameId) throws(SubmitError) { try worker.submit(.markDiscarded(id)) }
    public func retireGpuFrame(_ id: FrameId) throws(SubmitError) { try worker.submit(.retireGpuFrame(id)) }
    public func recordGpuMs(_ ms: Double) throws(SubmitError) { try worker.submit(.recordGpuMs(ms)) }

    public func recordPlatformPresent(_ id: FrameId, presented: FramePresented) throws(SubmitError) -> Bool {
        guard case let .displayClock(epoch) = pacing else { return false }
        return try recordPlatformPresentWithEpoch(id, presented: presented, epoch: epoch)
    }

    public func recordPlatformPresentWithEpoch(_ id: FrameId, presented: FramePresented,
                                                epoch: Double) throws(SubmitError) -> Bool {
        guard let actual = presented.presentedAt else { return false }
        try confirmPresented(id, actualPresentS: max(0, actual - epoch))
        return true
    }

    public func drainFeedback() -> [PresenterFeedback] {
        worker.read { publication in
            var output = publication.feedback
            publication.feedback = []
            let fences = publication.released.drainAll { _ in true }
            if !fences.isEmpty { output.append(.resourcesReleased(fences: fences)) }
            return output
        }
    }

    public func drainReleasedFences() -> [ResourceFence] {
        worker.read { $0.released.drainAll { _ in true } }
    }

    public func drainReleasedFencesBatch(_ limit: Int) -> [ResourceFence] {
        worker.read { $0.released.drainBatch(limit) { _ in true } }
    }

    /// Includes observer callbacks. A callback executing on the worker cannot
    /// synchronously wait for itself to finish.
    @discardableResult
    public func sync() -> Bool { Thread.current !== thread && worker.sync() }
    public func shutdown() { worker.shutdown(wait: Thread.current !== thread) }
}
#endif
