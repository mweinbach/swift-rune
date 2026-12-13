import Foundation

/// First installed copy hook wins. Returning false requests an encoded copy
/// when the source texture permits it.
public typealias StagingDirectCopyTextureRows = @Sendable (
    _ source: any StagingTextureHandle, _ destination: any StagingTextureHandle, _ rows: Int
) -> Bool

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
    /// False for textures which can only be read through the direct hook.
    var supportsCopySource: Bool { get }
}

public extension StagingTextureHandle {
    var supportsCopySource: Bool { true }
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
    /// Copy matching-format texture rows without a CPU round trip.
    func copyTexture(from src: any StagingTextureHandle, to dst: any StagingTextureHandle,
                     width: Int, height: Int) -> Bool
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
    /// Existing custom write-only encoders can keep their protocol conformance.
    /// Implement this operation when using Staging.copyTextureRows.
    func copyTexture(from src: any StagingTextureHandle, to dst: any StagingTextureHandle,
                     width: Int, height: Int) -> Bool {
        false
    }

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

private let globalDirectCopyTextureRows = OnceRegistry<StagingDirectCopyTextureRows>()
private let globalDirectRegistry = OnceRegistry<StagingDirect>()
private let globalDirectTextureRegistry = OnceRegistry<StagingDirectTexture>()
private let globalDirectTextureRectRegistry = OnceRegistry<StagingDirectTextureRect>()

@inline(__always)
private func alignUp(_ value: Int, to alignment: Int) -> Int {
    guard alignment > 1 else { return value }
    let rem = value % alignment
    return rem == 0 ? value : value + (alignment - rem)
}

internal final class ChunkState: @unchecked Sendable {
    let buffer: any StagingChunkBuffer
    deinit { retireBuffer(buffer) }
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

private enum PendingWrite: @unchecked Sendable {
    case write(src: any StagingChunkBuffer, offset: Int, size: Int, destination: CopyDestination)
    case copyTexture(src: any StagingTextureHandle, dst: any StagingTextureHandle, width: Int, height: Int)
}

/// A dropped encoder and a failed callback are both losses. Recycle and
/// account for a submitted chunk at most once even if an encoder misbehaves.
private final class SubmissionGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var finish: (@Sendable (Bool) -> Void)?

    init(_ finish: @escaping @Sendable (Bool) -> Void) { self.finish = finish }

    func complete(_ succeeded: Bool) {
        lock.lock()
        let callback = finish
        finish = nil
        lock.unlock()
        callback?(succeeded)
    }

    deinit { finish?(false) }
}

/// Memory held by the uploader. Returned but not yet reused storage is
/// evictable. GPU copies remain in flight until their completion callback.
public struct StagingResidency: Sendable, Hashable {
    public internal(set) var allocatedBytes: UInt64 = 0
    public internal(set) var usedBytes: UInt64 = 0
    public internal(set) var pinnedBytes: UInt64 = 0
    public internal(set) var evictableBytes: UInt64 = 0
    public internal(set) var inFlightBytes: UInt64 = 0
    public internal(set) var allocations: UInt32 = 0

    public init() {}
}

/// Per-frame GPU upload staging pool matching `crates/rune-staging`.
public final class Staging: @unchecked Sendable {
    /// Size of a standard pooled staging chunk (`128 KiB`).
    public static let chunkSize: Int = 128 * 1024
    /// Maximum returned normal chunks kept in the free pool.
    public static let keepChunks: Int = 8
    /// Maximum aggregate bytes kept in the normal free pool (`2 MiB`).
    public static let keepBytes: Int = 2 << 20
    /// Keep the smallest uploads warm during idle periods.
    public static let idleKeepChunks = 2
    public static let idleKeepBytes = 512 << 10
    public static let textureOffsetAlignment = 512
    /// Maximum individual normal chunk size eligible for retention (`2 MiB`, matching `keepBytes`).
    public static let keepChunkMax: Int = keepBytes
    /// Allocation granularity for oversized (`> keepChunkMax`) chunks (`64 KiB`).
    public static let oversizedAlign: Int = OversizedStaging.align
    /// Maximum returned oversized chunks kept in the oversized pool (`2`).
    public static let oversizedKeepChunks: Int = OversizedStaging.keepChunks
    /// Maximum aggregate bytes kept in the oversized pool (`20 MiB`).
    public static let oversizedKeepBytes: Int = OversizedStaging.keepBytes
    /// Consecutive flushes without an oversized write before evicting the oversized pool (`12`).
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
    public static func setDirectCopyTextureRows(_ copy: @escaping StagingDirectCopyTextureRows) {
        globalDirectCopyTextureRows.setIfUnset(copy)
    }

