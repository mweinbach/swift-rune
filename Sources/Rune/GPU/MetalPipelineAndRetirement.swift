import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

// MARK: - Timestamp Counter-Set Support (`ed8e5d46b`, `metal/query.rs`)

/// Portable timestamp query support check requiring both stage-boundary sampling and a
/// `"timestamp"` counter set (`ed8e5d46b`).
public enum MetalTimestampSupport {
    public static let timestampCounterSetName = "timestamp"

    public static func isSupported(stageBoundary: Bool, counterSetNames: [String]) -> Bool {
        stageBoundary && counterSetNames.contains(timestampCounterSetName)
    }
}

// MARK: - Raw Texture & View Descriptor Clamping (`ed8e5d46b`, `metal/resource.rs`)

/// Metadata normalized by `texture_from_raw` so mip and array layer counts are always at least 1 (`ed8e5d46b`).
public struct MetalRawTextureMetadata: Sendable, Equatable {
    public let width: UInt32
    public let height: UInt32
    public let mips: UInt32
    public let layers: UInt32
    public let sampleCount: UInt32
    public let dimension: GpuTextureDimension
    public let format: GpuTextureFormat

    public init(
        width: UInt32,
        height: UInt32,
        depthOrArrayLayers: UInt32,
        mipLevelCount: UInt32,
        sampleCount: UInt32 = 1,
        dimension: GpuTextureDimension = .d2,
        format: GpuTextureFormat = .rgba8Unorm
    ) {
        self.width = width
        self.height = height
        self.mips = max(mipLevelCount, 1)
        self.layers = max(depthOrArrayLayers, 1)
        self.sampleCount = max(sampleCount, 1)
        self.dimension = dimension
        self.format = format
    }

    /// Resolves a texture view's `(baseMip, mips, baseLayer, layers)` range without underflow (`ed8e5d46b`).
    public func viewRange(
        baseMipLevel: UInt32 = 0,
        mipLevelCount: UInt32? = nil,
        baseArrayLayer: UInt32 = 0,
        arrayLayerCount: UInt32? = nil
    ) -> LazyTextureInit.SubresourceRange {
        let resolvedMips = max(
            mipLevelCount ?? (mips > baseMipLevel ? mips - baseMipLevel : 0),
            1
        )
        let resolvedLayers = max(
            arrayLayerCount ?? (layers > baseArrayLayer ? layers - baseArrayLayer : 0),
            1
        )
        return LazyTextureInit.SubresourceRange(
            baseMip: baseMipLevel,
            mips: resolvedMips,
            baseLayer: baseArrayLayer,
            layers: resolvedLayers
        )
    }
}

// MARK: - Staging Row, Buffer & Texture Rect Math (`ed8e5d46b`, `crates/rune-staging`)

/// Overflow-safe staging buffer and texture-upload math matching `crates/rune-staging` (`ed8e5d46b`).
public enum GpuStagingMath {
    public static let copyBytesPerRowAlignment: UInt32 = 256

    /// Row stride in bytes for `width` pixels at `bytesPerPixel` bytes each, rounded up to 256.
    /// Saturates to the largest 256-aligned `UInt32` when the product would exceed `UInt32.max`.
    public static func paddedRowBytes(width: UInt32, bytesPerPixel: UInt32) -> UInt32 {
        let align = UInt64(copyBytesPerRowAlignment)
        let raw = UInt64(width) * UInt64(bytesPerPixel)
        let blocks = raw == 0 ? 0 : ((raw - 1) / align) + 1
        let (padded, ov) = blocks.multipliedReportingOverflow(by: align)
        let maxAligned = (UInt64(UInt32.max) / align) * align
        if ov || padded > maxAligned {
            return UInt32(maxAligned)
        }
        return UInt32(padded)
    }

    /// Copies `height` tightly packed rows of `rowBytes` each out of a buffer whose rows are
    /// `paddedRow` bytes apart, stopping at the first row `data` does not hold whole.
    public static func unpadRows(
        _ data: [UInt8],
        rowBytes: Int,
        height: UInt32,
        paddedRow: UInt32
    ) -> [UInt8] {
        guard rowBytes >= 0, height > 0 else { return [] }
        let h = Int(height)
        let (total, totalOv) = rowBytes.multipliedReportingOverflow(by: h)
        let reserve = totalOv ? data.count : min(total, data.count)
        var out: [UInt8] = []
        out.reserveCapacity(reserve)
        let stride = Int(paddedRow)
        for y in 0..<h {
            let (start, sOv) = y.multipliedReportingOverflow(by: stride)
            if sOv { break }
            let (end, eOv) = start.addingReportingOverflow(rowBytes)
            if eOv || end > data.count { break }
            out.append(contentsOf: data[start..<end])
        }
        return out
    }

    /// Next power-of-two capacity for `GrowBuffer`, falling back to `count` when past the largest
    /// representable power of two (`ed8e5d46b`).
    public static func growCapacity(for count: Int) -> Int {
        guard count > 0 else { return 0 }
        let maxPow2 = 1 << (Int.bitWidth - 2)
        if count > maxPow2 {
            return count
        }
        var cap = 1
        while cap < count {
            cap <<= 1
        }
        return cap
    }

    /// Saturating byte size for `GrowBuffer` allocation (`ed8e5d46b`).
    public static func growBufferByteSize(capacity: Int, stride: Int, minBytes: UInt64) -> UInt64 {
        guard capacity > 0, stride > 0 else { return minBytes }
        let (bytes, ov) = UInt64(capacity).multipliedReportingOverflow(by: UInt64(stride))
        return max(ov ? UInt64.max : bytes, minBytes)
    }

    /// Overflow-free `Readback.rowBytes` widened to `Int` before multiplying (`ed8e5d46b`).
    public static func readbackRowBytes(width: UInt32, bytesPerPixel: UInt32) -> Int {
        Int(width) * Int(bytesPerPixel)
    }

