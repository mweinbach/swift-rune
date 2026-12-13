import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

final class ImageUploadSubmissions: @unchecked Sendable {
    static let shared = ImageUploadSubmissions()
    private let lock = NSLock()
    private var total: UInt64 = 0
    func note() { lock.withLock { total &+= 1 } }
    var count: UInt64 { lock.withLock { total } }
}

/// Worker command streams submitted since launch. Shared-memory writes
/// do not open a command encoder and consequently do not contribute.
public func uploadEncodersSubmitted() -> UInt64 { ImageUploadSubmissions.shared.count }

public struct ImageUploadThreadCounters: Sendable, Equatable {
    public var texturesCreated: UInt64 = 0
    public var textureWrites: UInt64 = 0
    public var texturesAdopted: UInt64 = 0
    public var gpuCopies: UInt64 = 0
    public var uploadPagesVisited: UInt64 = 0
    public var ringRotations: UInt64 = 0
    public var ringCatchupBytes: UInt64 = 0
    public init() {}

    #if DEBUG && !os(WASI)
    private final class Local { var value = ImageUploadThreadCounters() }
    private static var current: Local {
        let key = "Rune.ImageUploadThreadCounters"
        if let box = Thread.current.threadDictionary[key] as? Local { return box }
        let box = Local()
        Thread.current.threadDictionary[key] = box
        return box
    }
    #endif
    @inline(__always)
    static func increment(_ field: WritableKeyPath<Self, UInt64>, by amount: UInt64 = 1) {
        #if DEBUG && !os(WASI)
        let box = current
        let previous = box.value[keyPath: field]
        box.value[keyPath: field] = previous > UInt64.max - amount ? UInt64.max : previous + amount
        #endif
    }
    fileprivate static func take() -> Self {
        #if DEBUG && !os(WASI)
        let box = current
        defer { box.value = Self() }
        return box.value
        #else
        return Self()
        #endif
    }
}

public func takeImageUploadThreadCounters() -> ImageUploadThreadCounters { .take() }

#if canImport(Dispatch) && !os(WASI)
private final class ImageUploadRegistry: @unchecked Sendable {
    static let shared = ImageUploadRegistry()
    private struct Ref { weak var worker: ImageUploadWorker? }
    private let lock = NSLock()
    private var workers: [UInt64: Ref] = [:]

    func replace(_ worker: ImageUploadWorker) {
        let previous = lock.withLock {
            workers.updateValue(Ref(worker: worker), forKey: worker.deviceKey)?.worker
        }
        // A replacement owns the registration before old work is cancelled.
        // Destroying an old guard must not unregister the new uploader.
        previous?.evict()
        registerGpuUploader(worker)
    }

    func remove(_ worker: ImageUploadWorker) {
        lock.withLock {
            if workers[worker.deviceKey]?.worker === worker {
                workers[worker.deviceKey] = nil
                unregisterGpuUploader(worker.deviceKey)
            }
        }
    }

    func get(_ key: UInt64) -> ImageUploadWorker? { lock.withLock { workers[key]?.worker } }
}

public func evictImageUploaderByKey(_ deviceKey: UInt64) {
    ImageUploadRegistry.shared.get(deviceKey)?.evict()
}

#if DEBUG
public func setResidentBudgetForTest(deviceKey: UInt64, maxEntries: Int, maxBytes: UInt64) {
    ImageUploadRegistry.shared.get(deviceKey)?.setBudget(entries: maxEntries, bytes: maxBytes)
}

public func evictAllResident(deviceKey: UInt64) {
    ImageUploadRegistry.shared.get(deviceKey)?.evictResidents()
}

public func installHalfWriteHook(deviceKey: UInt64, imageId: ImageId, hook: @escaping @Sendable () -> Void) {
    ImageUploadRegistry.shared.get(deviceKey)?.installHook(imageId, hook)
}

public func clearHalfWriteHook(deviceKey: UInt64, imageId: ImageId) {
    ImageUploadRegistry.shared.get(deviceKey)?.installHook(imageId, nil)
}
#endif

