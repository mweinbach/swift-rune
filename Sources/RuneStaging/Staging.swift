import Foundation

/// Process-wide direct buffer write hook (matches `rune_staging::Direct`).
/// Returns `true` if the write was written directly in place, or `false` to fall back to staging.
public typealias StagingDirect = @Sendable (
    _ buffer: any StagingBufferHandle,
    _ offset: Int,
    _ data: UnsafeRawBufferPointer
) -> Bool

/// Process-wide direct full-width texture row write hook (matches `rune_staging::DirectTexture`).
/// Writes tightly packed full-width rows of `texture` starting at row `y` in place, or returns
/// `false` to have them staged.
public typealias StagingDirectTexture = @Sendable (
    _ texture: any StagingTextureHandle,
    _ y: Int,
    _ rows: UnsafeRawBufferPointer
) -> Bool

/// Process-wide direct texture sub-rectangle write hook (matches `rune_staging::DirectTextureRect`).
/// Writes a tightly packed `width × height` rectangle of texels into `texture` at `(x, y)` in
/// place, or returns `false` to have it staged.
public typealias StagingDirectTextureRect = @Sendable (
    _ texture: any StagingTextureHandle,
    _ x: Int,
    _ y: Int,
    _ width: Int,
    _ height: Int,
    _ data: UnsafeRawBufferPointer
) -> Bool

/// Upload telemetry counters (matches `rune_staging::Stats`).
public struct StagingStats: Sendable, Equatable, Hashable {
    /// Chunks created (each one buffer allocation).
    public var chunks: UInt64 = 0
    /// Writes staged (including direct writes).
    public var writes: UInt64 = 0
    /// Bytes staged or written directly, including row-alignment padding.
    public var bytes: UInt64 = 0
    /// Pending write batches encoded via `flush` or `record`.
    public var flushes: UInt64 = 0
    /// Pending write batches submitted on their own queue encoder.
    public var submits: UInt64 = 0
    /// Writes handled in place by a `Direct` / `DirectTexture` / `DirectTextureRect` writer
    /// (also counted in `writes` and `bytes`).
    public var direct: UInt64 = 0

    public init(
        chunks: UInt64 = 0,
        writes: UInt64 = 0,
        bytes: UInt64 = 0,
        flushes: UInt64 = 0,
        submits: UInt64 = 0,
        direct: UInt64 = 0
    ) {
        self.chunks = chunks
        self.writes = writes
        self.bytes = bytes
        self.flushes = flushes
        self.submits = submits
        self.direct = direct
    }
}

/// Destination GPU/mock buffer handle for `Staging`.
public protocol StagingBufferHandle: AnyObject, Sendable {
    var length: Int { get }
}

/// Destination GPU/mock texture handle for `Staging`.
public protocol StagingTextureHandle: AnyObject, Sendable {
    var width: Int { get }
    var height: Int { get }
    var bytesPerPixel: Int { get }
    /// Whether the texture format has a single copyable block size (`false` for combined depth-stencil).
    var hasSingleBlockCopySize: Bool { get }
    /// Identity key used to detect pending staged writes targeting the same underlying texture.
    var stagingIdentityKey: ObjectIdentifier { get }
}

public extension StagingTextureHandle {
    var hasSingleBlockCopySize: Bool { bytesPerPixel > 0 }
    var stagingIdentityKey: ObjectIdentifier { ObjectIdentifier(self) }
}

/// CPU-mappable staging buffer chunk owned by `Staging`.
public protocol StagingChunkBuffer: StagingBufferHandle {
    /// Exposes the mapped writable span for the whole chunk.
    /// Returns `false` if mapping failed (e.g., lost device).
    func withMappedBytes(_ body: (UnsafeMutableRawBufferPointer) -> Void) -> Bool
    /// Unmaps the chunk ahead of GPU command buffer submission.
    func unmap()
    /// Schedules the chunk to be re-mapped for CPU writes once `encoder` finishes executing on the GPU.
    /// Passes `true` when GPU execution succeeded and the chunk is mapped again, or `false` if dropped/lost.
    func remapOnComplete(in encoder: any StagingCommandEncoder, completion: @escaping @Sendable (Bool) -> Void)
}

/// Command encoder recording copy commands from staged chunks to destination buffers/textures.
public protocol StagingCommandEncoder: AnyObject, Sendable {
    func copyBuffer(
        from src: any StagingChunkBuffer,
        sourceOffset: Int,
        to dst: any StagingBufferHandle,
        destinationOffset: Int,
        size: Int
    )
    func copyBufferToTexture(
        from src: any StagingChunkBuffer,
        sourceOffset: Int,
        bytesPerRow: Int,
        to dst: any StagingTextureHandle,
        y: Int,
        rows: Int
    )
    func copyBufferToTexture(
        from src: any StagingChunkBuffer,
        sourceOffset: Int,
        bytesPerRow: Int,
        to dst: any StagingTextureHandle,
        x: Int,
        y: Int,
        width: Int,
        height: Int
    )
    /// Runs `completion(true)` once the encoder's submitted GPU work finishes, or `completion(false)`
    /// if the encoder is dropped unsubmitted or execution fails. Used for zero-buffer lost tracking
    /// of one-shot oversized chunks.
    func onSubmittedWorkDone(_ completion: @escaping @Sendable (Bool) -> Void)
}