    /// Validates a staging rectangle write against mip 0 of a texture (`ed8e5d46b`).
    /// Returns the tightly packed byte length if valid, or `nil` for combined depth-stencil
    /// formats (no single block size), zero dimensions, overflow, out-of-bounds rect, or short data.
    public static func validateTextureRect(
        format: GpuTextureFormat,
        textureWidth: UInt32,
        textureHeight: UInt32,
        x: UInt32,
        y: UInt32,
        width: UInt32,
        height: UInt32,
        dataLength: Int
    ) -> Int? {
        guard width > 0, height > 0 else { return nil }
        guard let block = format.blockCopySize(aspect: .all) else { return nil }
        let (bw, bh) = format.blockDimensions
        guard x.isMultiple(of: bw), y.isMultiple(of: bh),
              width.isMultiple(of: bw), height.isMultiple(of: bh),
              let row = Int(exactly: UInt64(width / bw) * UInt64(block)),
              let rows = Int(exactly: height / bh) else { return nil }
        let (xEnd, xOv) = x.addingReportingOverflow(width)
        let (yEnd, yOv) = y.addingReportingOverflow(height)
        guard !xOv, xEnd <= textureWidth, !yOv, yEnd <= textureHeight else { return nil }
        let (byteLen, lenOv) = row.multipliedReportingOverflow(by: rows)
        guard !lenOv, dataLength >= byteLen else { return nil }
        return byteLen
    }

    /// Validates a full-width row write starting at `y` (`ed8e5d46b`).
    public static func validateTextureRows(
        format: GpuTextureFormat,
        textureWidth: UInt32,
        textureHeight: UInt32,
        y: UInt32,
        dataLength: Int
    ) -> (rowBytes: Int, rowCount: UInt32, byteLength: Int)? {
        guard let block = format.blockCopySize(aspect: .all) else { return nil }
        let (bw, bh) = format.blockDimensions
        guard textureWidth > 0, textureWidth.isMultiple(of: bw),
              let row = Int(exactly: UInt64(textureWidth / bw) * UInt64(block)),
              let rawCount = UInt32(exactly: dataLength / row), rawCount > 0 else { return nil }
        let (count, overflow) = rawCount.multipliedReportingOverflow(by: bh)
        guard !overflow else { return nil }
        guard let byteLen = validateTextureRect(
            format: format,
            textureWidth: textureWidth,
            textureHeight: textureHeight,
            x: 0,
            y: y,
            width: textureWidth,
            height: count,
            dataLength: dataLength
        ) else {
            return nil
        }
        return (Int(row), count, byteLen)
    }
}

// MARK: - Command Retirement: Reap vs Retire (`ed8e5d46b`, `metal/submit.rs`, `store.rs`, `resource.rs`)

/// Tracks in-flight GPU references to a shared Metal buffer or texture (`metal::resource::Uses`).
public final class MetalResourceUseCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int = 0
    private var submissions: [SharedTextureFence.Slot] = []
    // Manual holds are also used by imported resources without an encoder.
    // Allocate their completion cell only if a fence is actually requested.
    private var manual = 0
    private var manualFence: SharedTextureFence.Slot?

    public init() {}

    public var activeCount: Int {
        lock.withLock { count }
    }

    public func increment() {
        lock.withLock { count += 1; manual += 1 }
    }

    public func decrement() {
        lock.withLock {
            guard manual > 0 else { return }
            manual -= 1
            count -= 1
            if manual == 0 {
                manualFence?.finish()
                manualFence = nil
            }
        }
    }

    func beginUse(_ slot: SharedTextureFence.Slot) {
        lock.withLock {
            count += 1
            if !submissions.contains(slot) { submissions.append(slot) }
        }
    }

    func endUse() {
        lock.withLock {
            count -= 1
            submissions.removeAll { $0.serial == .max }
        }
    }

    /// For an imported or multi-queue texture no single serial is authoritative.
    /// In that case carry the individual slots through command completion.
    func captureFence(completionOnly: Bool = false) -> SharedTextureFence {
        lock.withLock {
            if count == 0 { return .idle }
            var pending: [SharedTextureFence.Slot] = []
            var last: UInt64 = 0
            for slot in submissions {
                let serial = slot.serial
                if serial == .max { continue }
                if serial == 0 || completionOnly { pending.append(slot) }
                else { last = max(last, serial) }
            }
            if manual != 0 {
                let slot = manualFence ?? SharedTextureFence.Slot()
                manualFence = slot
                pending.append(slot)
            }
            if !pending.isEmpty { return .pendingEncode(baseSerial: last, slots: pending) }
            return last == 0 ? .idle : .submission(last)
        }
    }

    func isFenceComplete(signaled: UInt64, fence: inout SharedTextureFence) -> Bool {
        fence.advance(signaled: signaled, idle: activeCount == 0)
    }

    /// True when no recorded or in-flight command buffer holds this resource; calls `reap()`
    /// once (running NO user callbacks) if currently busy (`ed8e5d46b`).
    public func isIdle(reaping queue: MetalCommandRetirementQueue) -> Bool {
        if activeCount == 0 { return true }
        _ = queue.reap()
        return activeCount == 0
    }
}

/// Retains objects and texture usage counters through a command's completion.
/// Keep small allocations hot and release an unusually large spike even when
/// Metal reports the same number of live frames each time.
final class MetalSubmissionKeep {
    private var objects: [AnyObject] = []
    private var counters: [MetalResourceUseCounter] = []
    private var submissions: [SharedTextureFence.Slot] = []
    private var smallObjectRuns: UInt8 = 0
    private var smallCounterRuns: UInt8 = 0

    var capacity: Int { max(objects.capacity, counters.capacity) }

    var objectCount: Int { objects.count }
    var counterCount: Int { counters.count }

    // The array's last eight retained entries are the recent pointer ring.
    // A repeated bind in that working set takes neither a retain nor a use.
    func append(_ object: AnyObject) {
        guard !objects.suffix(8).contains(where: { $0 === object }) else { return }
        objects.append(object)
    }

    func append(contentsOf source: MetalSubmissionKeep) {
        precondition(source !== self)
        objects.append(contentsOf: source.objects)
        counters.append(contentsOf: source.counters)
        submissions.append(contentsOf: source.submissions)
        source.submissions.removeAll(keepingCapacity: true)
        source.objects.removeAll(keepingCapacity: true)
        source.counters.removeAll(keepingCapacity: true)
    }

