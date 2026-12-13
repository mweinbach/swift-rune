import Foundation

#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Timing constants for parked/lingering warmed GPUs (`crates/rune/src/render/warm.rs`).
public enum GpuWarmPolicy {
    public static let lingerDuration: TimeInterval = 30.0
    public static let parkedDuration: TimeInterval = 300.0
}

/// State of a macOS GPU prewarm slot (`crates/rune/src/render/prewarm.rs`).
public enum PrewarmSlotState: Sendable, Equatable {
    case idle
    case running
    case done
}

/// Generation-tracked queue of `prewarmGpuWith` callbacks (`crates/rune/src/render/prewarm.rs::Prepared`, `#2991`).
///
/// Each waiting closure runs on its own thread once the current prewarm generation produces a
/// `GpuHandle`. Starting a new prewarm (`begin`) forgets any previous handle while keeping waiting
/// closures queued; a superseded thread's `made` call is ignored; `failed` or `forget(dropWaiting: true)`
/// drops waiting closures outside the lock without running them.
public final class PrewarmPrepared: @unchecked Sendable {
    public static let shared = PrewarmPrepared()

    public typealias Prepare = @Sendable (GpuHandle) -> Void

    private enum HandleState {
        case unmade([Prepare])
        case made(GpuHandle)
    }

    private let lock = NSLock()
    private var state: HandleState = .unmade([])
    private var generation: UInt64 = 0

    public init() {}

    /// Runs `prepare` on a dedicated thread with the current prewarmed `GpuHandle`,
    /// or queues it until the active prewarm finishes.
    public func add(_ prepare: @escaping Prepare) {
        let ready: GpuHandle?
        lock.lock()
        switch state {
        case .made(let gpu):
            ready = gpu
        case .unmade(var waiting):
            waiting.append(prepare)
            state = .unmade(waiting)
            ready = nil
        }
        lock.unlock()
        if let ready {
            Self.run(prepare, gpu: ready)
        }
    }

    /// Starts a new prewarm generation: forgets the last made handle (keeping waiting closures)
    /// and returns the new generation token.
    @discardableResult
    public func begin() -> UInt64 {
        forget(dropWaiting: false)
    }

    /// Discards the current prewarm generation. When `dropWaiting` is true (cancel/shutdown),
    /// queued callbacks are dropped outside the lock without running.
    @discardableResult
    public func forget(dropWaiting: Bool) -> UInt64 {
        let dropped: HandleState
        let gen: UInt64
        lock.lock()
        generation &+= 1
        gen = generation
        switch state {
        case .made:
            dropped = state
            state = .unmade([])
        case .unmade:
            if dropWaiting {
                dropped = state
                state = .unmade([])
            } else {
                dropped = .unmade([])
            }
        }
        lock.unlock()
        _ = dropped
        return gen
    }

    /// Delivers the handle made by prewarm `generation`. Superseded generations are ignored.
    public func made(generation target: UInt64, gpu: GpuHandle) {
        let waiting: [Prepare]
        lock.lock()
        guard generation == target else {
            lock.unlock()
            return
        }
        switch state {
        case .unmade(let queued):
            waiting = queued
        case .made:
            waiting = []
        }
        state = .made(gpu)
        lock.unlock()
        for prepare in waiting {
            Self.run(prepare, gpu: gpu)
        }
    }

    /// Marks prewarm `generation` as failed: waiting callbacks are dropped outside the lock unrun.
    public func failed(generation target: UInt64) {
        let dropped: [Prepare]
        lock.lock()
        guard generation == target else {
            lock.unlock()
            return
        }
        switch state {
        case .unmade(let queued):
            dropped = queued
            state = .unmade([])
        case .made:
            dropped = []
        }
        lock.unlock()
        _ = dropped
    }

    private static func run(_ prepare: @escaping Prepare, gpu: GpuHandle) {
        let thread = Thread {
            prepare(gpu)
        }
        thread.name = "rune-gpu-prepare"
        thread.qualityOfService = .userInitiated
        thread.start()
    }
}