public extension StagingCommandEncoder {
    func copyBufferToTexture(
        from src: any StagingChunkBuffer,
        sourceOffset: Int,
        bytesPerRow: Int,
        to dst: any StagingTextureHandle,
        x: Int,
        y: Int,
        width: Int,
        height: Int
    ) {
        if x == 0 && width == dst.width {
            copyBufferToTexture(
                from: src,
                sourceOffset: sourceOffset,
                bytesPerRow: bytesPerRow,
                to: dst,
                y: y,
                rows: height
            )
        }
    }

    func onSubmittedWorkDone(_ completion: @escaping @Sendable (Bool) -> Void) {
        completion(true)
    }
}

/// Backend abstraction allowing `Staging` to drive Metal on Apple platforms and an in-memory backend in portable tests.
public protocol StagingBackend: Sendable {
    var isQueuePassthrough: Bool { get }
    var rowAlignment: Int { get }
    var copyBufferAlignment: Int { get }
    var mapAlignment: Int { get }

    func createStagingChunk(size: Int) -> any StagingChunkBuffer
    func createOversizedStagingChunk(size: Int) -> any StagingChunkBuffer
    func createCommandEncoder() -> any StagingCommandEncoder
    func submit(_ encoder: any StagingCommandEncoder)
    func writeQueueBuffer(_ buffer: any StagingBufferHandle, offset: Int, data: UnsafeRawBufferPointer)
    func writeQueueTextureRows(
        _ texture: any StagingTextureHandle,
        y: Int,
        bytesPerRow: Int,
        rows: Int,
        data: UnsafeRawBufferPointer
    )
    func writeQueueTextureRect(
        _ texture: any StagingTextureHandle,
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        data: UnsafeRawBufferPointer
    )
}

public extension StagingBackend {
    var isQueuePassthrough: Bool { false }
    var rowAlignment: Int { Staging.rowAlign }
    var copyBufferAlignment: Int { Staging.copyBufferAlignment }
    var mapAlignment: Int { Staging.mapAlignment }

    func createOversizedStagingChunk(size: Int) -> any StagingChunkBuffer {
        createStagingChunk(size: size)
    }

    func writeQueueTextureRect(
        _ texture: any StagingTextureHandle,
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        data: UnsafeRawBufferPointer
    ) {
        if x == 0 && width == texture.width {
            writeQueueTextureRows(texture, y: y, bytesPerRow: bytesPerRow, rows: height, data: data)
        }
    }
}

private final class OnceRegistry<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var registered: T?

    func setIfUnset(_ value: T) {
        lock.lock()
        defer { lock.unlock() }
        if registered == nil {
            registered = value
        }
    }

    func get() -> T? {
        lock.lock()
        defer { lock.unlock() }
        return registered
    }
}

private let globalDirectRegistry = OnceRegistry<StagingDirect>()
private let globalDirectTextureRegistry = OnceRegistry<StagingDirectTexture>()
private let globalDirectTextureRectRegistry = OnceRegistry<StagingDirectTextureRect>()

@inline(__always)
private func alignUp(_ value: Int, to alignment: Int) -> Int {
    guard alignment > 1 else { return value }
    let rem = value % alignment
    return rem == 0 ? value : value + (alignment - rem)
}

@inline(__always)
private func nextPowerOfTwo(_ value: Int) -> Int {
    if value <= 1 { return 1 }
    let maxPow2 = 1 << (Int.bitWidth - 2)
    if value > maxPow2 {
        return value
    }
    var v = UInt(value - 1)
    v |= v >> 1
    v |= v >> 2
    v |= v >> 4
    v |= v >> 8
    v |= v >> 16
    if MemoryLayout<UInt>.size == 8 {
        v |= v >> 32
    }
    return Int(v + 1)
}

private final class ChunkState: @unchecked Sendable {
    let buffer: any StagingChunkBuffer
    var used: Int = 0
    var mapped: Bool = true
    /// False for one-shot oversized chunks, which unmap and drop on encode without remapping.
    var recyclable: Bool

    init(buffer: any StagingChunkBuffer, recyclable: Bool = true) {
        self.buffer = buffer
        self.recyclable = recyclable
    }
}

private enum CopyDestination: @unchecked Sendable {
    case buffer(any StagingBufferHandle, Int)
    case textureRect(any StagingTextureHandle, x: Int, y: Int, width: Int, height: Int, bytesPerRow: Int)
}

private struct PendingWrite: @unchecked Sendable {
    let src: any StagingChunkBuffer
    let offset: Int
    let size: Int
    let destination: CopyDestination
}

/// Hands a chunk back when GPU execution completes; if dropped without succeeding (unsubmitted encoder or lost device),
/// increments `lostCounter`. Also decrements `oversizedInFlight` once done (after recycling).
private final class ChunkReturnGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var chunk: ChunkState?
    private let recycle: @Sendable (ChunkState) -> Void
    private let onLost: @Sendable () -> Void
    private var onFinish: (@Sendable () -> Void)?

    init(
        chunk: ChunkState,
        recycle: @escaping @Sendable (ChunkState) -> Void,
        onLost: @escaping @Sendable () -> Void,
        onFinish: (@Sendable () -> Void)? = nil
    ) {
        self.chunk = chunk
        self.recycle = recycle
        self.onLost = onLost
        self.onFinish = onFinish
    }

    func complete(succeeded: Bool) {
        lock.lock()
        let taken = chunk
        chunk = nil
        let finish = onFinish
        onFinish = nil
        lock.unlock()
        guard let taken else {
            finish?()
            return
        }
        if succeeded {
            recycle(taken)
        } else {
            onLost()
        }
        finish?()
    }

    deinit {
        lock.lock()
        let unreturned = chunk != nil
        chunk = nil
        let finish = onFinish
        onFinish = nil
        lock.unlock()
        if unreturned {
            onLost()
        }
        finish?()
    }
}

