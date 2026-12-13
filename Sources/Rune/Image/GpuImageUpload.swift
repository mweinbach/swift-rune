import Foundation

/// Stills larger than the shelf threshold use a dedicated multi-mip texture.
/// Warming an image opts it into the same path regardless of its dimensions.
public let STANDALONE_IMAGE_THRESHOLD: UInt32 = 256

public func isStandaloneSize(_ width: UInt32, _ height: UInt32) -> Bool {
    width > STANDALONE_IMAGE_THRESHOLD || height > STANDALONE_IMAGE_THRESHOLD
}

public struct StandalonePageMeta: Equatable, Sendable {
    public let sourceId: UInt64
    public let baseSize: SIMD2<UInt32>
    public let mipLevel: UInt32
    public let mipCount: UInt32
    public let gamut: ColorGamut
    public let generation: UInt64
    public internal(set) var gpuAllocID: UInt64 = 0
    public let levelBytes: Int
}

/// Renderer-owned texture and view data. Only the originating device may use it.
public typealias GpuImageHandle = any Sendable

/// A device keeps this alive until loss or shutdown. Slots observe the lifetime weakly.
public final class GpuImageLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var live = true

    public init() {}
    public var isLive: Bool { lock.withLock { live } }
    public func invalidate() { lock.withLock { live = false } }
}

/// A shared image may have one live texture per device. Its generations and uploads
/// are tracked separately, including the interval between publish and CPU release.
public final class GpuResidentSlot: @unchecked Sendable {
    private struct Key: Hashable {
        let device: UInt64
        let generation: UInt64
    }
    private struct Entry {
        let key: Key
        weak var lifetime: GpuImageLifetime?
        let handle: GpuImageHandle
    }
    private enum Pending {
        case none, all, device(UInt64)
    }
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var uploading: Set<Key> = []
    private var warm = false
    private var reload: Pending = .none
    private var tailSnapshot: ImageTailMip?
    private var tailRegistry: ImageTailRegistry?

    var published: ImageTailRegistry {
        lock.withLock {
            if let tailRegistry { return tailRegistry }
            let registry = ImageTailRegistry()
            tailRegistry = registry
            return registry
        }
    }

    func liveTails() -> [PublishedTail] {
        let registry = lock.withLock { tailRegistry }
        return registry?.snapshot() ?? []
    }

    func liveTail(device: UInt64?, generation: UInt64, level: Int? = nil) -> PublishedTail? {
        lock.withLock { tailRegistry }?.get(device, generation: generation, level: level)
    }

    func storeTailSnapshot(_ snapshot: ImageTailMip) {
        lock.withLock { tailSnapshot = snapshot }
    }

    func takeTailSnapshot(generation: UInt64) -> ImageTailMip? {
        lock.withLock {
            guard tailSnapshot?.generation == generation else { return nil }
            defer { tailSnapshot = nil }
            return tailSnapshot
        }
    }

    public init() {}

    var warmRequested: Bool { lock.withLock { warm } }
    func markWarmRequested() { lock.withLock { warm = true } }

    func notePendingReload(_ target: UInt64?) {
        lock.withLock {
            switch (reload, target) {
            case (.none, .some(let key)): reload = .device(key)
            case (.device(let old), .some(let key)) where key == old: break
            default: reload = .all
            }
        }
    }

    /// Distinguishes no pending reload from a request for every device.
    func takePendingReloadDevice() -> UInt64?? {
        lock.withLock {
            defer { reload = .none }
            switch reload {
            case .none: return nil
            case .all: return .some(nil)
            case .device(let key): return .some(key)
            }
        }
    }

    // A renderer handle may synchronously call back into the registry in deinit.
    // Always release retired handles after leaving this critical section.
    private func withLive<R>(evicting device: UInt64? = nil, _ body: () -> R) -> R {
        var retired: [Entry] = []
        let result = lock.withLock {
            var i = entries.count
            while i > 0 {
                i -= 1
                if entries[i].key.device == device || entries[i].lifetime?.isLive != true {
                    retired.append(entries.remove(at: i))
                }
            }
            return body()
        }
        withExtendedLifetime(retired) {}
        return result
    }

    public func handle(deviceKey: UInt64, generation: UInt64) -> GpuImageHandle? {
        let key = Key(device: deviceKey, generation: generation)
        return withLive { entries.first { $0.key == key }?.handle }
    }

    func anyLiveHandle(generation: UInt64) -> (deviceKey: UInt64, handle: GpuImageHandle)? {
        withLive { entries.first { $0.key.generation == generation }.map { ($0.key.device, $0.handle) } }
    }