    func use(_ counter: MetalResourceUseCounter) {
        guard !counters.suffix(8).contains(where: { $0 === counter }) else { return }
        if submissions.isEmpty { submissions.append(.init()) }
        counter.beginUse(submissions[0])
        counters.append(counter)
    }

    func useCount(_ counter: MetalResourceUseCounter) -> Int {
        counters.reduce(0) { $0 + ($1 === counter ? 1 : 0) }
    }

    private static func clear<Item>(_ entries: inout [Item], smallRuns: inout UInt8) {
        let small = entries.count <= entries.capacity / 4
        if entries.capacity > 512 && small {
            smallRuns &+= 1
            if entries.capacity > 2_048 || smallRuns >= 4 {
                entries.removeAll(keepingCapacity: false)
                entries.reserveCapacity(128)
                smallRuns = 0
                return
            }
        } else {
            smallRuns = 0
        }
        entries.removeAll(keepingCapacity: true)
    }

    func stampSubmit(_ serial: UInt64) {
        for slot in submissions { slot.stamp(serial) }
    }

    private func releaseUses() {
        for slot in submissions { slot.finish() }
        submissions.removeAll(keepingCapacity: true)
        for counter in counters { counter.endUse() }
    }

    func clearForReuse() {
        releaseUses()
        Self.clear(&counters, smallRuns: &smallCounterRuns)
        Self.clear(&objects, smallRuns: &smallObjectRuns)
    }

    deinit { releaseUses() }
}

public final class MetalCommandRetirementQueue: @unchecked Sendable {
    private struct PendingSubmission {
        let serial: UInt64
        var completed: Bool
        let keep: MetalSubmissionKeep?
        let externalWait: Bool
    }

    private struct QueuedCallback {
        let afterSerial: UInt64
        let body: @Sendable (Bool) -> Void
    }

    private struct Frame {
        let surfaceID: UInt64
        let serial: UInt64
    }

    private let lock = NSLock()
    private var nextSerial: UInt64 = 1
    private var retiredSerial: UInt64 = 0
    private var pending: [PendingSubmission] = []
    private var callbacks: [QueuedCallback] = []
    private var dispatching = false
    private var frames: [Frame] = []
    private var spareKeeps: [MetalSubmissionKeep] = []
    private var failure: String?
    private var lossReason = GpuDeviceLostReason.unknown
    private var lossCallback: (@Sendable (GpuDeviceLostReason, String) -> Void)?
    private let spareStores = MetalSpareStoreList()
    #if !os(WASI)
    private let waiter = GpuPaceWaiter()
    #endif

    public init() {}

    deinit {
        #if !os(WASI)
        waiter.close()
        #endif
    }

    func registerSpareStore(_ store: MetalBufferStore) { spareStores.register(store) }

    @discardableResult
    public func trimIdleSpareStores(now: Double? = nil, force: Bool = false) -> Int {
        spareStores.trim(now: now, force: force)
    }

    public var pendingCount: Int { lock.withLock { pending.count } }
    public var queuedCallbackCount: Int { lock.withLock { callbacks.count } }
    public var lostReason: String? { lock.withLock { failure } }
    public var isEmpty: Bool {
        lock.withLock { pending.isEmpty && callbacks.isEmpty && !dispatching }
    }
    var pooledKeepCount: Int { lock.withLock { spareKeeps.count } }

    /// Dispatch callbacks ready from earlier work before exposing this submission.
    @discardableResult
    public func submit(keep resources: [MetalResourceUseCounter] = [], surfaceID: UInt64? = nil) -> UInt64 {
        retire()
        trimIdleSpareStores()
        return recordSubmission(keep: resources, surfaceID: surfaceID)
    }

    /// Reserve a real Metal command's serial before committing it. The caller
    /// dispatches callbacks once the complete batch has reached the queue.
    func recordSubmission(
        keep resources: [MetalResourceUseCounter] = [], retaining object: AnyObject? = nil,
        surfaceID: UInt64? = nil, externalWait: Bool = false, encoded: MetalSubmissionKeep? = nil
    ) -> UInt64 {
        var keep: MetalSubmissionKeep?
        if !resources.isEmpty || object != nil || encoded != nil {
            let list = lock.withLock { spareKeeps.popLast() } ?? MetalSubmissionKeep()
            if let encoded { list.append(contentsOf: encoded) }
            for counter in resources { list.use(counter) }
            if let object { list.append(object) }
            keep = list
        }
        return lock.withLock {
            let serial = nextSerial
            nextSerial &+= 1
            keep?.stampSubmit(serial)
            pending.append(PendingSubmission(serial: serial, completed: false, keep: keep, externalWait: externalWait))
            if let surfaceID, failure == nil { frames.append(Frame(surfaceID: surfaceID, serial: serial)) }
            return serial
        }
    }

    /// Install a one-shot callback. A new registration after loss receives
    /// the original reason immediately, including destruction by the owner.
    public func setDeviceLostCallback(_ callback: @escaping @Sendable (GpuDeviceLostReason, String) -> Void) {
        var retired: (@Sendable (GpuDeviceLostReason, String) -> Void)?
        let lost = lock.withLock {
            if let failure {
                let reason = lossReason
                callbacks.insert(.init(afterSerial: 0, body: { _ in callback(reason, failure) }), at: 0)
                return true
            }
            retired = lossCallback
            lossCallback = callback
            return false
        }
        withExtendedLifetime(retired) {}
        if lost { dispatchReadyCallbacks() }
    }

    /// Called with the state lock. Notify loss before invalid mappings or
    /// completion callbacks, while retaining submitted resources until their
    /// actual driver completion.
    private func recordLoss(reason: GpuDeviceLostReason, message: String) {
        guard failure == nil else { return }
        failure = message
        lossReason = reason
        frames.removeAll()
        if let callback = lossCallback {
            callbacks.insert(.init(afterSerial: 0, body: { _ in callback(reason, message) }), at: 0)
            lossCallback = nil
        }
    }