/// Zero-buffer lost-chunk guard attached to `encoder.onSubmittedWorkDone` for one-shot oversized
/// chunks, preserving `Staging.lost` without retaining or remapping the buffer.
private final class LostChunkGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let onLost: @Sendable () -> Void

    init(onLost: @escaping @Sendable () -> Void) {
        self.onLost = onLost
    }

    func complete(succeeded: Bool) {
        lock.lock()
        let alreadyCompleted = completed
        completed = true
        lock.unlock()
        guard !alreadyCompleted else { return }
        if !succeeded {
            onLost()
        }
    }

    deinit {
        lock.lock()
        let uncompleted = !completed
        completed = true
        lock.unlock()
        if uncompleted {
            onLost()
        }
    }
}

/// Per-frame GPU upload staging pool matching `crates/rune-staging`.
public final class Staging: @unchecked Sendable {
    /// Size of a standard pooled staging chunk (`128 KiB`).
    public static let chunkSize: Int = 128 * 1024
    /// Maximum returned normal chunks kept in the free pool.
    public static let keepChunks: Int = 8
    /// Maximum aggregate bytes kept in the normal free pool (`4 MiB`).
    public static let keepBytes: Int = 4 << 20
    /// Maximum individual normal chunk size eligible for retention (`4 MiB`, matching `keepBytes`).
    public static let keepChunkMax: Int = keepBytes
    /// Allocation granularity for oversized (`> keepChunkMax`) chunks (`64 KiB`).
    public static let oversizedAlign: Int = OversizedStaging.align
    /// Maximum returned oversized chunks kept in the oversized pool (`2`).
    public static let oversizedKeepChunks: Int = OversizedStaging.keepChunks
    /// Maximum aggregate bytes kept in the oversized pool (`32 MiB`).
    public static let oversizedKeepBytes: Int = OversizedStaging.keepBytes
    /// Consecutive flushes without an oversized write before evicting the oversized pool (`60`).
    public static let oversizedIdleFlushes: UInt32 = OversizedStaging.idleFlushes
    /// Pending staged bytes threshold above which `write*` auto-submits (`16 MiB`).
    public static let maxPending: Int = 16 << 20
    /// Alignment for texture row copies (`256` bytes).
    public static let rowAlign: Int = 256
    /// Alignment for buffer copy sizes/offsets (`4` bytes).
    public static let copyBufferAlignment: Int = 4
    /// Alignment for mapped buffer writes (`8` bytes).
    public static let mapAlignment: Int = 8

    /// Registers the process's `Direct` buffer writer. The first registration wins.
    public static func setDirect(_ direct: @escaping StagingDirect) {
        globalDirectRegistry.setIfUnset(direct)
    }

    /// Registers the process's `DirectTexture` full-width row writer. The first registration wins.
    public static func setDirectTexture(_ direct: @escaping StagingDirectTexture) {
        globalDirectTextureRegistry.setIfUnset(direct)
    }

    /// Registers the process's `DirectTextureRect` sub-rectangle writer. The first registration wins.
    public static func setDirectTextureRect(_ direct: @escaping StagingDirectTextureRect) {
        globalDirectTextureRectRegistry.setIfUnset(direct)
    }

    private let backend: any StagingBackend
    private let customDirect: StagingDirect?
    private let customDirectTexture: StagingDirectTexture?
    private let customDirectTextureRect: StagingDirectTextureRect?

    private let lock = NSLock()
    private let stateLock = NSLock()
    private let returnLock = NSLock()
    private var active: [ChunkState] = []
    private var free: [ChunkState] = []
    private var oversizedFree: [ChunkState] = []
    private var oversizedState: OversizedStaging.State = .cold
    private var returned: [ChunkState] = []
    private var pending: [PendingWrite] = []
    private var pendingBytes: Int = 0
    private var _stats = StagingStats()
    private var _busy: Bool = false
    private var _lost: UInt64 = 0
    private var _oversizedActive: Bool = false
    private var _oversizedInFlight: Int = 0

    public init(
        backend: any StagingBackend,
        direct: StagingDirect? = nil,
        directTexture: StagingDirectTexture? = nil,
        directTextureRect: StagingDirectTextureRect? = nil
    ) {
        self.backend = backend
        self.customDirect = direct
        self.customDirectTexture = directTexture
        self.customDirectTextureRect = directTextureRect
    }