#if canImport(Metal)
/// Warmed Metal device + queue + health tracker + weak-lendable lease ready for window surfacing (`warm.rs` + `warmup.rs`).
public final class WarmedGpuHandle: @unchecked Sendable {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let tracker: GpuDeviceTracker
    public let deviceKey: DeviceKey
    public let lease: GpuLease
    public let pixelFormat: MTLPixelFormat
    public let warmedAt: Date
    public let librariesWarmed: Int

    #if canImport(QuartzCore)
    // Only an unused renderer can cross the worker boundary. Handing it
    // out consumes the payload, leaving the device lease usable elsewhere.
    private let rendererLock = NSLock()
    private var renderer: MetalRenderer?

    fileprivate func compileRenderer() throws {
        let ready = try MetalRenderer(warmed: self)
        rendererLock.withLock { renderer = ready }
    }

    internal func takeRenderer() -> MetalRenderer? {
        rendererLock.withLock {
            defer { renderer = nil }
            return isAlive ? renderer : nil
        }
    }
    #endif

    public init(
        device: MTLDevice,
        commandQueue: MTLCommandQueue,
        tracker: GpuDeviceTracker,
        deviceKey: DeviceKey = DeviceKey.next(),
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        warmedAt: Date = Date(),
        librariesWarmed: Int = 0
    ) {
        self.device = device
        self.commandQueue = commandQueue
        self.tracker = tracker
        self.deviceKey = deviceKey
        self.lease = GpuLease(device: device, commandQueue: commandQueue, tracker: tracker)
        self.pixelFormat = pixelFormat
        self.warmedAt = warmedAt
        self.librariesWarmed = librariesWarmed
    }

    public var isAlive: Bool {
        !tracker.isLost
    }

    /// Returns a weak `GpuHandle` lending this GPU's device and queue (`Gpu::handle`, `#2991`).
    public func gpuHandle() -> GpuHandle {
        GpuHandle(lease: lease, tracker: tracker, key: deviceKey)
    }
}

private func startGpuWarmThread(named name: String, _ work: @escaping @Sendable () -> Void) {
    let thread = Thread(block: work)
    thread.name = name
    thread.qualityOfService = .userInitiated
    thread.start()
}

/// Asynchronous prewarm slot matching `render/prewarm.rs`'s `Slot` (`Idle` / `Running` / `Done`).
public final class PrewarmSlot: @unchecked Sendable {
    private let cond = NSCondition()
    private var currentState: PrewarmSlotState = .idle
    private var slotGeneration: UInt64 = 0
    private var result: WarmedGpuHandle?
    private let prepared: PrewarmPrepared?
    /// Shut down (`State::Done` after `shutdown`): `start` and `take` do nothing until `reopen`.
    private var shut = false
    /// Warm-up threads still running, which `shutdown` waits for (`Slot::active`).
    private var active = 0

    public init(prepared: PrewarmPrepared? = nil) {
        self.prepared = prepared
    }

    public var state: PrewarmSlotState {
        cond.lock()
        defer { cond.unlock() }
        return currentState
    }

    /// Starts prewarming in the background if currently `.idle`.
    public func start(
        device: MTLDevice? = nil,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        emitEvents: Bool = false
    ) {
        cond.lock()
        guard currentState == .idle, !shut else {
            cond.unlock()
            return
        }
        let prepGen = prepared?.begin() ?? 0
        slotGeneration &+= 1
        let myGen = slotGeneration
        currentState = .running
        result = nil
        active += 1
        cond.unlock()

        startGpuWarmThread(named: "rune-gpu-prewarm") { [weak self] in
            let warmed = WarmGpuCoordinator.warmSynchronously(
                device: device,
                pixelFormat: pixelFormat,
                emitEvents: emitEvents
            )
            guard let self else { return }
            if let warmed {
                self.prepared?.made(generation: prepGen, gpu: warmed.gpuHandle())
            } else {
                self.prepared?.failed(generation: prepGen)
            }
            let discarded: WarmedGpuHandle?
            self.cond.lock()
            if self.slotGeneration == myGen && self.currentState == .running {
                self.result = warmed
                self.currentState = warmed != nil ? .done : .idle
                discarded = nil
            } else {
                discarded = warmed
            }
            self.active = max(0, self.active - 1)
            self.cond.broadcast()
            self.cond.unlock()
            _ = discarded
        }
    }