/// The queue retains decoded bytes but no caller's image ownership. Pipeline
/// teardown first invalidates the lifetime, atomically making every published
/// view unusable, then cancels pending writes outside the state lock.
final class ImageUploadWorker: GpuImageUploader, @unchecked Sendable {
    struct Resident {
        weak var slot: GpuResidentSlot?
        let bytes: UInt64
    }

    let deviceKey: UInt64
    let maxTextureDim: UInt32
    private let writer: any ImageTextureWriter
    private let tails: DeviceTailPool
    private weak var tracker: GpuDeviceTracker?
    private let alive = GpuImageLifetime()
    private let lock = NSCondition()
    private var closed = false
    private struct Job {
        let payload: GpuUploadPayload
        #if DEBUG
        let coordinator = ImageResidency.testCoordinator
        #endif

        func perform<R>(_ work: () -> R) -> R {
            #if DEBUG
            ImageResidency.$testCoordinator.withValue(coordinator, operation: work)
            #else
            work()
            #endif
        }
    }
    private var queued: [Job?] = []
    private var head = 0
    private var occupied: UInt8 = 0
    private let slots: Int
    private var residents: [Resident] = []
    private var bytes: UInt64 = 0
    private var maxBytes: UInt64 = 256 * 1024 * 1024
    private var maxEntries: Int = 512
    private var disabled: GpuRequiredFeatures = []
    #if DEBUG
    private var hooks: [ImageId: @Sendable () -> Void] = [:]
    func installHook(_ id: ImageId, _ hook: (@Sendable () -> Void)?) { lock.withLock { hooks[id] = hook } }
    #endif

    init(deviceKey: UInt64, maxTextureDim: UInt32, tracker: GpuDeviceTracker, writer: any ImageTextureWriter) {
        self.deviceKey = deviceKey
        self.maxTextureDim = max(1, maxTextureDim)
        self.tracker = tracker
        self.writer = writer
        tails = DeviceTailPool(deviceKey: deviceKey, maxTextureDim: maxTextureDim, writer: writer)
        slots = min(2, min(max(1, ProcessInfo.processInfo.activeProcessorCount), max(0, writer.workerCount)))
    }

    var isLive: Bool { slots > 0 && alive.isLive && tracker?.isLost == false }

    func setDisabled(_ features: GpuRequiredFeatures) {
        lock.withLock { disabled = features }
    }

    /// Decode callbacks may request a small mip before releasing their CPU
    /// bytes. A GL share context belongs to exactly one producer at a time.
    func publishTailSync(_ payload: GpuUploadPayload) -> Bool {
        guard isLive, payload.isAlive else { return false }
        if payload.hasLiveTail(deviceKey) { return true }
        let reserved = lock.withLock { () -> (Int, GpuRequiredFeatures)? in
            guard !closed, let slot = (0..<slots).first(where: { occupied & (1 << $0) == 0 }) else { return nil }
            occupied |= 1 << slot
            return (slot, disabled)
        }
        guard let (index, features) = reserved else { return false }
        defer {
            let pending = lock.withLock {
                if !closed && head < queued.count { return true }
                occupied &= ~(1 << index)
                lock.broadcast()
                return false
            }
            if pending { DispatchQueue.global(qos: .utility).async { [self] in drain(index) } }
        }
        return tails.publish(payload, worker: index, alive: alive, disabled: features)
    }

    func enqueue(_ payload: GpuUploadPayload) -> Bool {
        guard isLive, payload.isAlive else { return false }
        lock.lock()
        if closed { lock.unlock(); return false }
        queued.append(Job(payload: payload))
        let slot = (0..<slots).first { occupied & (1 << $0) == 0 }
        if let slot { occupied |= 1 << slot }
        lock.unlock()
        if let slot {
            DispatchQueue.global(qos: .utility).async { [self] in drain(slot) }
        }
        return true
    }