    /// Whether writes are pending or active chunks are still mapped since the last `flush` or `submit`.
    public var busy: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _busy
    }

    /// Whether staged writes are waiting for `flush` or `submit`.
    public var isPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !pending.isEmpty
    }

    /// Whether any recyclable oversized (`> 4 MiB`) staging chunks are currently in flight on the
    /// GPU awaiting return.
    public var hasOversizedInFlight: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _oversizedInFlight > 0
    }

    /// Chunks whose writes may never have landed because their encoder was dropped unsubmitted or device was lost.
    public var lost: UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _lost
    }

    /// Snapshot of staging statistics.
    public var stats: StagingStats {
        lock.lock()
        defer { lock.unlock() }
        return _stats
    }

    /// Stages a write of `data` to `buffer` at `offset` (or handles it in place via `Direct`).
    public func writeBuffer(_ buffer: any StagingBufferHandle, offset: Int, data: UnsafeRawBufferPointer) {
        guard !data.isEmpty else { return }
        if let direct = customDirect ?? globalDirectRegistry.get(), direct(buffer, offset, data) {
            lock.lock()
            _stats.direct += 1
            _stats.writes += 1
            _stats.bytes += UInt64(data.count)
            lock.unlock()
            return
        }
        lock.lock()
        defer { lock.unlock() }
        if backend.isQueuePassthrough {
            backend.writeQueueBuffer(buffer, offset: offset, data: data)
            return
        }
        let size = data.count
        let (src, at) = stageLocked(size: size, align: backend.mapAlignment) { dstSpan in
            guard let srcBase = data.baseAddress, let dstBase = dstSpan.baseAddress else { return }
            dstBase.copyMemory(from: srcBase, byteCount: size)
        }
        pending.append(PendingWrite(src: src, offset: at, size: size, destination: .buffer(buffer, offset)))
    }

    public func writeBuffer(_ buffer: any StagingBufferHandle, offset: Int, data: [UInt8]) {
        data.withUnsafeBytes { raw in
            writeBuffer(buffer, offset: offset, data: raw)
        }
    }

    public func writeBuffer(_ buffer: any StagingBufferHandle, offset: Int, data: Data) {
        data.withUnsafeBytes { raw in
            writeBuffer(buffer, offset: offset, data: raw)
        }
    }

    /// Stages a write of tightly packed full-width texture rows starting at row `y`.
    /// A format without a single block size (combined depth-stencil), or rows past mip 0, writes nothing.
    public func writeTextureRows(_ texture: any StagingTextureHandle, y: Int, rows: UnsafeRawBufferPointer) {
        guard texture.hasSingleBlockCopySize else { return }
        let bpp = texture.bytesPerPixel
        guard bpp > 0, texture.width > 0 else { return }
        let (rowBytes, rowOverflow) = texture.width.multipliedReportingOverflow(by: bpp)
        guard !rowOverflow, rowBytes > 0 else { return }
        let count = rows.count / rowBytes
        guard count > 0 else { return }
        let byteLen = rowBytes * count
        let trimmed = UnsafeRawBufferPointer(start: rows.baseAddress, count: byteLen)
        writeTextureRect(texture, x: 0, y: y, width: texture.width, height: count, data: trimmed)
    }

    public func writeTextureRows(_ texture: any StagingTextureHandle, y: Int, rows: [UInt8]) {
        rows.withUnsafeBytes { raw in
            writeTextureRows(texture, y: y, rows: raw)
        }
    }

    public func writeTextureRows(_ texture: any StagingTextureHandle, y: Int, rows: Data) {
        rows.withUnsafeBytes { raw in
            writeTextureRows(texture, y: y, rows: raw)
        }
    }

    /// Stages a write of a tightly packed `width × height` rectangle into `texture` at `(x, y)`.
    /// A rectangle past the texture's mip 0, or a format without a single block size (combined
    /// depth-stencil), writes nothing.
    public func writeTextureRect(
        _ texture: any StagingTextureHandle,
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        data: UnsafeRawBufferPointer
    ) {
        guard width > 0, height > 0, x >= 0, y >= 0 else { return }
        guard texture.hasSingleBlockCopySize else { return }
        let bpp = texture.bytesPerPixel
        guard bpp > 0 else { return }
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: bpp)
        guard !rowOverflow, rowBytes > 0 else { return }
        let (endX, xOverflow) = x.addingReportingOverflow(width)
        let (endY, yOverflow) = y.addingReportingOverflow(height)
        guard !xOverflow, endX <= texture.width, !yOverflow, endY <= texture.height else {
            return
        }
        let (byteLen, lenOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard !lenOverflow, data.count >= byteLen else { return }
        let trimmed = UnsafeRawBufferPointer(start: data.baseAddress, count: byteLen)
        let fullWidth = (x == 0 && width == texture.width)

        let directRect = customDirectTextureRect ?? globalDirectTextureRectRegistry.get()
        let directRows = customDirectTexture ?? globalDirectTextureRegistry.get()
        if directRect != nil || (fullWidth && directRows != nil) {
            let hasPending: Bool
            if busy {
                lock.lock()
                hasPending = hasPendingTextureLocked(texture)
                lock.unlock()
            } else {
                hasPending = false
            }
            if !hasPending {
                let wrote: Bool
                if let directRect {
                    wrote = directRect(texture, x, y, width, height, trimmed)
                } else if fullWidth, let directRows {
                    wrote = directRows(texture, y, trimmed)
                } else {
                    wrote = false
                }
                if wrote {
                    lock.lock()
                    _stats.direct += 1
                    _stats.writes += 1
                    _stats.bytes += UInt64(byteLen)
                    lock.unlock()
                    return
                }
            }
        }

        lock.lock()
        defer { lock.unlock() }
        if backend.isQueuePassthrough {
            backend.writeQueueTextureRect(
                texture,
                x: x,
                y: y,
                width: width,
                height: height,
                bytesPerRow: rowBytes,
                data: trimmed
            )
            return
        }
        let rowAlign = backend.rowAlignment
        let padded = alignUp(rowBytes, to: rowAlign)
        let size = padded * height
        let (src, at) = stageLocked(size: size, align: rowAlign) { dstSpan in
            guard let srcBase = trimmed.baseAddress, let dstBase = dstSpan.baseAddress else { return }
            if padded == rowBytes {
                dstBase.copyMemory(from: srcBase, byteCount: byteLen)
            } else {
                for r in 0..<height {
                    let dstPtr = dstBase.advanced(by: r * padded)
                    let srcPtr = srcBase.advanced(by: r * rowBytes)
                    dstPtr.copyMemory(from: srcPtr, byteCount: rowBytes)
                }
            }
        }
        pending.append(PendingWrite(
            src: src,
            offset: at,
            size: size,
            destination: .textureRect(
                texture,
                x: x,
                y: y,
                width: width,
                height: height,
                bytesPerRow: padded
            )
        ))
    }

    public func writeTextureRect(
        _ texture: any StagingTextureHandle,
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        data: [UInt8]
    ) {
        data.withUnsafeBytes { raw in
            writeTextureRect(texture, x: x, y: y, width: width, height: height, data: raw)
        }
    }

    public func writeTextureRect(
        _ texture: any StagingTextureHandle,
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        data: Data
    ) {
        data.withUnsafeBytes { raw in
            writeTextureRect(texture, x: x, y: y, width: width, height: height, data: raw)
        }
    }

    /// Records pending writes into `encoder` and releases/unmaps active chunks for GPU execution.
    public func flush(into encoder: any StagingCommandEncoder) {
        let isBusy = busy
        if !isBusy && !isOversizedActive { return }
        lock.lock()
        defer { lock.unlock() }
        if pending.isEmpty && active.isEmpty {
            _ = stepOversizedLocked(.flush(hadOversized: false))
            return
        }
        encodeLocked(into: encoder)
        _stats.flushes += 1
    }

    /// Records pending copies into `encoder` while leaving active chunks mapped so subsequent writes share them.
    public func record(into encoder: any StagingCommandEncoder) {
        guard busy else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !pending.isEmpty else { return }
        copyLocked(into: encoder)
        _stats.flushes += 1
    }

    /// Submits pending writes immediately on a dedicated command encoder.
    public func submit() {
        guard busy else { return }
        lock.lock()
        defer { lock.unlock() }
        submitLocked()
    }

    /// Frees all chunks kept for reuse (both normal and oversized, including chunks returned by the GPU).
    /// Chunks holding pending writes stay.
    public func trim() {
        lock.lock()
        _ = stepOversizedLocked(.trim)
        returnLock.lock()
        returned.removeAll()
        returnLock.unlock()
        free.removeAll()
        oversizedFree.removeAll()
        lock.unlock()
    }

    /// Frees only retained oversized (`> 4 MiB`) chunks and resets the oversized pool, keeping
    /// normal `<= 4 MiB` chunks intact for the next frame.
    public func trimOversized() {
        lock.lock()
        _ = stepOversizedLocked(.trim)
        oversizedFree.removeAll()
        // Drain returned chunks: normal <= 4 MiB chunks move into `free`; oversized chunks are
        // dropped because the pool is now `.cold`.
        receiveLocked()
        lock.unlock()
    }

    // MARK: - Internal Test Inspection Helpers

    internal func debugActiveChunks() -> [(length: Int, recyclable: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return active.map { ($0.buffer.length, $0.recyclable) }
    }

    internal func debugKeptNormalBytes() -> Int {
        lock.lock()
        defer { lock.unlock() }
        receiveLocked()
        return free.reduce(0) { $0 + $1.buffer.length }
    }

    internal func debugKeptOversized() -> (count: Int, bytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        receiveLocked()
        return (oversizedFree.count, oversizedBytesLocked())
    }

    // MARK: - Internal Locked Operations

    private var isOversizedActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _oversizedActive
    }

    private func setBusy(_ flag: Bool) {
        stateLock.lock()
        _busy = flag
        stateLock.unlock()
    }

    private func setOversizedActive(_ flag: Bool) {
        stateLock.lock()
        _oversizedActive = flag
        stateLock.unlock()
    }

    private func incrementOversizedInFlight() {
        stateLock.lock()
        _oversizedInFlight += 1
        stateLock.unlock()
    }

    private func decrementOversizedInFlight() {
        stateLock.lock()
        _oversizedInFlight = max(0, _oversizedInFlight - 1)
        stateLock.unlock()
    }

    private func incrementLost() {
        stateLock.lock()
        _lost += 1
        stateLock.unlock()
    }

    private func hasPendingTextureLocked(_ texture: any StagingTextureHandle) -> Bool {
        let key = texture.stagingIdentityKey
        return pending.contains { write in
            if case .textureRect(let pendingTex, _, _, _, _, _) = write.destination {
                return pendingTex.stagingIdentityKey == key
            }
            return false
        }
    }

    private func oversizedBytesLocked() -> Int {
        oversizedFree.reduce(0) { $0 + $1.buffer.length }
    }

    @discardableResult
    private func stepOversizedLocked(_ event: OversizedStaging.Event) -> OversizedStaging.Effect? {
        let effect = OversizedStaging.step(&oversizedState, event: event)
        setOversizedActive(oversizedState.isActive)
        if case .evict = effect {
            oversizedFree.removeAll()
        }
        return effect
    }

    private func stageLocked(
        size rawSize: Int,
        align: Int,
        fill: (UnsafeMutableRawBufferPointer) -> Void
    ) -> (any StagingChunkBuffer, Int) {
        let size = alignUp(rawSize, to: backend.copyBufferAlignment)
        if pendingBytes + size > Self.maxPending {
            submitLocked()
        }
        let isOversized = size > Self.keepChunkMax
        let recyclable: Bool
        if isOversized {
            let poolable = OversizedStaging.allocSize(size) <= OversizedStaging.keepBytes
            if case .chunk(.recycle) = stepOversizedLocked(.oversizedWrite(poolable: poolable)) {
                recyclable = true
            } else {
                recyclable = false
            }
        } else {
            recyclable = true
        }

        let index: Int
        if let existing = active.firstIndex(where: { chunk in
            (chunk.buffer.length > Self.keepChunkMax) == isOversized
                && alignUp(chunk.used, to: align) + size <= chunk.buffer.length
        }) {
            index = existing
        } else {
            receiveLocked()
            let chunk: ChunkState
            if isOversized {
                var bestIdx: Int?
                if recyclable {
                    var bestSize = Int.max
                    for (i, candidate) in oversizedFree.enumerated() {
                        let len = candidate.buffer.length
                        if OversizedStaging.fitsReusable(chunkSize: len, writeSize: size), len < bestSize {
                            bestSize = len
                            bestIdx = i
                        }
                    }
                }
                if let reusedIdx = bestIdx {
                    let reused = oversizedFree.remove(at: reusedIdx)
                    reused.recyclable = true
                    chunk = reused
                } else {
                    _stats.chunks += 1
                    let cap = OversizedStaging.allocSize(size)
                    let buf = backend.createOversizedStagingChunk(size: cap)
                    chunk = ChunkState(buffer: buf, recyclable: recyclable)
                }
            } else {
                var bestIdx: Int?
                var bestSize = Int.max
                for (i, candidate) in free.enumerated() {
                    let len = candidate.buffer.length
                    if len >= size, len < bestSize {
                        bestSize = len
                        bestIdx = i
                    }
                }
                if let freeIdx = bestIdx {
                    chunk = free.swapRemove(freeIdx)
                } else {
                    _stats.chunks += 1
                    let cap = max(Self.chunkSize, nextPowerOfTwo(size))
                    let buf = backend.createStagingChunk(size: cap)
                    chunk = ChunkState(buffer: buf, recyclable: true)
                }
            }
            active.append(chunk)
            index = active.count - 1
        }

        let chunk = active[index]
        let at = alignUp(chunk.used, to: align)
        chunk.used = at + size
        let mappedOk = chunk.buffer.withMappedBytes { fullSpan in
            guard let base = fullSpan.baseAddress, at + size <= fullSpan.count else { return }
            let slice = UnsafeMutableRawBufferPointer(start: base.advanced(by: at), count: size)
            fill(slice)
        }
        guard mappedOk else {
            return (chunk.buffer, at)
        }
        pendingBytes += size
        _stats.writes += 1
        _stats.bytes += UInt64(size)
        setBusy(true)
        return (chunk.buffer, at)
    }

    private func receiveLocked() {
        returnLock.lock()
        guard !returned.isEmpty else {
            returnLock.unlock()
            return
        }
        let items = returned
        returned.removeAll(keepingCapacity: true)
        returnLock.unlock()
        for chunk in items {
            chunk.used = 0
            let size = chunk.buffer.length
            if size <= Self.keepChunkMax {
                let kept = free.reduce(0) { $0 + $1.buffer.length }
                if free.count < Self.keepChunks && kept + size <= Self.keepBytes {
                    free.append(chunk)
                }
            } else if size <= OversizedStaging.keepBytes && oversizedState.acceptsReturns {
                while oversizedFree.count >= OversizedStaging.keepChunks
                    || oversizedBytesLocked() + size > OversizedStaging.keepBytes {
                    guard !oversizedFree.isEmpty else { break }
                    oversizedFree.removeFirst()
                }
                oversizedFree.append(chunk)
            }
        }
    }

    private func encodeLocked(into encoder: any StagingCommandEncoder) {
        copyLocked(into: encoder)
        let drained = active
        active.removeAll(keepingCapacity: true)
        var hadOversized = false
        for chunk in drained {
            let isOversized = chunk.buffer.length > Self.keepChunkMax
            if isOversized {
                hadOversized = true
            }
            chunk.mapped = false
            chunk.buffer.unmap()
            if !chunk.recyclable {
                let lostGuard = LostChunkGuard { [weak self] in
                    self?.incrementLost()
                }
                encoder.onSubmittedWorkDone { succeeded in
                    lostGuard.complete(succeeded: succeeded)
                }
                continue
            }
            let onFinish: (@Sendable () -> Void)?
            if isOversized {
                incrementOversizedInFlight()
                onFinish = { [weak self] in
                    self?.decrementOversizedInFlight()
                }
            } else {
                onFinish = nil
            }
            let buffer = chunk.buffer
            let returnGuard = ChunkReturnGuard(
                chunk: chunk,
                recycle: { [weak self] returnedChunk in
                    guard let self else { return }
                    self.returnLock.lock()
                    returnedChunk.mapped = true
                    self.returned.append(returnedChunk)
                    self.returnLock.unlock()
                },
                onLost: { [weak self] in
                    self?.incrementLost()
                },
                onFinish: onFinish
            )
            buffer.remapOnComplete(in: encoder) { succeeded in
                returnGuard.complete(succeeded: succeeded)
            }
        }
        setBusy(false)
        _ = stepOversizedLocked(.flush(hadOversized: hadOversized))
    }

    private func copyLocked(into encoder: any StagingCommandEncoder) {
        for p in pending {
            switch p.destination {
            case .buffer(let dst, let dstOffset):
                encoder.copyBuffer(
                    from: p.src,
                    sourceOffset: p.offset,
                    to: dst,
                    destinationOffset: dstOffset,
                    size: p.size
                )
            case .textureRect(let tex, let x, let y, let width, let height, let bytesPerRow):
                encoder.copyBufferToTexture(
                    from: p.src,
                    sourceOffset: p.offset,
                    bytesPerRow: bytesPerRow,
                    to: tex,
                    x: x,
                    y: y,
                    width: width,
                    height: height
                )
            }
        }
        pending.removeAll(keepingCapacity: true)
        pendingBytes = 0
    }

    private func submitLocked() {
        guard !pending.isEmpty else { return }
        let encoder = backend.createCommandEncoder()
        encodeLocked(into: encoder)
        backend.submit(encoder)
        _stats.submits += 1
    }
}