    private let customCopyTextureRows: StagingDirectCopyTextureRows?
    private let customDirect: StagingDirect?
    private let customDirectTexture: StagingDirectTexture?
    private let customDirectTextureRect: StagingDirectTextureRect?

    private let lock = NSLock()
    private let stateLock = NSLock()
    private let returnLock = NSLock()
    private var active: [ChunkState] = []
    private var free: [ChunkState] = []
    private var normal: StagingRing.State = .burst
    private var retired: [ChunkState] = []
    private var oversizedFree: [ChunkState] = []
    private var oversizedState: OversizedStaging.State = .cold
    // Protected by returnLock. Completion callbacks never take the main lock.
    private var returned: [ChunkState] = []
    private var normalGeneration: UInt64 = 0
    private var oversizedGeneration: UInt64 = 0
    private var inFlightBytes: UInt64 = 0
    private var inFlightChunks = 0
    private var _lost: UInt64 = 0
    private var _oversizedInFlight = 0

    private var pending: [PendingWrite] = []
    private var pendingBytes: Int = 0
    private var stagedBytes: Int = 0
    private var _stats = StagingStats()
    private var _busy: Bool = false
    private var _oversizedActive: Bool = false

    public init(
        backend: any StagingBackend,
        direct: StagingDirect? = nil,
        directTexture: StagingDirectTexture? = nil,
        directTextureRect: StagingDirectTextureRect? = nil,
        directCopyTextureRows: StagingDirectCopyTextureRows? = nil
    ) {
        self.backend = backend
        self.customCopyTextureRows = directCopyTextureRows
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

    /// Whether any recyclable oversized (`> 2 MiB`) staging chunks are currently in flight on the
    /// GPU awaiting return.
    public var hasOversizedInFlight: Bool {
        returnLock.lock()
        defer { returnLock.unlock() }
        return _oversizedInFlight > 0
    }

    /// Chunks whose writes may never have landed because their encoder was dropped unsubmitted or device was lost.
    public var lost: UInt64 {
        returnLock.lock()
        defer { returnLock.unlock() }
        return _lost
    }

    /// Includes shared texture writes issued directly by an atlas owner.
    public func recordDirectWrite(_ bytes: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        _stats.direct &+= 1
        _stats.writes &+= 1
        _stats.bytes &+= bytes
    }

    /// Snapshot of staging statistics.
    public var stats: StagingStats {
        lock.lock()
        defer { lock.unlock() }
        return _stats
    }

    /// Array slots and shared control structures. Chunk payloads belong to
    /// the GPU residency snapshot, even for unified-memory staging buffers.
    public func cpuHeapBytes() -> Int {
        lock.lock()
        defer { lock.unlock() }
        returnLock.lock()
        defer { returnLock.unlock() }
        let slots = active.capacity + free.capacity + retired.capacity
                  + oversizedFree.capacity + returned.capacity
        let bookkeeping = MemoryLayout<StagingStats>.stride + MemoryLayout<StagingRing.State>.stride
                        + MemoryLayout<OversizedStaging.State>.stride + 6 * MemoryLayout<Int>.stride
                        + 5 * MemoryLayout<UInt64>.stride + 3 * MemoryLayout<NSLock>.stride
                        + 5 * MemoryLayout<[ChunkState]>.stride + MemoryLayout<[PendingWrite]>.stride
        return bookkeeping + slots * MemoryLayout<ChunkState>.stride
             + pending.capacity * MemoryLayout<PendingWrite>.stride
    }

    public func residency() -> StagingResidency {
        lock.lock()
        defer { lock.unlock() }
        returnLock.lock()
        defer { returnLock.unlock() }
        var result = StagingResidency()
        result.inFlightBytes = inFlightBytes
        result.usedBytes = inFlightBytes
        for chunk in active {
            result.usedBytes += UInt64(min(chunk.used, chunk.buffer.length))
            result.pinnedBytes += UInt64(chunk.buffer.length)
        }
        for group in [free, oversizedFree, returned] {
            for chunk in group { result.evictableBytes += UInt64(chunk.buffer.length) }
        }
        result.allocatedBytes = result.pinnedBytes + result.evictableBytes + result.inFlightBytes
        result.allocations = UInt32(clamping: active.count + free.count + oversizedFree.count
            + returned.count + inFlightChunks)
        return result
    }

    public func writeBuffer(_ buffer: any StagingBufferHandle, offset: Int, data: UnsafeRawBufferPointer) {
        guard !data.isEmpty else { return }
        if let direct = customDirect ?? globalDirectRegistry.get(), direct(buffer, offset, data) {
            recordDirectWrite(UInt64(data.count))
            return
        }
        if backend.isQueuePassthrough {
            backend.writeQueueBuffer(buffer, offset: offset, data: data)
            return
        }
        lock.lock()
        defer { unlockAfterRetirement() }
        let size = data.count
        let (src, at) = stageLocked(size: size, align: backend.mapAlignment) { dstSpan in
            guard let srcBase = data.baseAddress, let dstBase = dstSpan.baseAddress else { return }
            dstBase.copyMemory(from: srcBase, byteCount: size)
        }
        // A Metal handle accounts for its own in-flight uses. Coalesce only
        // identical handles and never bridge a padding gap or texture write.
        if case let .write(previous, start, bytes, .buffer(destination, destStart)) = pending.last,
           previous === src, destination === buffer, start + bytes == at,
           destStart <= Int.max - bytes, destStart + bytes == offset {
            pending[pending.count - 1] = .write(src: src, offset: start, size: bytes + size,
                                               destination: .buffer(buffer, destStart))
        } else {
            pending.append(.write(src: src, offset: at, size: size, destination: .buffer(buffer, offset)))
        }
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
                    recordDirectWrite(UInt64(byteLen))
                    return
                }
            }
        }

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
        lock.lock()
        defer { unlockAfterRetirement() }
        let rowAlign = backend.rowAlignment
        let padded = alignUp(rowBytes, to: rowAlign)
        let (size, overflow) = padded.multipliedReportingOverflow(by: height)
        guard !overflow else { return }
        let (src, at) = stageLocked(size: size, align: max(Self.textureOffsetAlignment, rowAlign)) { dstSpan in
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
        pending.append(.write(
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

    /// Preserve FIFO order on both texture identities, including distinct
    /// wrappers of the same underlying texture. A source lacking GPU copy
    /// usage can still migrate via the direct shared-memory path.
    @discardableResult
    public func tryCopyTextureRows(from src: any StagingTextureHandle, to dst: any StagingTextureHandle,
                                   rows: Int) -> Bool {
        let width = min(src.width, dst.width)
        let height = min(rows, src.height, dst.height)
        guard width > 0, height > 0, src.stagingIdentityKey != dst.stagingIdentityKey else { return true }
        if let direct = customCopyTextureRows ?? globalDirectCopyTextureRows.get() {
            func ordered() -> Bool {
                guard busy else { return true }
                return lock.withLock { !hasPendingTextureLocked(src) && !hasPendingTextureLocked(dst) }
            }
            if !src.supportsCopySource && !ordered() { submit() }
            if ordered(), direct(src, dst, height) { return true }
        }
        guard src.supportsCopySource else { return false }
        lock.lock()
        defer { unlockAfterRetirement() }
        if backend.isQueuePassthrough {
            let tracked = backend.createTrackedEncoder()
            let copied = tracked.encoder.copyTexture(from: src, to: dst, width: width, height: height)
            if !copied { lostCopy() }
            backend.submitTracked(tracked)
            return copied
        }
        pending.append(.copyTexture(src: src, dst: dst, width: width, height: height))
        setBusy(true)
        return true
    }

    public func copyTextureRows(from src: any StagingTextureHandle, to dst: any StagingTextureHandle,
                                rows: Int) {
        tryCopyTextureRows(from: src, to: dst, rows: rows)
    }

    /// Records pending writes into the encoder and releases active chunks.
    public func flush(into encoder: any StagingCommandEncoder) {
        let isBusy = busy
        if !isBusy && !isOversizedActive { return }
        lock.lock()
        defer { unlockAfterRetirement() }
        if pending.isEmpty && active.isEmpty {
            setBusy(false)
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
        defer { unlockAfterRetirement() }
        guard !pending.isEmpty else { return }
        copyLocked(into: encoder)
        if active.isEmpty {
            trackSubmission(nil, recycle: false, in: encoder)
            setBusy(false)
        }
        _stats.flushes += 1
    }

    /// Submits pending writes immediately on a dedicated command encoder.
    public func submit() {
        guard busy else { return }
        lock.lock()
        defer { unlockAfterRetirement() }
        submitLocked()
    }

    /// Frees all chunks kept for reuse (both normal and oversized, including chunks returned by the GPU).
    /// Chunks holding pending writes stay.
    public func trim() {
        lock.lock()
        defer { unlockAfterRetirement() }
        StagingRing.step(&normal, event: .trim)
        stepOversizedLocked(.trim, drain: false)
        returnLock.lock()
        normalGeneration &+= 1
        retired.append(contentsOf: returned)
        returned.removeAll()
        returnLock.unlock()
        retired.append(contentsOf: free)
        free.removeAll()
    }

    /// Release burst uploads at rest while retaining the two smallest
    /// normal buffers, up to a combined 512 KiB.
    public func trimOversized() {
        lock.lock()
        defer { unlockAfterRetirement() }
        StagingRing.step(&normal, event: .trim)
        stepOversizedLocked(.trim, drain: false)
        returnLock.lock()
        for chunk in returned {
            if chunk.buffer.length <= Self.idleKeepBytes {
                chunk.used = 0
                free.append(chunk)
            } else {
                retired.append(chunk)
            }
        }
        returned.removeAll()
        returnLock.unlock()
        StagingRing.trimFree(&free, maxChunks: Self.idleKeepChunks,
                             maxBytes: Self.idleKeepBytes, retired: &retired)
    }

    // MARK: - Internal Test Inspection Helpers

    internal func debugActiveChunks() -> [(length: Int, recyclable: Bool)] {
        lock.lock()
        defer { unlockAfterRetirement() }
        return active.map { ($0.buffer.length, $0.recyclable) }
    }

    internal func debugKeptNormalBytes() -> Int {
        lock.lock()
        defer { unlockAfterRetirement() }
        receiveLocked()
        return free.reduce(0) { $0 + $1.buffer.length }
    }

    internal func debugKeptOversized() -> (count: Int, bytes: Int) {
        lock.lock()
        defer { unlockAfterRetirement() }
        receiveLocked()
        return (oversizedFree.count, oversizedBytesLocked())
    }

    // MARK: - Internal Locked Operations

    internal func debugPendingCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    internal func debugTextureOffsets() -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return pending.compactMap {
            if case .write(_, let offset, _, .textureRect) = $0 { return offset }
            return nil
        }
    }

    internal func debugNormalRing() -> (state: StagingRing.State, sizes: [Int]) {
        lock.lock()
        defer { unlockAfterRetirement() }
        receiveLocked()
        return (normal, free.map { $0.buffer.length }.sorted())
    }

    private func unlockAfterRetirement() {
        let dropping = retired
        retired = []
        lock.unlock()
        withExtendedLifetime(dropping) {}
    }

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

    private func hasPendingTextureLocked(_ texture: any StagingTextureHandle) -> Bool {
        let key = texture.stagingIdentityKey
        return pending.contains { operation in
            switch operation {
            case .write(_, _, _, .textureRect(let target, _, _, _, _, _)):
                return target.stagingIdentityKey == key
            case .copyTexture(let src, let dst, _, _):
                return src.stagingIdentityKey == key || dst.stagingIdentityKey == key
            case .write: return false
            }
        }
    }

    private func lostCopy() {
        returnLock.lock()
        _lost &+= 1
        returnLock.unlock()
    }

    private func oversizedBytesLocked() -> Int {
        oversizedFree.reduce(0) { $0 + $1.buffer.length }
    }

    @discardableResult
    private func stepOversizedLocked(_ event: OversizedStaging.Event, drain: Bool = true) -> OversizedStaging.Effect? {
        let effect = OversizedStaging.step(&oversizedState, event: event)
        setOversizedActive(oversizedState.isActive)
        if case .evict = effect {
            returnLock.lock()
            oversizedGeneration &+= 1
            returnLock.unlock()
            retired.append(contentsOf: oversizedFree)
            oversizedFree.removeAll()
            if drain { receiveLocked() }
        }
        return effect
    }

    private func stageLocked(
        size rawSize: Int,
        align: Int,
        fill: (UnsafeMutableRawBufferPointer) -> Void
    ) -> (any StagingChunkBuffer, Int) {
        let size = alignUp(rawSize, to: backend.copyBufferAlignment)
        if size > Self.maxPending - pendingBytes {
            submitLocked()
        }
        let isOversized = size > Self.keepChunkMax
        if size > StagingRing.activeSmallFlushBytes {
            StagingRing.step(&normal, event: .largeWrite)
        }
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
                    let cap = max(Self.chunkSize, nextPowerOfTwoCount(size))
                    if cap >= StagingRing.largeChunk {
                        let hasLarge = active.contains {
                            let size = $0.buffer.length
                            return size >= StagingRing.largeChunk && size <= Self.keepChunkMax
                        } || free.contains { $0.buffer.length >= StagingRing.largeChunk }
                        StagingRing.consolidate(&free, keepSmallest: !hasLarge, retired: &retired)
                    }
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
        stagedBytes = min(stagedBytes + min(size, Self.maxPending), Self.maxPending)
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
                StagingRing.insertFree(chunk, in: &free, state: normal, retired: &retired)
            } else if size <= OversizedStaging.keepBytes && oversizedState.acceptsReturns {
                while oversizedFree.count >= OversizedStaging.keepChunks
                    || oversizedBytesLocked() + size > OversizedStaging.keepBytes {
                    guard !oversizedFree.isEmpty else { break }
                    retired.append(oversizedFree.removeFirst())
                }
                oversizedFree.append(chunk)
            } else {
                retired.append(chunk)
            }
        }
    }

    /// Returns may be late, after an idle trim or the transition from a
    /// burst. Only completions matching the retention generation can park.
    private func trackSubmission(_ chunk: ChunkState?, recycle: Bool, in encoder: any StagingCommandEncoder) {
        let size = chunk?.buffer.length ?? 0
        let oversized = size > Self.keepChunkMax
        let returning = recycle ? chunk : nil
        returnLock.lock()
        if size > 0 {
            inFlightBytes += UInt64(size)
            inFlightChunks += 1
        }
        if recycle && oversized { _oversizedInFlight += 1 }
        let generation = oversized ? oversizedGeneration : normalGeneration
        returnLock.unlock()
        let completion = SubmissionGuard { [weak self] success in
            guard let self else { return }
            self.returnLock.lock()
            defer { self.returnLock.unlock() }
            if size > 0 {
                self.inFlightBytes -= UInt64(size)
                self.inFlightChunks -= 1
            }
            if recycle && oversized { self._oversizedInFlight -= 1 }
            guard success else { self._lost &+= 1; return }
            guard let returning else { return }
            if size > StagingRing.activeSmallFlushBytes {
                let current = oversized ? self.oversizedGeneration : self.normalGeneration
                guard generation == current else { return }
            }
            returning.mapped = true
            self.returned.append(returning)
        }
        if let returning {
            returning.buffer.remapOnComplete(in: encoder) { completion.complete($0) }
        } else {
            encoder.onSubmittedWorkDone { completion.complete($0) }
        }
    }

    private func encodeLocked(into encoder: any StagingCommandEncoder) {
        let hadPending = !pending.isEmpty
        copyLocked(into: encoder)
        if hadPending && active.isEmpty { trackSubmission(nil, recycle: false, in: encoder) }
        let uploaded = stagedBytes
        stagedBytes = 0
        if StagingRing.step(&normal, event: .flush(uploadedBytes: uploaded)) == .trimToSmallActive {
            returnLock.lock()
            normalGeneration &+= 1
            returnLock.unlock()
            receiveLocked()
            StagingRing.trimActiveFree(&free, active: active, keepBytes: normal.keepBytes, retired: &retired)
        }
        var hadOversized = false
        for chunk in active {
            let size = chunk.buffer.length
            let oversized = size > Self.keepChunkMax
            if oversized && size <= OversizedStaging.keepBytes { hadOversized = true }
            let recycle = chunk.recyclable && (oversized || size <= normal.keepBytes)
            chunk.mapped = false
            chunk.buffer.unmap()
            if !recycle { retired.append(chunk) }
            trackSubmission(chunk, recycle: recycle, in: encoder)
        }
        active.removeAll(keepingCapacity: true)
        setBusy(false)
        stepOversizedLocked(.flush(hadOversized: hadOversized))
    }

    private func copyLocked(into encoder: any StagingCommandEncoder) {
        if !pending.isEmpty { trackEncoder(encoder) }
        for operation in pending {
            switch operation {
            case let .write(src, offset, size, .buffer(dst, dstOffset)):
                encoder.copyBuffer(from: src, sourceOffset: offset, to: dst,
                                   destinationOffset: dstOffset, size: size)
            case let .write(src, offset, _, .textureRect(tex, x, y, width, height, bytesPerRow)):
                encoder.copyBufferToTexture(from: src, sourceOffset: offset, bytesPerRow: bytesPerRow,
                                            to: tex, x: x, y: y, width: width, height: height)
            case let .copyTexture(src, dst, width, height):
                if !encoder.copyTexture(from: src, to: dst, width: width, height: height) { lostCopy() }
            }
        }
        pending.removeAll(keepingCapacity: true)
        pendingBytes = 0
    }

    private func submitLocked() {
        guard !pending.isEmpty else { return }
        let tracked = backend.createTrackedEncoder()
        encodeLocked(into: tracked.encoder)
        backend.submitTracked(tracked)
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
    public let supportsCopySource: Bool

    public init(width: Int, height: Int, bytesPerPixel: Int = 4, supportsCopySource: Bool = true) {
        self.supportsCopySource = supportsCopySource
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

    public func copyTexture(from src: any StagingTextureHandle, to dst: any StagingTextureHandle,
                            width: Int, height: Int) -> Bool {
        guard let src = src as? InMemoryStagingTexture, let dst = dst as? InMemoryStagingTexture,
              src.bytesPerPixel == dst.bytesPerPixel else { return false }
        lock.lock()
        ops.append {
            src.readBytes().withUnsafeBytes { raw in
                dst.writeRect(from: raw, sourceOffset: 0, bytesPerRow: src.width * src.bytesPerPixel,
                              x: 0, y: 0, width: width, height: height)
            }
        }
        lock.unlock()
        return true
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