    public func isResidentOn(_ deviceKey: UInt64) -> Bool {
        withLive { entries.contains { $0.key.device == deviceKey } }
    }

    public var isResident: Bool {
        let (hasLive, pending) = withLive { (!entries.isEmpty, uploading.map(\.device)) }
        // A cancelled queue on a gone device cannot postpone readiness forever.
        return hasLive && !pending.contains { !ImageUploaders.shared.live(device: $0).isEmpty }
    }

    func isResidentOrInFlight(_ deviceKey: UInt64, generation: UInt64) -> Bool {
        let key = Key(device: deviceKey, generation: generation)
        return withLive { uploading.contains(key) || entries.contains { $0.key == key } }
    }

    func tryBeginUpload(_ deviceKey: UInt64, generation: UInt64) -> Bool {
        let key = Key(device: deviceKey, generation: generation)
        return withLive {
            guard !entries.contains(where: { $0.key == key }) else { return false }
            return uploading.insert(key).inserted
        }
    }

    func publishEntry(deviceKey: UInt64, generation: UInt64, alive: GpuImageLifetime,
                      handle: GpuImageHandle) -> Bool {
        let key = Key(device: deviceKey, generation: generation)
        return withLive(evicting: deviceKey) {
            guard alive.isLive else {
                uploading.remove(key)
                return false
            }
            entries.append(Entry(key: key, lifetime: alive, handle: handle))
            return true
        }
    }

    func cancelUpload(_ deviceKey: UInt64, generation: UInt64) {
        _ = lock.withLock { uploading.remove(Key(device: deviceKey, generation: generation)) }
    }

    /// A superseded worker may finish releasing after the next generation
    /// has already published on this device. Never retire that replacement.
    /// The predicate tests only handle identity while the slot lock is held.
    func evictDevice(_ deviceKey: UInt64, matching predicate: (GpuImageHandle) -> Bool) {
        var retired: [Entry] = []
        lock.withLock {
            for index in entries.indices.reversed() where entries[index].key.device == deviceKey {
                if predicate(entries[index].handle) { retired.append(entries.remove(at: index)) }
            }
        }
        withExtendedLifetime(retired) {}
    }

    public func evictDevice(_ deviceKey: UInt64) {
        withLive(evicting: deviceKey) {
            uploading = uploading.filter { $0.device != deviceKey }
        }
    }
}

/// A queue item strongly owns only the decoded bytes. Dropping the last image and
/// pixel handles lets a worker skip the upload, even while the queue retains it.
public struct GpuUploadPayload: Sendable {
    public let id: ImageId
    public let sourceId: UInt64
    public let generation: UInt64
    public let gamut: ColorGamut
    private let decoded: DecodedImage
    /// Only the requested mip is written for an on-demand tail job.
    public let targetTailLevel: Int?
    private var wakeCache: Bool
    fileprivate func forHead(wakeCache: Bool) -> Self {
        var result = self
        result.wakeCache = wakeCache
        return result
    }
    private weak var state: CachedImageState?
    private weak var pixels: Pixels?
    private let gpuOnly: GpuOnlyImage?

    init(state: CachedImageState, pixels: Pixels, generation: UInt64,
         decoded: DecodedImage, gpuOnly: GpuOnlyImage?, targetTailLevel: Int? = nil, wakeCache: Bool = true) {
        self.targetTailLevel = targetTailLevel
        self.wakeCache = wakeCache
        id = state.id
        sourceId = pixels.id
        self.generation = generation
        gamut = decoded.gamut
        self.decoded = decoded
        self.state = state
        self.pixels = pixels
        self.gpuOnly = gpuOnly
    }

    public var isAlive: Bool { state != nil && pixels != nil }
    public var size: SIMD2<UInt32> { SIMD2(decoded.width, decoded.height) }
    public var mipCount: Int { decoded.mipCount }
    public var isBlocks: Bool { decoded.isBlocks }
    public var blockInfo: BlockUploadInfo? { decoded.blockInfo }

    public func blockLevel(_ level: Int) -> (width: UInt32, height: UInt32, bytes: [UInt8])? {
        decoded.blockLevel(level)
    }

    public func decodeBlockLevelRGBA(_ level: Int) -> (width: UInt32, height: UInt32, bytes: [UInt8])? {
        try? decoded.blocks?.decodeRaw(level)
    }

    /// Linear-light premultiplied RGBA8 stored with an sRGB transfer function.
    public func rgbaMip(_ level: Int) -> (width: UInt32, height: UInt32, bytes: [UInt8])? {
        decoded.withMip(level) { ($0, $1, Array($2)) }
    }