    public func destroy() {
        lock.withLock { recordLoss(reason: .destroyed, message: "Device was destroyed.") }
        #if !os(WASI)
        waiter.notify()
        #endif
        dispatchReadyCallbacks()
    }

    /// Mark a completion from a driver callback. Leave application callbacks
    /// on the poll/submit path, off the driver's completion thread.
    public func markCompleted(_ serial: UInt64, error: String? = nil) {
        lock.withLock {
            guard let idx = pending.firstIndex(where: { $0.serial == serial }) else { return }
            pending[idx].completed = true
            if let error { recordLoss(reason: .unknown, message: error) }
        }
        #if !os(WASI)
        waiter.notify()
        #endif
    }

    public func markAllCompleted() {
        lock.withLock {
            for idx in pending.indices { pending[idx].completed = true }
        }
        #if !os(WASI)
        waiter.notify()
        #endif
    }

    private func after(_ callback: @escaping @Sendable (Bool) -> Void) {
        let lost = lock.withLock {
            callbacks.append(QueuedCallback(afterSerial: nextSerial &- 1, body: callback))
            return failure != nil
        }
        if lost { dispatchReadyCallbacks() }
    }

    public func onSubmittedWorkDone(_ callback: @escaping @Sendable () -> Void) {
        after { _ in callback() }
    }

    /// Returns false if a failed command made the requested mapping invalid.
    public func mapAfterWork(_ callback: @escaping @Sendable (Bool) -> Void) {
        after { lost in callback(!lost) }
    }

    /// Release completed keeps without invoking client code on the write path.
    @discardableResult
    public func reap() -> UInt64 { retireInner(runCallbacks: false) }

    @discardableResult
    public func retire() -> UInt64 { retireInner(runCallbacks: true) }

    @discardableResult
    public func poll() -> UInt64 {
        let done = retire()
        trimIdleSpareStores()
        return done
    }

    @discardableResult
    public func writeIdle(resource: MetalResourceUseCounter, _ write: () -> Void) -> Bool {
        guard resource.isIdle(reaping: self) else { return false }
        write()
        return true
    }

    private func retireInner(runCallbacks: Bool) -> UInt64 {
        var released: [MetalSubmissionKeep] = []
        let done: UInt64 = lock.withLock {
            let count = pending.prefix(while: { $0.completed }).count
            if count > 0 {
                retiredSerial = pending[count - 1].serial
                for command in pending.prefix(count) {
                    if let keep = command.keep { released.append(keep) }
                }
                pending.removeFirst(count)
                let retired = frames.prefix(while: { $0.serial <= retiredSerial }).count
                if retired > 0 { frames.removeFirst(retired) }
            }
            return retiredSerial
        }
        // Releasing application objects may enter the queue again.
        for keep in released { keep.clearForReuse() }
        if !released.isEmpty {
            lock.withLock { spareKeeps.append(contentsOf: released.prefix(8 - spareKeeps.count)) }
        }
        if runCallbacks { dispatchReadyCallbacks() }
        return done
    }

    /// Reentrant poll calls can reap more serials, but may never dispatch a
    /// second callback inside one already running on this or another thread.
    private func dispatchReadyCallbacks() {
        guard lock.withLock({
            if dispatching { return false }
            dispatching = true
            return true
        }) else { return }
        while true {
            let next: (QueuedCallback, Bool)? = lock.withLock {
                let lost = failure != nil
                guard let first = callbacks.first, lost || first.afterSerial <= retiredSerial else {
                    dispatching = false
                    return nil
                }
                return (callbacks.removeFirst(), lost)
            }
            guard let (item, lost) = next else { return }
            item.body(lost)
        }
    }

    #if !os(WASI)
    public enum WaitStatus: Equatable, Sendable {
        case queueEmpty
        case waitSucceeded
    }

    public enum WaitError: Error, Equatable, Sendable {
        case wrongSubmissionIndex(requested: UInt64, last: UInt64)
        case timeout
    }

    @discardableResult
    public func wait(for submission: UInt64? = nil, timeout: TimeInterval? = nil) throws -> WaitStatus {
        let last = lock.withLock { nextSerial &- 1 }
        let target = submission ?? last
        guard target <= last else { throw WaitError.wrongSubmissionIndex(requested: target, last: last) }
        let completed = waiter.wait(for: target, timeout: timeout, reap: {
            let done = self.reap()
            return self.lostReason == nil ? done : target
        })
        let done = retire()
        trimIdleSpareStores(force: submission == nil && done >= target)
        guard completed || done >= target else { throw WaitError.timeout }
        return isEmpty ? .queueEmpty : .waitSucceeded
    }

    /// Never block a write on an open encoder or on a command that waits
    /// for an external producer. Either can require this same owner thread.
    /// A CPU zero at submit can precede later recordings which merely hold a
    /// reference. Only already submitted work can race it. Never block a client
    /// waiting for an external event that they have not signaled yet.
    func waitForCommittedUses(_ uses: MetalResourceUseCounter) -> Bool {
        let target: UInt64? = lock.withLock {
            var last: UInt64 = 0
            var blocked = false
            for command in pending where !command.completed {
                blocked = blocked || command.externalWait
                if let keep = command.keep, keep.useCount(uses) > 0 {
                    if blocked { return nil }
                    last = command.serial
                }
            }
            return last
        }
        guard let target else { return false }
        if target == 0 { return true }
        return waiter.wait(for: target, timeout: nil, reap: { self.paceProgress() })
    }

    public func waitTextureIdle(_ uses: MetalResourceUseCounter) -> Bool {
        if uses.isIdle(reaping: self) { return true }
        let target: UInt64? = lock.withLock {
            let active = uses.activeCount
            if active == 0 { return 0 }
            var submitted = 0
            var last: UInt64?
            var blocked = false
            for command in pending {
                if command.externalWait && !command.completed { blocked = true }
                let count = command.keep?.useCount(uses) ?? 0
                if count != 0 {
                    if blocked { return nil }
                    last = command.serial
                    submitted += count
                }
            }
            return submitted >= active ? last : nil
        }
        guard let target else { return false }
        if target != 0 { noteSharedTextureWait() }
        _ = waiter.wait(for: target, timeout: nil, reap: { self.reap() })
        return uses.activeCount == 0
    }