private extension Array {
    mutating func swapRemove(_ index: Int) -> Element {
        if index != count - 1 {
            swapAt(index, count - 1)
        }
        return removeLast()
    }
}

// MARK: - Portable In-Memory Backend (Cross-Platform & Tests)

/// In-memory buffer handle used by `InMemoryStagingBackend`.
public final class InMemoryStagingBuffer: StagingBufferHandle, @unchecked Sendable {
    private let lock = NSLock()
    public var bytes: [UInt8]
    public var length: Int { bytes.count }

    public init(size: Int) {
        self.bytes = [UInt8](repeating: 0, count: max(0, size))
    }

    public func write(offset: Int, from src: UnsafeRawBufferPointer) {
        lock.lock()
        defer { lock.unlock() }
        guard offset >= 0, offset + src.count <= bytes.count, let base = src.baseAddress else { return }
        bytes.withUnsafeMutableBytes { dst in
            dst.baseAddress?.advanced(by: offset).copyMemory(from: base, byteCount: src.count)
        }
    }

    public func readBytes() -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        return bytes
    }
}

/// In-memory texture handle used by `InMemoryStagingBackend`.
public final class InMemoryStagingTexture: StagingTextureHandle, @unchecked Sendable {
    private let lock = NSLock()
    public let width: Int
    public let height: Int
    public let bytesPerPixel: Int
    public var bytes: [UInt8]