    /// Zero-copy read access for uploaders able to consume the original contiguous data.
    public func withRGBAMip<R>(_ level: Int, _ body: (UInt32, UInt32, Data) throws -> R) rethrows -> R? {
        try decoded.withMip(level, body)
    }

    @discardableResult
    public func publish(deviceKey: UInt64, alive: GpuImageLifetime, handle: GpuImageHandle) -> GpuResidentSlot? {
        publishWithBudget(deviceKey: deviceKey, alive: alive, handle: handle, budgetHead: nil)
    }

    /// Assign to a weak property on an uploader-owned control. A retained
    /// slot would keep its own control alive after the image is discarded.
    public func slotWeak() -> GpuResidentSlot? { state?.gpu }

    public func hasLiveTail(_ deviceKey: UInt64) -> Bool {
        state?.gpu.liveTail(device: deviceKey, generation: generation) != nil
    }

    public func hasLiveTailLevel(_ deviceKey: UInt64, _ level: Int) -> Bool {
        state?.gpu.liveTail(device: deviceKey, generation: generation, level: level) != nil
    }

    public func notifyTailPublished() { pixels?.notifyAll() }

    public func publishTail(_ tail: PublishedTail) -> Bool {
        guard tail.generation == generation, let pixels, pixels.generation == generation,
              let slot = state?.gpu, tail.level >= 0, tail.level < mipCount,
              targetTailLevel == nil || tail.level == targetTailLevel else { return false }
        return slot.published.publish(tail)
    }

    public func releaseGpuOnlyCPU() { gpuOnly?.releaseCPU(decoded) }

    public func registerBudgetHead(
        deviceKey: UInt64, bytes: UInt64, control: any GpuHeadControl, supportsPurgeable: Bool
    ) {
        guard ImageResidency.gpuBudgetActive() else { return }
        guard let pixels, state != nil, generation == pixels.generation else { control.release(); return }
        ImageResidency.registerHead(HeadRegistration(
            scope: ImageResidency.deviceScope(deviceKey), sourceID: sourceId,
            generation: generation, bytes: bytes, live: pixels,
            control: control, supportsPurgeable: supportsPurgeable
        ))
    }

    /// Publish a completed upload, installing its residency receipt before
    /// notifying consumers. A lost device cannot publish a late texture.
    @discardableResult
    public func publishWithBudget(
        deviceKey: UInt64, alive: GpuImageLifetime, handle: GpuImageHandle,
        budgetHead: (UInt64, any GpuHeadControl, Bool)?
    ) -> GpuResidentSlot? {
        guard let state, let pixels, generation == pixels.generation else {
            cancel(deviceKey: deviceKey)
            budgetHead?.1.release()
            return nil
        }
        let slot = state.gpu
        guard slot.publishEntry(deviceKey: deviceKey, generation: generation, alive: alive, handle: handle) else {
            budgetHead?.1.release()
            return nil
        }
        if let (bytes, control, purgeable) = budgetHead {
            registerBudgetHead(deviceKey: deviceKey, bytes: bytes, control: control, supportsPurgeable: purgeable)
        }
        if let gpuOnly {
            if ImageResidency.gpuBudgetActive(), !hasLiveTail(deviceKey),
               let first = ImageResidency.firstTailLevel(baseSize: size, mipCount: mipCount),
               let snapshot = ImageTailMip(decoded, level: first.level, generation: generation) {
                slot.storeTailSnapshot(snapshot)
            }
            gpuOnly.releaseCPU(decoded)
        }
        slot.cancelUpload(deviceKey, generation: generation)
        pixels.notifyAll()
        if wakeCache { state.notifyUploader() }
        return slot
    }

    public func cancel(deviceKey: UInt64) {
        if let level = targetTailLevel {
            state?.gpu.published.cancel(deviceKey, generation: generation, level: level)
        } else {
            state?.gpu.cancelUpload(deviceKey, generation: generation)
        }
    }
}

/// Renderer-side asynchronous upload queue. Enqueue returns false when the
/// renderer cannot accept work. Every accepted payload must be published or cancelled.
public protocol GpuImageUploader: AnyObject, Sendable {
    var deviceKey: UInt64 { get }
    var maxTextureDim: UInt32 { get }
    var isLive: Bool { get }
    func enqueue(_ payload: GpuUploadPayload) -> Bool
    func publishTailSync(_ payload: GpuUploadPayload) -> Bool
}

public extension GpuImageUploader {
    func publishTailSync(_ payload: GpuUploadPayload) -> Bool { false }
}