    private func paceProgress() -> UInt64 {
        let done = reap()
        return lock.withLock { failure == nil ? done : .max }
    }

    /// Returns the oldest outstanding serial if the given surface has no
    /// free slots. Passing nil counts frames across the entire queue.
    public func tryPace(surfaceID: UInt64? = nil, maxInFlight: Int = 2) -> UInt64? {
        reap()
        return lock.withLock {
            var oldest: UInt64?
            var count = 0
            for frame in frames where surfaceID == nil || surfaceID == frame.surfaceID {
                if oldest == nil { oldest = frame.serial }
                count += 1
                if count >= max(1, maxInFlight) { return oldest }
            }
            return nil
        }
    }

    public func oldestInFlight(surfaceID: UInt64) -> UInt64? {
        tryPace(surfaceID: surfaceID, maxInFlight: 1)
    }

    public func pace(surfaceID: UInt64? = nil, maxInFlight: Int = 2) {
        if let target = tryPace(surfaceID: surfaceID, maxInFlight: maxInFlight) {
            _ = waiter.wait(for: target, timeout: 1, reap: { self.paceProgress() })
        }
    }

    public func armPaceWake(surfaceID: UInt64, target: UInt64, wake: GpuPaceWake?) {
        waiter.arm(surfaceID: surfaceID, target: target, wake: wake) { [weak self] in
            self?.paceProgress() ?? .max
        }
    }

    public func cancelPaceWake(surfaceID: UInt64) { waiter.cancel(surfaceID: surfaceID) }
    #endif
}

// MARK: - Shader IR, Derived Layout & Pipeline Scopes (`ed8e5d46b`, `c0111a857`, `c9a418d3e`)

public enum MetalShaderStage: String, Sendable, Equatable, Hashable {
    case vertex
    case fragment
    case compute
}

public struct MetalShaderEntryPoint: Sendable, Equatable, Hashable {
    public let name: String
    public let stage: MetalShaderStage
    public let bindGroups: [UInt32]
    public let immediateSize: UInt32

    public let resources: [MetalShaderBinding]
    public let workgroupSize: SIMD3<UInt32>?
    public let workgroupMemory: [UInt32]

    public init(name: String, stage: MetalShaderStage, bindGroups: [UInt32] = [], immediateSize: UInt32 = 0,
                resources: [MetalShaderBinding] = [], workgroupSize: SIMD3<UInt32>? = nil,
                workgroupMemory: [UInt32] = []) {
        self.name = name
        self.stage = stage
        self.resources = resources
        self.workgroupSize = workgroupSize
        self.workgroupMemory = workgroupMemory
        self.bindGroups = resources.isEmpty ? bindGroups : Set(bindGroups + resources.map(\.group)).sorted()
        self.immediateSize = immediateSize
    }
}

/// Error payload for Metal shader parsing, layout derivation, and pipeline creation (`c0111a857`).
public struct MetalShaderError: Error, Sendable, Equatable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let message: String
    public let kind: Kind

    public enum Kind: Sendable, Equatable { case validation, compiler }

    @inline(never) init(reporting message: @autoclosure () -> String) {
        self.init(message())
    }

    public init(_ message: String, kind: Kind = .validation) {
        self.message = message
        self.kind = kind
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public var description: String { message }
}

/// Validated shader metadata. A known bundled shader defers reflection until
/// a pipeline needs its layout. Copies share both success and failure.
public struct MetalShaderIR: Sendable, Equatable {
    private typealias Parsed = Result<[MetalShaderEntryPoint], MetalShaderError>

    private final class Deferred: @unchecked Sendable {
        private let lock = NSLock()
        private var output: Parsed?
        private var parse: (@Sendable () -> Parsed)?

        init(parse: @escaping @Sendable () -> Parsed) { self.parse = parse }

        var result: Parsed {
            lock.withLock {
                if let output { return output }
                guard let parse else { return .failure("Missing shader source") }
                let output = parse()
                self.output = output
                self.parse = nil
                return output
            }
        }

        var current: Parsed? { lock.withLock { output } }
    }

    private enum Storage: Sendable {
        case parsed(Parsed)
        case deferred(Deferred)
    }

    public let label: String
    public let sourceID: MetalShaderSourceID?
    private let storage: Storage

    public var parsed: Result<[MetalShaderEntryPoint], MetalShaderError> {
        switch storage {
        case let .parsed(value): value
        case let .deferred(task): task.result
        }
    }

    public var wasParsed: Bool {
        if case let .deferred(task) = storage { return task.current != nil }
        return true
    }

    public var ready: Bool {
        if !wasParsed { return true }
        if case .success = parsed { return true }
        return false
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.label == rhs.label && lhs.parsed == rhs.parsed
    }

    public init(label: String, entryPoints: [MetalShaderEntryPoint]) {
        self.label = label
        self.sourceID = nil
        self.storage = .parsed(.success(entryPoints))
    }

    public init(label: String, parseError: String) {
        self.label = label
        self.sourceID = nil
        self.storage = .parsed(.failure(MetalShaderError(parseError)))
    }

    init(label: String, sourceID: MetalShaderSourceID, deferred: Bool,
         parse: @escaping @Sendable () -> Result<[MetalShaderEntryPoint], MetalShaderError>) {
        self.label = label
        self.sourceID = sourceID
        self.storage = deferred ? .deferred(Deferred(parse: parse)) : .parsed(parse())
    }

    public func resolveEntry(stage: MetalShaderStage, named entry: String?) -> Result<MetalShaderEntryPoint, MetalShaderError> {
        switch parsed {
        case .failure(let err):
            return .failure(MetalShaderError(reporting: "\(label): \(err.message)"))
        case .success(let points):
            if let entry {
                if let match = points.first(where: { $0.stage == stage && $0.name == entry }) {
                    return .success(match)
                }
                return .failure(MetalShaderError(reporting: "\(label): entry point '\(entry)' not found for stage \(stage.rawValue)"))
            }
            let matching = points.filter { $0.stage == stage }
            if matching.count == 1, let only = matching.first {
                return .success(only)
            }
            return .failure(MetalShaderError(reporting: "\(label): no unique entry point for stage \(stage.rawValue)"))
        }
    }
}