    /// Takes the warmed GPU handle (waiting if currently `.running` per `prewarm.rs::Slot::take`), resetting the slot to `.idle`.
    public func take() -> WarmedGpuHandle? {
        cond.lock()
        let waitGen = slotGeneration
        while currentState == .running && slotGeneration == waitGen {
            cond.wait()
        }
        guard !shut, slotGeneration == waitGen, currentState == .done else {
            cond.unlock()
            return nil
        }
        let handle = result
        result = nil
        currentState = .idle
        cond.unlock()
        if let handle, !handle.isAlive {
            return nil
        }
        return handle
    }

    /// Discards any in-flight or completed handle and starts a fresh warm-up.
    public func restart(
        device: MTLDevice? = nil,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        emitEvents: Bool = false
    ) {
        discard()
        start(device: device, pixelFormat: pixelFormat, emitEvents: emitEvents)
    }

    /// Invalidates any in-flight or completed handle and returns to `.idle` (forgetting last made handle).
    public func discard() {
        let dropped: WarmedGpuHandle?
        cond.lock()
        slotGeneration &+= 1
        dropped = result
        result = nil
        currentState = shut ? .done : .idle
        cond.broadcast()
        cond.unlock()
        prepared?.forget(dropWaiting: false)
        _ = dropped
    }

    /// Cancels prewarming and drops any waiting `prewarmGpuWith` callbacks without running them.
    public func cancel() {
        let dropped: WarmedGpuHandle?
        cond.lock()
        slotGeneration &+= 1
        dropped = result
        result = nil
        currentState = shut ? .done : .idle
        cond.broadcast()
        cond.unlock()
        prepared?.forget(dropWaiting: true)
        _ = dropped
    }

    /// Waits up to `timeout` seconds for an active `.running` warm-up to settle (for deterministic tests).
    @discardableResult
    public func waitUntilSettled(timeout: TimeInterval = 5.0) -> PrewarmSlotState {
        let deadline = Date().addingTimeInterval(max(0, timeout))
        cond.lock()
        while currentState == .running {
            if !cond.wait(until: deadline) {
                break
            }
        }
        let s = currentState
        cond.unlock()
        return s
    }

    /// Shut down before process teardown (`prewarm::shutdown`, upstream `d7ca6c5eb`): marks the
    /// slot done *before* dropping waiting `prewarmGpuWith` callbacks, so a concurrent `take()` or
    /// `start()` cannot adopt a device whose callbacks were already discarded, then waits up to
    /// `timeout` seconds for in-flight warm-up threads to exit.
    @discardableResult
    public func shutdown(timeout: TimeInterval = WarmMachine.shutdownTimeoutSeconds) -> WarmMachine.ShutdownOutcome {
        let dropped: WarmedGpuHandle?
        cond.lock()
        slotGeneration &+= 1
        dropped = result
        result = nil
        currentState = .done
        shut = true
        cond.broadcast()
        cond.unlock()
        _ = dropped
        prepared?.forget(dropWaiting: true)
        let deadline = Date().addingTimeInterval(max(0, timeout))
        cond.lock()
        defer { cond.unlock() }
        while active > 0 {
            if !cond.wait(until: deadline) {
                return active > 0 ? .timedOut(remaining: active) : .drained
            }
        }
        return .drained
    }

    /// Opens a shut-down slot again once no warm-up thread is left (`Slot::reopen`).
    public func reopen() {
        cond.lock()
        if shut && active == 0 {
            shut = false
            currentState = .idle
        }
        cond.unlock()
    }

    /// Whether the slot is shut down (`State::Done` after `shutdown`).
    public var isShutDown: Bool {
        cond.lock()
        defer { cond.unlock() }
        return shut
    }
}