final class ImageUploaders: @unchecked Sendable {
    private static let process = ImageUploaders()
    static var shared: ImageUploaders {
        #if DEBUG
        ImageResidency.testCoordinator?.uploaders ?? process
        #else
        process
        #endif
    }
    private struct Weak {
        let key: UInt64
        weak var uploader: (any GpuImageUploader)?
    }
    private let lock = NSLock()
    private var entries: [Weak] = []

    // Hold weak tickets only. The registry must never keep an image or a
    // renderer alive while waiting for the first usable device.
    private var pending: [ObjectIdentifier: PendingTail] = [:]
    private var registration: UInt64 = 0

    private struct PendingTail: Sendable {
        weak var pixels: Pixels?
    }

    private func park(_ target: PendingTail, since token: UInt64) {
        guard let pixels = target.pixels else { return }
        let identity = ObjectIdentifier(pixels)
        let state = pixels.imageState
        let changed = lock.withLock {
            if registration != token { return true }
            if pending.count > 64 && pending.count.isMultiple(of: 64) {
                pending = pending.filter { $0.value.pixels != nil }
            }
            pending[identity] = target
            return false
        }
        // A CPU waiter may immediately drop its last handle and trim the
        // image atlas. Release this temporary upgrade before waking it.
        _ = consume pixels
        // A registration may have raced a failed publish. Retry it once
        // on that transition, never in a spin loop on a rejecting device.
        if changed { schedule(target) }
        else {
            state?.didParkTail()
            if !ImageResidency.gpuBudgetActive() { retryPending() }
        }
    }

    func retryPending() {
        let batch = lock.withLock {
            let batch = pending
            pending = [:]
            return batch
        }
        for target in batch.values { schedule(target) }
    }

    func schedule(_ pixels: Pixels) { schedule(PendingTail(pixels: pixels)) }

    private func schedule(_ target: PendingTail) {
        #if !os(WASI)
        guard target.pixels != nil else { return }
        let epoch = lock.withLock { registration }
        if !ImageResidency.gpuBudgetActive() {
            publish(target, forceCPU: true)
        } else if live(device: nil).isEmpty {
            park(target, since: epoch)
        } else {
            #if DEBUG
            let context = ImageResidency.testCoordinator
            #endif
            let run: @Sendable (Bool) -> Void = { [self] forceCPU in
                #if DEBUG
                ImageResidency.$testCoordinator.withValue(context) { publish(target, forceCPU: forceCPU) }
                #else
                publish(target, forceCPU: forceCPU)
                #endif
            }
            ImageDecoderPool.shared.enqueue({ run(false) }, unavailable: { run(true) })
        }
        #endif
    }

    func publishOnWorker(_ pixels: consuming Pixels) {
        publish(PendingTail(pixels: consume pixels), forceCPU: false)
    }

    private func publish(_ target: PendingTail, forceCPU: Bool) {
        let epoch = lock.withLock { registration }
        guard let pixels = target.pixels, let state = pixels.imageState else { return }
        if !state.publishPendingTail(into: consume pixels, forceCPU: forceCPU) {
            park(target, since: epoch)
        }
    }

    func replace(device: UInt64, with uploader: (any GpuImageUploader)?) {
        lock.withLock {
            entries.removeAll { $0.key == device || $0.uploader == nil }
            if let uploader {
                registration &+= 1
                entries.append(Weak(key: device, uploader: uploader))
            }
        }
    }

    func live(device: UInt64?) -> [any GpuImageUploader] {
        let candidates = lock.withLock {
            entries.removeAll { $0.uploader == nil }
            return entries.compactMap { device == nil || device == $0.key ? $0.uploader : nil }
        }
        return candidates.filter(\.isLive)
    }
}

public func registerGpuUploader(_ uploader: any GpuImageUploader) {
    let registry = ImageUploaders.shared
    registry.replace(device: uploader.deviceKey, with: uploader)
    registry.retryPending()
}

public func unregisterGpuUploader(_ deviceKey: UInt64) {
    ImageUploaders.shared.replace(device: deviceKey, with: nil)
}

/// A decoder can publish the first small mip before releasing its waiters.
/// The head keeps the same decoded bytes, even after a GPU-only lease drops.
struct BudgetDecodePlan {
    private let request: GpuUploadPayload
    private let uploaders: [any GpuImageUploader]
    private let published: Bool
    private let headCount: Int
    private let bytes: UInt64