    public init(width: Int, height: Int, bytesPerPixel: Int = 4) {
        self.width = width
        self.height = height
        self.bytesPerPixel = bytesPerPixel
        self.bytes = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
    }

    public func writeRows(
        from src: UnsafeRawBufferPointer,
        sourceOffset: Int,
        bytesPerRow: Int,
        y: Int,
        rows: Int
    ) {
        writeRect(
            from: src,
            sourceOffset: sourceOffset,
            bytesPerRow: bytesPerRow,
            x: 0,
            y: y,
            width: width,
            height: rows
        )
    }

    public func writeRect(
        from src: UnsafeRawBufferPointer,
        sourceOffset: Int,
        bytesPerRow: Int,
        x: Int,
        y: Int,
        width rectWidth: Int,
        height rectHeight: Int
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard rectWidth > 0, rectHeight > 0, x >= 0, x + rectWidth <= width else { return }
        let texRowBytes = width * bytesPerPixel
        let copyRowBytes = rectWidth * bytesPerPixel
        guard let base = src.baseAddress else { return }
        bytes.withUnsafeMutableBytes { dst in
            guard let dstBase = dst.baseAddress else { return }
            for r in 0..<rectHeight {
                let dstRow = y + r
                guard dstRow >= 0, dstRow < height else { continue }
                let sOff = sourceOffset + r * bytesPerRow
                let dOff = dstRow * texRowBytes + x * bytesPerPixel
                guard sOff >= 0, sOff + copyRowBytes <= src.count,
                      dOff >= 0, dOff + copyRowBytes <= dst.count else { continue }
                dstBase.advanced(by: dOff).copyMemory(from: base.advanced(by: sOff), byteCount: copyRowBytes)
            }
        }
    }