/// Pipeline layout metadata (`metal::layout::LayoutRaw`, `c0111a857`).
public struct MetalPipelineLayoutDesc: Sendable, Equatable {
    public let groupCount: Int
    public let immediateSize: UInt32

    public let bindings: MetalBindingLayout?

    public static let empty = MetalPipelineLayoutDesc(groupCount: 0, immediateSize: 0)

    public init(groupCount: Int, immediateSize: UInt32 = 0) {
        self.groupCount = max(groupCount, 0)
        self.immediateSize = immediateSize
        self.bindings = nil
    }

    public init(bindings: MetalBindingLayout) {
        self.groupCount = bindings.groups.count
        self.immediateSize = bindings.immediateSize
        self.bindings = bindings
    }

    public func bindGroupLayout(_ index: Int) -> [GpuBindGroupLayoutEntry]? {
        guard (0..<groupCount).contains(index) else { return nil }
        return bindings?.groups[index] ?? []
    }
}

/// Derives a pipeline layout from shader stages without trapping when parsing fails or an entry point is missing (`c0111a857`).
public enum MetalDerivedLayout {
    public struct StageUse: Sendable, Equatable {
        public let module: MetalShaderIR
        public let entry: String?
        public let stage: MetalShaderStage

        public init(module: MetalShaderIR, entry: String?, stage: MetalShaderStage) {
            self.module = module
            self.entry = entry
            self.stage = stage
        }
    }

    public static func derive(
        label: String, uses: [StageUse], features: GpuRequiredFeatures = .metal, limits: GpuDeviceLimits = .defaults
    ) -> Result<MetalPipelineLayoutDesc, MetalShaderError> {
        do {
            let active = try bindingLayout(label: label, uses: uses, features: features, limits: limits)
            if active.groups.allSatisfy({ $0.isEmpty }) {
                return .success(.init(groupCount: active.groups.count, immediateSize: active.immediateSize))
            }
            return .success(.init(bindings: active))
        } catch {
            let message = String(describing: error)
            return .failure(MetalShaderError(message.hasPrefix("\(label):") ? message : "\(label): \(message)"))
        }
    }
}

/// Depth-clip mode matching `MTLDepthClipMode`.
public enum MetalDepthClipSetting: Sendable, Equatable {
    case clip
    case clamp
}

/// Compute pipeline handle whose `isValid == false` when creation failed inside an error scope (`ed8e5d46b`, `c0111a857`).
public struct MetalComputePipelineHandle: Sendable, Equatable {
    public let id: UInt64
    public let label: String
    public let isValid: Bool
    public let layout: MetalPipelineLayoutDesc

    public init(id: UInt64, label: String, isValid: Bool, layout: MetalPipelineLayoutDesc) {
        self.id = id
        self.label = label
        self.isValid = isValid
        self.layout = layout
    }
}

/// Render pipeline handle whose `isValid == false` when creation failed inside an error scope (`c0111a857`, `c9a418d3e`).
public struct MetalRenderPipelineHandle: Sendable, Equatable {
    public let id: UInt64
    public let label: String
    public let isValid: Bool
    public let layout: MetalPipelineLayoutDesc
    public let hasDepthStencil: Bool
    public let depthClip: MetalDepthClipSetting

    public init(
        id: UInt64,
        label: String,
        isValid: Bool,
        layout: MetalPipelineLayoutDesc,
        hasDepthStencil: Bool = false,
        depthClip: MetalDepthClipSetting = .clip
    ) {
        self.id = id
        self.label = label
        self.isValid = isValid
        self.layout = layout
        self.hasDepthStencil = hasDepthStencil
        self.depthClip = depthClip
    }
}