    /// Slot release and the empty-queue check share a lock with enqueue.
    /// An arriving payload can never be stranded behind an exiting worker.
    private func nextBatch(_ slot: Int) -> [Job]? {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, head < queued.count else {
            occupied &= ~(1 << slot)
            lock.broadcast()
            return nil
        }
        let stop = min(queued.count, head + 16)
        let jobs = queued[head..<stop].compactMap { $0 }
        for index in head..<stop { queued[index] = nil }
        head = stop
        if head == queued.count {
            queued.removeAll(keepingCapacity: head <= 256)
            head = 0
        } else if head >= 64 && head >= queued.count / 2 {
            queued.removeFirst(head)
            head = 0
        }
        return jobs
    }

    private func drain(_ index: Int) {
        let current = Thread.current.threadDictionary
        current["Rune.ImageUploadWorker"] = self
        defer { current.removeObject(forKey: "Rune.ImageUploadWorker") }
        while let jobs = nextBatch(index) {
            let disabled = lock.withLock { self.disabled }
            let heads = jobs.filter { job in
                job.perform { prepareTail(job.payload, worker: index, disabled: disabled) }
            }
            guard !heads.isEmpty else { continue }
            var encoded: [UploadedImageTexture?] = []
            encoded.reserveCapacity(heads.count)
            let ready = writer.submitImageBatch(worker: index) {
                for job in heads {
                    let texture = job.perform { encode(job.payload, worker: index, disabled: disabled) }
                    encoded.append(texture)
                }
            }
            for (i, job) in heads.enumerated() {
                job.perform {
                    guard ready, isLive, encoded.indices.contains(i), let texture = encoded[i] else {
                        job.payload.cancel(deviceKey: deviceKey)
                        return
                    }
                    publish(job.payload, texture: texture)
                }
            }
        }
    }

    private func prepareTail(_ payload: GpuUploadPayload, worker index: Int,
                             disabled: GpuRequiredFeatures) -> Bool {
        guard isLive && payload.isAlive else {
            payload.cancel(deviceKey: deviceKey)
            return false
        }
        if let level = payload.targetTailLevel {
            if tails.publish(payload, requested: level, worker: index, alive: alive, disabled: disabled) {
                payload.notifyTailPublished()
            } else {
                payload.cancel(deviceKey: deviceKey)
            }
            return false
        }
        let budget = ImageResidency.gpuBudgetActive()
        if budget {
            let published = tails.publish(payload, worker: index, alive: alive, disabled: disabled)
            if ImageResidency.headMipCount(baseSize: payload.size, mipCount: payload.mipCount) == 0 {
                if published { payload.releaseGpuOnlyCPU(); payload.notifyTailPublished() }
                payload.cancel(deviceKey: deviceKey)
                return false
            }
        }
        return true
    }

    private func encode(_ payload: GpuUploadPayload, worker index: Int,
                        disabled: GpuRequiredFeatures) -> UploadedImageTexture? {
        let hook: (@Sendable () -> Void)?
        #if DEBUG
        hook = lock.withLock { hooks[payload.id] }
        #else
        hook = nil
        #endif
        return writer.upload(.queued(payload), deviceKey: deviceKey,
            sourceId: payload.sourceId, generation: payload.generation, limit: maxTextureDim,
            disabled: disabled, worker: index, halfWritten: hook,
            budgetHead: ImageResidency.gpuBudgetActive(), shouldContinue: { isLive && payload.isAlive })
    }

    private func publish(_ payload: GpuUploadPayload, texture: UploadedImageTexture) {
        let head: (UInt64, any GpuHeadControl, Bool)? = texture.budgetHead.map {
            (texture.logicalBytes, $0, $0.supportsPurgeable)
        }
        if let slot = payload.publishWithBudget(deviceKey: deviceKey, alive: alive, handle: texture,
                                                budgetHead: head) {
            record(slot, bytes: texture.logicalBytes)
        }
    }

    private func trimLocked() -> [Resident] {
        var old: [Resident] = []
        while !residents.isEmpty && (residents.count > maxEntries || bytes > maxBytes) {
            let entry = residents.removeFirst()
            bytes -= min(bytes, entry.bytes)
            old.append(entry)
        }
        return old
    }