    public func readBytes() -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        return bytes
    }
}

/// In-memory mapped staging chunk used by `InMemoryStagingBackend`.
public final class InMemoryStagingChunk: StagingChunkBuffer, @unchecked Sendable {
    private let lock = NSLock()
    public var storage: [UInt8]
    public var length: Int { storage.count }
    public private(set) var isMapped: Bool = true
    public var failNextMap: Bool = false

    public init(size: Int) {
        self.storage = [UInt8](repeating: 0, count: size)
    }

    public func withMappedBytes(_ body: (UnsafeMutableRawBufferPointer) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isMapped, !failNextMap else { return false }
        storage.withUnsafeMutableBytes(body)
        return true
    }

    public func unmap() {
        lock.lock()
        isMapped = false
        lock.unlock()
    }

    public func remapOnComplete(in encoder: any StagingCommandEncoder, completion: @escaping @Sendable (Bool) -> Void) {
        guard let memEnc = encoder as? InMemoryStagingEncoder else {
            completion(false)
            return
        }
        memEnc.addCompletion { [weak self] ok in
            guard let self else {
                completion(false)
                return
            }
            self.lock.lock()
            let canMap = ok && !self.failNextMap
            if canMap {
                self.isMapped = true
            }
            self.lock.unlock()
            completion(canMap)
        }
    }