/// Creates compute & render pipeline handles, capturing layout-derivation and compile failures
/// into the active `GpuErrorScopeStack` instead of trapping (`ed8e5d46b`, `c0111a857`).
public final class MetalPipelineFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var nextId: UInt64 = 1

    public init() {}

    private func allocateId() -> UInt64 {
        lock.withLock {
            let id = nextId
            nextId &+= 1
            return id
        }
    }

    /// Creates a compute pipeline handle; captures failures into `scopes` (`.internal` then `.validation`).
    /// Returns `.failure` only if no matching error scope was active.
    public func createComputePipeline(
        label: String = "compute pipeline",
        layout: MetalPipelineLayoutDesc? = nil,
        module: MetalShaderIR,
        entryPoint: String? = nil,
        scopes: GpuErrorScopeStack,
        compileBackend: ((MetalShaderEntryPoint, MetalPipelineLayoutDesc) -> Result<Void, MetalShaderError>)? = nil
    ) -> Result<MetalComputePipelineHandle, MetalShaderError> {
        let resolvedLayout: Result<MetalPipelineLayoutDesc, MetalShaderError>
        if let layout {
            resolvedLayout = .success(layout)
        } else {
            resolvedLayout = MetalDerivedLayout.derive(
                label: label,
                uses: [MetalDerivedLayout.StageUse(module: module, entry: entryPoint, stage: .compute)]
            )
        }
        let built: Result<MetalPipelineLayoutDesc, MetalShaderError> = resolvedLayout.flatMap { lay in
            module.resolveEntry(stage: .compute, named: entryPoint).flatMap { ep in
                if let compileBackend {
                    return compileBackend(ep, lay).map { lay }
                }
                return .success(lay)
            }
        }
        switch built {
        case .success(let finalLayout):
            return .success(MetalComputePipelineHandle(
                id: allocateId(),
                label: label,
                isValid: true,
                layout: finalLayout
            ))
        case .failure(let error):
            let msg = error.message.hasPrefix("\(label):") ? error.message : "\(label): \(error.message)"
            if (error.kind == .compiler && scopes.capture(.internal, message: msg)) || scopes.report(.validation, message: msg) {
                return .success(MetalComputePipelineHandle(
                    id: allocateId(),
                    label: label,
                    isValid: false,
                    layout: .empty
                ))
            }
            return .failure(MetalShaderError(msg, kind: error.kind))
        }
    }

    /// Creates a render pipeline handle; captures layout-derivation and compile failures into `scopes`.
    public func createRenderPipeline(
        label: String = "pipeline",
        layout: MetalPipelineLayoutDesc? = nil,
        vertex: MetalShaderIR,
        vertexEntry: String? = nil,
        fragment: (module: MetalShaderIR, entry: String?)? = nil,
        hasDepthStencil: Bool = false,
        depthClip: MetalDepthClipSetting = .clip,
        scopes: GpuErrorScopeStack,
        compileBackend: ((MetalPipelineLayoutDesc) -> Result<Void, MetalShaderError>)? = nil
    ) -> Result<MetalRenderPipelineHandle, MetalShaderError> {
        let resolvedLayout: Result<MetalPipelineLayoutDesc, MetalShaderError>
        if let layout {
            resolvedLayout = .success(layout)
        } else {
            var uses = [MetalDerivedLayout.StageUse(module: vertex, entry: vertexEntry, stage: .vertex)]
            if let fragment {
                uses.append(MetalDerivedLayout.StageUse(module: fragment.module, entry: fragment.entry, stage: .fragment))
            }
            resolvedLayout = MetalDerivedLayout.derive(label: label, uses: uses)
        }
        let built: Result<MetalPipelineLayoutDesc, MetalShaderError> = resolvedLayout.flatMap { lay in
            vertex.resolveEntry(stage: .vertex, named: vertexEntry).flatMap { _ in
                if let fragment {
                    return fragment.module.resolveEntry(stage: .fragment, named: fragment.entry).map { _ in lay }
                }
                return .success(lay)
            }.flatMap { validLay in
                if let compileBackend {
                    return compileBackend(validLay).map { validLay }
                }
                return .success(validLay)
            }
        }
        switch built {
        case .success(let finalLayout):
            return .success(MetalRenderPipelineHandle(
                id: allocateId(),
                label: label,
                isValid: true,
                layout: finalLayout,
                hasDepthStencil: hasDepthStencil,
                depthClip: depthClip
            ))
        case .failure(let error):
            let msg = error.message.hasPrefix("\(label):") ? error.message : "\(label): \(error.message)"
            if (error.kind == .compiler && scopes.capture(.internal, message: msg)) || scopes.report(.validation, message: msg) {
                return .success(MetalRenderPipelineHandle(
                    id: allocateId(),
                    label: label,
                    isValid: false,
                    layout: .empty,
                    hasDepthStencil: false,
                    depthClip: .clip
                ))
            }
            return .failure(MetalShaderError(msg, kind: error.kind))
        }
    }
}

// MARK: - Default Depth-Stencil Cache (`c9a418d3e`, `metal/device.rs`)

#if canImport(Metal)
/// Lazily caches a single default `MTLDepthStencilState` (compare `.always`, writes off,
/// stencil off) per `MTLDevice` so render passes never pass `nil` to `setDepthStencilState(_:)`
/// (`c9a418d3e`, `#2931`).
public final class MetalDefaultDepthStencilCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedDeviceId: ObjectIdentifier?
    private var cached: MTLDepthStencilState?

    public init() {}

    public func state(for device: MTLDevice) -> MTLDepthStencilState? {
        let devId = ObjectIdentifier(device)
        return lock.withLock {
            if cachedDeviceId == devId, let existing = cached { return existing }
            let desc = MTLDepthStencilDescriptor()
            let created = device.makeDepthStencilState(descriptor: desc)
            cachedDeviceId = devId
            cached = created
            return created
        }
    }
}
#endif

// MARK: - Compute & Render Pass State (`ed8e5d46b`, `c0111a857`, `c9a418d3e`)

/// Compute pass state tracking immediates bounds (4 KB) and skipping dispatches after a failed pipeline (`ed8e5d46b`).
public struct MetalComputePassState: Sendable {
    /// Maximum immediates buffer size (`MAX_IMMEDIATE_SIZE = 4 * 1024`, `ed8e5d46b`).
    public static let maxImmediateSize: Int = 4 * 1024

    public private(set) var currentPipeline: MetalComputePipelineHandle?
    public private(set) var immediates: [UInt8] = []
    public private(set) var immediatesDirty: Bool = false
    public private(set) var dispatchCount: Int = 0

    public init() {}

    public mutating func setPipeline(_ pipeline: MetalComputePipelineHandle) {
        if currentPipeline?.id == pipeline.id { return }
        guard pipeline.isValid else {
            currentPipeline = nil
            return
        }
        if currentPipeline?.layout != pipeline.layout {
            immediates = [UInt8](repeating: 0, count: Int(pipeline.layout.immediateSize))
            immediatesDirty = true
        }
        currentPipeline = pipeline
    }

    /// Writes immediate bytes; ignores writes past `maxImmediateSize` (4 KB) without trapping (`ed8e5d46b`).
    @discardableResult
    public mutating func setImmediates(offset: UInt32, data: [UInt8]) -> Bool {
        let at = Int(offset)
        let (end, ov) = at.addingReportingOverflow(data.count)
        guard !ov, end <= Self.maxImmediateSize else { return false }
        if immediates.count < end {
            immediates.append(contentsOf: repeatElement(0, count: end - immediates.count))
        }
        immediates.replaceSubrange(at..<end, with: data)
        immediatesDirty = true
        return true
    }

    /// Returns the bytes flushed to Metal, clamped to the bound pipeline layout's declared `immediateSize` (`ed8e5d46b`).
    public mutating func flushImmediates() -> [UInt8]? {
        guard let pipeline = currentPipeline else { return nil }
        let wasDirty = immediatesDirty
        immediatesDirty = false
        let limit = min(immediates.count, Int(pipeline.layout.immediateSize))
        guard wasDirty, limit > 0 else { return nil }
        return Array(immediates[0..<limit])
    }