    private func record(_ slot: GpuResidentSlot, bytes amount: UInt64) {
        let evicted: [Resident] = lock.withLock {
            let next = Resident(slot: slot, bytes: amount)
            guard !closed, alive.isLive else { return [next] }
            // A generation replacement cannot be evicted by its old record.
            var used: UInt64 = 0
            residents.removeAll {
                guard let other = $0.slot, other !== slot else { return true }
                used += $0.bytes
                return false
            }
            residents.append(next)
            bytes = used + amount
            // The shared residency ledger owns LRU decisions while a process budget is
            // active. Keep weak handles here only for device teardown.
            return ImageResidency.gpuBudgetActive() ? [] : trimLocked()
        }
        for entry in evicted { entry.slot?.evictDevice(deviceKey) }
    }

    func setBudget(entries: Int, bytes: UInt64) {
        let evicted = lock.withLock {
            self.maxEntries = max(0, entries)
            self.maxBytes = bytes
            return trimLocked()
        }
        for entry in evicted { entry.slot?.evictDevice(deviceKey) }
    }

    func evictResidents() {
        let old = lock.withLock {
            defer { residents = []; bytes = 0 }
            return residents
        }
        for entry in old { entry.slot?.evictDevice(deviceKey) }
    }

    func evict() {
        alive.invalidate()
        tails.clear()
        ImageUploadRegistry.shared.remove(self)
        ImageResidency.evictDevice(deviceKey)
        let pending: [Job?] = lock.withLock {
            closed = true
            defer { queued = []; head = 0 }
            return queued
        }
        for job in pending { job?.payload.cancel(deviceKey: deviceKey) }
        evictResidents()
    }

    func shutdownAndJoin() {
        evict()
        // User callbacks from a successful publication may release the last
        // device owner. In that case the active stack already owns the writer.
        guard Thread.current.threadDictionary["Rune.ImageUploadWorker"] as? ImageUploadWorker !== self else { return }
        lock.lock()
        while occupied != 0 { lock.wait() }
        lock.unlock()
    }
}
#endif

/// Scoped registration for off-thread image uploads. No-op on platforms
/// without native GPU workers or when context sharing is unavailable.
public final class ImageUploadGuard: @unchecked Sendable {
    public let deviceKey: UInt64
    #if canImport(Dispatch) && !os(WASI)
    let worker: ImageUploadWorker?
    #endif

    private init() {
        deviceKey = 0
        #if canImport(Dispatch) && !os(WASI)
        worker = nil
        #endif
    }
    public static func noop() -> ImageUploadGuard { ImageUploadGuard() }

    static func registeredDevice(_ key: UInt64) -> UInt64? {
        #if canImport(Dispatch) && !os(WASI)
        if ImageUploadRegistry.shared.get(key)?.isLive == true { return key }
        #endif
        return nil
    }

    init(deviceKey: UInt64, maxTextureDim: UInt32, tracker: GpuDeviceTracker, writer: any ImageTextureWriter) {
        self.deviceKey = deviceKey
        ImageAtlasLimits.limitSide(maxTextureDim)
        #if canImport(Dispatch) && !os(WASI)
        let worker = ImageUploadWorker(deviceKey: deviceKey, maxTextureDim: maxTextureDim,
                                       tracker: tracker, writer: writer)
        self.worker = worker
        if worker.isLive { ImageUploadRegistry.shared.replace(worker) }
        #endif
    }

    public func evict() {
        #if canImport(Dispatch) && !os(WASI)
        worker?.evict()
        #endif
    }

    func setDisabled(_ features: GpuRequiredFeatures) {
        #if canImport(Dispatch) && !os(WASI)
        worker?.setDisabled(features)
        #endif
    }

    func shutdownAndJoin() {
        #if canImport(Dispatch) && !os(WASI)
        worker?.shutdownAndJoin()
        #endif
    }

    deinit { shutdownAndJoin() }
}