    func snapshotBytes() -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// In-memory encoder that executes recorded copies upon `submit(_:)` and fires `false` if dropped unsubmitted.
public final class InMemoryStagingEncoder: StagingCommandEncoder, @unchecked Sendable {
    private let lock = NSLock()
    private var ops: [@Sendable () -> Void] = []
    private var completions: [@Sendable (Bool) -> Void] = []
    private var committed: Bool = false

    public init() {}

    public func copyBuffer(
        from src: any StagingChunkBuffer,
        sourceOffset: Int,
        to dst: any StagingBufferHandle,
        destinationOffset: Int,
        size: Int
    ) {
        guard let srcChunk = src as? InMemoryStagingChunk, let dstBuf = dst as? InMemoryStagingBuffer else { return }
        lock.lock()
        ops.append {
            let bytes = srcChunk.snapshotBytes()
            bytes.withUnsafeBytes { raw in
                guard sourceOffset + size <= raw.count, let base = raw.baseAddress else { return }
                let slice = UnsafeRawBufferPointer(start: base.advanced(by: sourceOffset), count: size)
                dstBuf.write(offset: destinationOffset, from: slice)
            }
        }
        lock.unlock()
    }

    public func copyBufferToTexture(
        from src: any StagingChunkBuffer,
        sourceOffset: Int,
        bytesPerRow: Int,
        to dst: any StagingTextureHandle,
        y: Int,
        rows: Int
    ) {
        copyBufferToTexture(
            from: src,
            sourceOffset: sourceOffset,
            bytesPerRow: bytesPerRow,
            to: dst,
            x: 0,
            y: y,
            width: dst.width,
            height: rows
        )
    }

    public func copyBufferToTexture(
        from src: any StagingChunkBuffer,
        sourceOffset: Int,
        bytesPerRow: Int,
        to dst: any StagingTextureHandle,
        x: Int,
        y: Int,
        width: Int,
        height: Int
    ) {
        guard let srcChunk = src as? InMemoryStagingChunk, let dstTex = dst as? InMemoryStagingTexture else { return }
        lock.lock()
        ops.append {
            let bytes = srcChunk.snapshotBytes()
            bytes.withUnsafeBytes { raw in
                dstTex.writeRect(
                    from: raw,
                    sourceOffset: sourceOffset,
                    bytesPerRow: bytesPerRow,
                    x: x,
                    y: y,
                    width: width,
                    height: height
                )
            }
        }
        lock.unlock()
    }

    public func onSubmittedWorkDone(_ completion: @escaping @Sendable (Bool) -> Void) {
        addCompletion(completion)
    }

    func addCompletion(_ cb: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        completions.append(cb)
        lock.unlock()
    }

    public func finishAndRun() {
        lock.lock()
        committed = true
        let pendingOps = ops
        let pendingCompletions = completions
        ops.removeAll()
        completions.removeAll()
        lock.unlock()
        for op in pendingOps { op() }
        for cb in pendingCompletions { cb(true) }
    }

    deinit {
        lock.lock()
        let dropped = !committed
        let pendingCompletions = completions
        completions.removeAll()
        lock.unlock()
        if dropped {
            for cb in pendingCompletions { cb(false) }
        }
    }
}

/// Cross-platform in-memory staging backend for deterministic tests and headless simulation.
public final class InMemoryStagingBackend: StagingBackend, @unchecked Sendable {
    public let isQueuePassthrough: Bool
    private let lock = NSLock()
    public private(set) var createdChunks: Int = 0
    public private(set) var submittedEncoders: Int = 0
    public var onSubmitEncoder: (@Sendable (InMemoryStagingEncoder) -> Void)?

    public init(isQueuePassthrough: Bool = false) {
        self.isQueuePassthrough = isQueuePassthrough
    }

    public func createStagingChunk(size: Int) -> any StagingChunkBuffer {
        lock.lock()
        createdChunks += 1
        lock.unlock()
        return InMemoryStagingChunk(size: size)
    }

    public func createCommandEncoder() -> any StagingCommandEncoder {
        InMemoryStagingEncoder()
    }

    public func submit(_ encoder: any StagingCommandEncoder) {
        guard let memEnc = encoder as? InMemoryStagingEncoder else { return }
        lock.lock()
        submittedEncoders += 1
        let hook = onSubmitEncoder
        lock.unlock()
        if let hook {
            hook(memEnc)
        } else {
            memEnc.finishAndRun()
        }
    }

    public func writeQueueBuffer(_ buffer: any StagingBufferHandle, offset: Int, data: UnsafeRawBufferPointer) {
        (buffer as? InMemoryStagingBuffer)?.write(offset: offset, from: data)
    }

    public func writeQueueTextureRows(
        _ texture: any StagingTextureHandle,
        y: Int,
        bytesPerRow: Int,
        rows: Int,
        data: UnsafeRawBufferPointer
    ) {
        (texture as? InMemoryStagingTexture)?.writeRows(
            from: data,
            sourceOffset: 0,
            bytesPerRow: bytesPerRow,
            y: y,
            rows: rows
        )
    }

    public func writeQueueTextureRect(
        _ texture: any StagingTextureHandle,
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        data: UnsafeRawBufferPointer
    ) {
        (texture as? InMemoryStagingTexture)?.writeRect(
            from: data,
            sourceOffset: 0,
            bytesPerRow: bytesPerRow,
            x: x,
            y: y,
            width: width,
            height: height
        )
    }
}