    init?(state: CachedImageState, pixels: Pixels, decoded: DecodedImage, gpuOnly: GpuOnlyImage?) {
        guard !decoded.isAnimated, decoded.mipCount > 0, ImageResidency.gpuBudgetActive() else { return nil }
        let uploaders = ImageUploaders.shared.live(device: nil)
        guard !uploaders.isEmpty else { return nil }
        self.uploaders = uploaders
        let size = SIMD2(decoded.width, decoded.height)
        headCount = ImageResidency.headMipCount(baseSize: size, mipCount: decoded.mipCount)
        if let block = decoded.blockInfo {
            bytes = ImageResidency.blockHeadBytes(format: block.format, baseSize: size, mipCount: decoded.mipCount)
        } else {
            bytes = ImageResidency.rgbaHeadBytes(baseSize: size, mipCount: decoded.mipCount)
        }
        let payload = GpuUploadPayload(state: state, pixels: pixels, generation: pixels.generation,
                                       decoded: decoded, gpuOnly: gpuOnly, wakeCache: false)
        var any = false
        if ImageResidency.firstTailLevel(baseSize: size, mipCount: decoded.mipCount) != nil {
            for uploader in uploaders where uploader.publishTailSync(payload) { any = true }
            guard any else { return nil }
        }
        published = any
        request = payload.forHead(wakeCache: !any)
    }

    func enqueueHeads() {
        guard headCount > 0 else {
            if published { request.releaseGpuOnlyCPU() }
            return
        }
        guard let slot = request.slotWeak() else { return }
        if !slot.warmRequested {
            guard let budget = ImageResidency.gpuBudget(),
                  budget.resident >= bytes || budget.volatile >= bytes else { return }
        }
        for queue in uploaders {
            let key = queue.deviceKey
            guard slot.tryBeginUpload(key, generation: request.generation) else { continue }
            if !queue.enqueue(request) { request.cancel(deviceKey: key) }
        }
    }
}

extension CachedImageState {
    @discardableResult
    func dispatchTailUpload(pixels: Pixels, device: UInt64, level: Int) -> Bool {
        let generation = pixels.generation
        if gpu.liveTail(device: device, generation: generation, level: level) != nil { return true }
        guard let queue = ImageUploaders.shared.live(device: device).first else { return false }
        let (snapshot, owner) = uploadSnapshot()
        guard let snapshot, !snapshot.isAnimated, level >= 0, level < snapshot.mipCount else { return false }
        guard gpu.published.begin(device, generation: generation, level: level) else { return true }
        let payload = GpuUploadPayload(state: self, pixels: pixels, generation: generation,
                                       decoded: snapshot, gpuOnly: owner, targetTailLevel: level,
                                       wakeCache: false)
        if queue.enqueue(payload) { return true }
        payload.cancel(deviceKey: device)
        return false
    }

    @discardableResult
    func dispatchGpuUpload(pixels: Pixels, targetDevice: UInt64?) -> Bool {
        let uploaders = ImageUploaders.shared.live(device: targetDevice)
        guard !uploaders.isEmpty else { return false }
        let generation = pixels.generation
        let pending = uploaders.filter { !gpu.isResidentOrInFlight($0.deviceKey, generation: generation) }
        var active = pending.count != uploaders.count
        guard !pending.isEmpty else { return active }
        let (snapshot, gpuOnly) = uploadSnapshot()
        guard let snapshot else {
            if let gpuOnly {
                gpu.notePendingReload(targetDevice)
                gpuOnly.requestReload()
            }
            return active
        }
        guard !snapshot.isAnimated && snapshot.mipCount != 0 else { return active }
        let payload = GpuUploadPayload(state: self, pixels: pixels, generation: generation,
                                       decoded: snapshot, gpuOnly: gpuOnly)
        for queue in pending {
            let device = queue.deviceKey
            if !gpu.tryBeginUpload(device, generation: generation) || queue.enqueue(payload) {
                active = true
            } else {
                gpu.cancelUpload(device, generation: generation)
            }
        }
        return active
    }
}

extension CachedImage {
    /// Start uploading a decoded still image to each live renderer, or queue the
    /// request until decoding completes. Repeated calls coalesce by generation.
    public func warm() {
        state.gpu.markWarmRequested()
        if ImageResidency.gpuBudgetActive() { ImageResidency.touchWarmSource(pixels.id) }
        if !isResident && isReady { state.dispatchGpuUpload(pixels: pixels, targetDevice: nil) }
    }

    public var isResident: Bool { state.gpu.isResident }
    public func isResidentOn(_ deviceKey: UInt64) -> Bool { state.gpu.isResidentOn(deviceKey) }
}