/// Manages parked/lingering GPU warm state (`warm_gpu`, `warm_gpu_with`, `surface_gpu`, `park_gpu`).
public final class WarmGpuCoordinator: @unchecked Sendable {
    public static let shared = WarmGpuCoordinator(prepared: PrewarmPrepared.shared)

    private struct ParkedEntry {
        let handle: WarmedGpuHandle
        let parkedAt: Date
        let expiresAt: Date
    }

    private let cond = NSCondition()
    private var parked: ParkedEntry?
    private var parkGeneration: UInt64 = 0
    private var policyGeneration: UInt64 = 0
    private var makingUntil: Date?
    private var activeBuilds = 0
    private var stopped = false
    private static let workerKey = "Rune.WarmGpuCoordinator.worker"
    private var pendingCompletions: [@Sendable (WarmedGpuHandle?) -> Void] = []
    private let prewarmSlot: PrewarmSlot

    public init(prepared: PrewarmPrepared? = nil) {
        self.prewarmSlot = PrewarmSlot(prepared: prepared)
    }

    /// Synchronously warms `device` (precompiled metallib load + 8x8 offscreen clear pass).
    @discardableResult
    public static func warmSynchronously(
        device preferredDevice: MTLDevice? = nil,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        emitEvents: Bool = true
    ) -> WarmedGpuHandle? {
        if emitEvents {
            GpuEvents.starting()
        }
        guard let dev = preferredDevice ?? MetalAdapterPicker.select(),
              let queue = dev.makeCommandQueue() else {
            return nil
        }

        let tracker = GpuDeviceTracker(device: dev)
        GpuEvents.recordReady(backend: .metal)

        // Warm core shader libraries (prefers precompiled `.metallib` when bundled & fresh).
        var loaded = 0
        for entry in PrecompiledMetallib.builtinEntries {
            if (try? ShaderLibraryCache.load(
                named: entry.name,
                source: entry.source,
                requiredFunction: entry.requiredFunction,
                bundle: PrecompiledMetallib.runeResourceBundle,
                on: dev
            )) != nil {
                loaded += 1
            }
        }

        // Encode and commit an 8x8 offscreen clear pass matching `warm.rs` warmup pass.
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: 8,
            height: 8,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget]
        texDesc.storageMode = .private
        guard let tex = dev.makeTexture(descriptor: texDesc),
              let cmdBuf = queue.makeCommandBuffer() else { return nil }
        tracker.attach(to: cmdBuf)
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = tex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rpd.colorAttachments[0].storeAction = .store
        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else { return nil }
        enc.endEncoding()
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()