    /// Dispatches workgroups only when a valid compute pipeline is currently bound (`ed8e5d46b`).
    @discardableResult
    public mutating func dispatchWorkgroups(x: UInt32, y: UInt32, z: UInt32) -> Bool {
        guard currentPipeline != nil, x > 0, y > 0, z > 0 else { return false }
        _ = flushImmediates()
        dispatchCount += 1
        return true
    }
}

/// Render pass state enforcing failed-pipeline unbinding, 4 KB immediates bounds, and cached
/// non-nil default depth-stencil resets (`ed8e5d46b`, `c0111a857`, `c9a418d3e`).
public struct MetalRenderPassState: Sendable {
    public static let maxImmediateSize: Int = 4 * 1024

    public enum DepthStencilAction: Sendable, Equatable {
        case none
        case bindPipelineState
        case bindCachedDefault
    }

    public private(set) var currentPipeline: MetalRenderPipelineHandle?
    public private(set) var immediates: [UInt8] = []
    public private(set) var immediatesDirty: Bool = false
    public private(set) var drawCount: Int = 0
    public private(set) var depthStencilDefaultResetCount: Int = 0
    public private(set) var depthClipResetCount: Int = 0

    public init() {}

    /// Sets `pipeline`, unbinding any previously bound valid pipeline if `pipeline` failed in an
    /// error scope (`c0111a857`) and returning whether the encoder should bind the pipeline's depth-stencil
    /// state, reset to the cached default `MTLDepthStencilState` (NEVER `nil`), or do nothing (`c9a418d3e`).
    @discardableResult
    public mutating func setPipeline(_ pipeline: MetalRenderPipelineHandle) -> DepthStencilAction {
        if currentPipeline?.id == pipeline.id { return .none }
        guard pipeline.isValid else {
            if let prev = currentPipeline {
                currentPipeline = nil
                var action: DepthStencilAction = .none
                if prev.hasDepthStencil {
                    depthStencilDefaultResetCount += 1
                    action = .bindCachedDefault
                }
                if prev.depthClip != .clip {
                    depthClipResetCount += 1
                }
                return action
            }
            return .none
        }

        let prev = currentPipeline
        if prev?.layout != pipeline.layout {
            immediates = [UInt8](repeating: 0, count: Int(pipeline.layout.immediateSize))
            immediatesDirty = true
        }
        let action: DepthStencilAction
        if pipeline.hasDepthStencil {
            action = .bindPipelineState
        } else if prev?.hasDepthStencil == true {
            depthStencilDefaultResetCount += 1
            action = .bindCachedDefault
        } else {
            action = .none
        }
        if (prev?.depthClip ?? .clip) != pipeline.depthClip && pipeline.depthClip == .clip {
            depthClipResetCount += 1
        }
        currentPipeline = pipeline
        return action
    }

    #if canImport(Metal)
    /// Applies `setPipeline(_:)` directly to an `MTLRenderCommandEncoder`, resetting depth-stencil
    /// state ONLY when needed using `defaultDepthStencilCache` (never `setDepthStencilState(nil)`) (`c9a418d3e`).
    @discardableResult
    public mutating func applyPipeline(
        _ pipeline: MetalRenderPipelineHandle,
        renderState: MTLRenderPipelineState?,
        depthStencilState: MTLDepthStencilState?,
        depthBias: (constant: Float, slopeScale: Float, clamp: Float) = (0, 0, 0),
        encoder: MTLRenderCommandEncoder,
        device: MTLDevice,
        defaultDepthStencilCache: MetalDefaultDepthStencilCache
    ) -> DepthStencilAction {
        let prevClip = currentPipeline?.depthClip ?? .clip
        let action = setPipeline(pipeline)
        switch action {
        case .bindCachedDefault:
            if let defaultState = defaultDepthStencilCache.state(for: device) {
                encoder.setDepthStencilState(defaultState)
            }
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        case .bindPipelineState:
            if let ds = depthStencilState {
                encoder.setDepthStencilState(ds)
                encoder.setDepthBias(depthBias.constant, slopeScale: depthBias.slopeScale, clamp: depthBias.clamp)
            }
        case .none:
            break
        }
        if !pipeline.isValid {
            if prevClip != .clip {
                encoder.setDepthClipMode(.clip)
            }
            return action
        }
        if let renderState {
            encoder.setRenderPipelineState(renderState)
        }
        if prevClip != pipeline.depthClip {
            encoder.setDepthClipMode(pipeline.depthClip == .clip ? .clip : .clamp)
        }
        return action
    }
    #endif

    /// Writes immediate bytes; ignores writes past `maxImmediateSize` (4 KB) (`ed8e5d46b`).
    @discardableResult
    public mutating func setImmediates(offset: UInt32, data: [UInt8]) -> Bool {
        let at = Int(offset)
        let (end, ov) = at.addingReportingOverflow(data.count)
        guard !ov, end <= Self.maxImmediateSize else { return false }
        if immediates.count < end {
            immediates.append(contentsOf: repeatElement(0, count: end - immediates.count))
        }
        immediates.replaceSubrange(at..<end, with: data)
        immediatesDirty = true
        return true
    }

    /// Returns the bytes flushed to Metal, clamped to the bound pipeline layout's declared `immediateSize` (`ed8e5d46b`).
    public mutating func flushImmediates() -> [UInt8]? {
        guard let pipeline = currentPipeline else { return nil }
        let wasDirty = immediatesDirty
        immediatesDirty = false
        let limit = min(immediates.count, Int(pipeline.layout.immediateSize))
        guard wasDirty, limit > 0 else { return nil }
        return Array(immediates[0..<limit])
    }

    /// Records a draw only when a valid render pipeline is currently bound (`c0111a857`).
    @discardableResult
    public mutating func draw(vertexCount: Int, instanceCount: Int = 1) -> Bool {
        guard currentPipeline != nil, vertexCount > 0, instanceCount > 0 else { return false }
        _ = flushImmediates()
        drawCount += 1
        return true
    }
}