        guard cmdBuf.status == .completed, !tracker.isLost else { return nil }
        let warmed = WarmedGpuHandle(
            device: dev,
            commandQueue: queue,
            tracker: tracker,
            pixelFormat: pixelFormat,
            warmedAt: Date(),
            librariesWarmed: loaded
        )
        #if canImport(QuartzCore)
        do { try warmed.compileRenderer() }
        catch { return nil }
        #endif
        guard warmed.isAlive else { return nil }
        if emitEvents { GpuEvents.presented() }
        return warmed
    }

    /// Warms a GPU on a background thread and parks it for `GpuWarmPolicy.lingerDuration` (30s) for `surfaceGpu()`.
    public func warmGpu(
        device: MTLDevice? = nil,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        emitEvents: Bool = true
    ) {
        warmGpuWith(device: device, pixelFormat: pixelFormat, emitEvents: emitEvents, completion: nil)
    }

    /// Warms a GPU on a background thread, parks it for `lingerDuration` if alive (extending TTL if already warm/making), and invokes `completion`.
    public func warmGpuWith(
        device: MTLDevice? = nil,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        emitEvents: Bool = true,
        at now: Date = Date(),
        completion: (@Sendable (WarmedGpuHandle?) -> Void)?
    ) {
        let until = now.addingTimeInterval(GpuWarmPolicy.lingerDuration)
        let useWallClock = abs(now.timeIntervalSinceNow) < 5.0
        cond.lock()
        guard !stopped else { cond.unlock(); return }
        if let entry = parked, entry.handle.isAlive, now <= entry.expiresAt {
            let extended = max(entry.expiresAt, until)
            parkGeneration &+= 1
            let gen = parkGeneration
            parked = ParkedEntry(handle: entry.handle, parkedAt: entry.parkedAt, expiresAt: extended)
            cond.unlock()
            if abs(now.timeIntervalSinceNow) < 5.0 {
                scheduleExpirySweep(at: extended, generation: gen)
            }
            completion?(entry.handle)
            return
        }
        let retired = parked
        parked = nil
        defer { withExtendedLifetime(retired) {} }
        if let currentUntil = makingUntil {
            makingUntil = max(currentUntil, until)
            if let completion {
                pendingCompletions.append(completion)
            }
            cond.unlock()
            return
        }
        makingUntil = until
        activeBuilds += 1
        let startedUnder = policyGeneration
        parkGeneration &+= 1
        if let completion {
            pendingCompletions.append(completion)
        }
        cond.unlock()

        startGpuWarmThread(named: "rune-gpu-warm") { [self] in
            Thread.current.threadDictionary[Self.workerKey] = self
            defer {
                Thread.current.threadDictionary.removeObject(forKey: Self.workerKey)
                self.cond.lock()
                self.activeBuilds -= 1
                self.cond.broadcast()
                self.cond.unlock()
            }
            guard self.cond.withLock({ !self.stopped && self.policyGeneration == startedUnder }) else { return }
            let handle = Self.warmSynchronously(
                device: device,
                pixelFormat: pixelFormat,
                emitEvents: emitEvents
            )
            // Slow device creation cannot spend the unclaimed linger
            // interval. Explicit test timestamps continue to use their clock.
            let completed = useWallClock ? Date() : now
            self.cond.lock()
            guard !self.stopped, startedUnder == self.policyGeneration else {
                self.cond.unlock()
                return
            }
            let deadline = self.makingUntil
            self.makingUntil = nil
            let callbacks = self.pendingCompletions
            self.pendingCompletions.removeAll()
            var expireAt: Date?
            var expireGen: UInt64 = 0
            if let handle, handle.isAlive, let deadline {
                self.parkGeneration &+= 1
                expireGen = self.parkGeneration
                let expiry = max(deadline, completed.addingTimeInterval(GpuWarmPolicy.lingerDuration))
                self.parked = ParkedEntry(handle: handle, parkedAt: completed, expiresAt: expiry)
                if useWallClock { expireAt = expiry }
            }
            self.cond.broadcast()
            self.cond.unlock()

            if let expireAt {
                self.scheduleExpirySweep(at: expireAt, generation: expireGen)
            }
            for cb in callbacks {
                guard self.cond.withLock({ !self.stopped && self.policyGeneration == startedUnder }) else { break }
                cb(handle)
            }
        }
    }

    private func scheduleExpirySweep(at expiresAt: Date, generation: UInt64) {
        let delay = max(0, expiresAt.timeIntervalSinceNow)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let retired = self.cond.withLock { () -> ParkedEntry? in
                guard self.parkGeneration == generation else { return nil }
                defer { self.parked = nil }
                return self.parked
            }
            withExtendedLifetime(retired) {}
        }
    }

    /// Parks an already-created GPU handle for reuse (`GpuWarmPolicy.parkedDuration = 300s` by default, or `linger`).
    public func parkGpu(
        _ handle: WarmedGpuHandle,
        at now: Date = Date(),
        linger: TimeInterval = GpuWarmPolicy.parkedDuration
    ) {
        guard handle.isAlive else { return }
        let expiresAt = now.addingTimeInterval(max(0, linger))
        cond.lock()
        guard !stopped, makingUntil == nil else { cond.unlock(); return }
        if let entry = parked, entry.handle.isAlive && now <= entry.expiresAt {
            cond.unlock()
            return
        }
        let retired = parked
        parkGeneration &+= 1
        let generation = parkGeneration
        parked = ParkedEntry(handle: handle, parkedAt: now, expiresAt: expiresAt)
        cond.broadcast()
        cond.unlock()
        withExtendedLifetime(retired) {}
        if abs(now.timeIntervalSinceNow) < 5.0 {
            scheduleExpirySweep(at: expiresAt, generation: generation)
        }
    }

    /// Returns a parked (or prewarmed) GPU handle if alive and within its TTL, waiting if `warmGpu` is still running (`warm_tests.rs`).
    public func surfaceGpu(at now: Date = Date()) -> WarmedGpuHandle? {
        cond.lock()
        while !stopped && makingUntil != nil {
            cond.wait()
        }
        guard !stopped else { cond.unlock(); return nil }
        if let entry = parked {
            parked = nil
            cond.unlock()
            if entry.handle.isAlive && now <= entry.expiresAt {
                return entry.handle
            }
            return nil
        }
        cond.unlock()
        return prewarmSlot.take()
    }

    /// Sweeps an expired or lost parked handle without returning it.
    public func sweepExpired(at now: Date = Date()) {
        let retired = cond.withLock { () -> ParkedEntry? in
            guard let entry = parked, !entry.handle.isAlive || now > entry.expiresAt else { return nil }
            parked = nil
            return entry
        }
        withExtendedLifetime(retired) {}
    }

    /// Access to the background prewarm slot.
    public var slot: PrewarmSlot { prewarmSlot }

    /// Shuts the prewarm slot down before teardown (`prewarm::shutdown`, `d7ca6c5eb`).
    @discardableResult
    public func shutdownPrewarm(timeout: TimeInterval = WarmMachine.shutdownTimeoutSeconds) -> WarmMachine.ShutdownOutcome {
        let timeout = timeout.isFinite ? max(0, timeout) : WarmMachine.shutdownTimeoutSeconds
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let callbacks = retireHandles(stop: true)
        let prewarm = prewarmSlot.shutdown(timeout: max(0, deadline - ProcessInfo.processInfo.systemUptime))
        withExtendedLifetime(callbacks) {}
        var remaining = 0
        if case .timedOut(let count) = prewarm { remaining = count }
        let reentrant = (Thread.current.threadDictionary[Self.workerKey] as? WarmGpuCoordinator) === self
        cond.lock()
        while !reentrant && activeBuilds > 0 {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            if left <= 0 { break }
            _ = cond.wait(until: Date(timeIntervalSinceNow: left))
        }
        remaining += activeBuilds
        cond.unlock()
        return remaining == 0 ? .drained : .timedOut(remaining: remaining)
    }

    /// Reopens a shut-down prewarm slot (`device::reopen_prewarm`).
    public func reopenPrewarm() {
        cond.lock()
        defer { cond.unlock() }
        guard activeBuilds == 0 else { return }
        prewarmSlot.reopen()
        if !prewarmSlot.isShutDown { stopped = false }
    }

    /// Clears any parked or prewarmed handle (for tests).
    /// Retire cached and in-flight handles issued under the old policy. A
    /// late GPU thread must never take callbacks from the next generation.
    private func retireHandles(stop: Bool = false) -> [@Sendable (WarmedGpuHandle?) -> Void] {
        cond.lock()
        if stop { stopped = true }
        policyGeneration &+= 1
        parkGeneration &+= 1
        let retired = parked
        parked = nil
        makingUntil = nil
        let callbacks = pendingCompletions
        pendingCompletions.removeAll()
        cond.broadcast()
        cond.unlock()
        withExtendedLifetime(retired) {}
        return callbacks
    }

    func invalidateForPolicyChange() {
        let callbacks = retireHandles()
        #if os(macOS)
        if prewarmSlot.state != .idle && !prewarmSlot.isShutDown {
            prewarmSlot.restart()
        } else {
            prewarmSlot.discard()
        }
        #else
        prewarmSlot.discard()
        #endif
        for cb in callbacks { cb(nil) }
    }

    public func resetForTesting() {
        let callbacks = retireHandles()
        prewarmSlot.cancel()
        for cb in callbacks { cb(nil) }
    }
}
#endif
