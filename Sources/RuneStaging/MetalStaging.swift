#if canImport(Metal)
import Foundation
@preconcurrency import Metal

/// Metal `MTLBuffer` wrapper conforming to `StagingBufferHandle`.
public final class MetalStagingBufferHandle: StagingBufferHandle, @unchecked Sendable {
    public let buffer: MTLBuffer
    public var length: Int { buffer.length }
    private let lock = NSLock()
    private var activeUses: Int = 0

    public init(_ buffer: MTLBuffer) {
        self.buffer = buffer
    }

    /// Whether this buffer has no active encoder or in-flight GPU reference.
    public var isIdle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeUses == 0
    }

    /// Current number of active in-flight GPU uses tracked on this buffer.
    public var activeGPUUseCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeUses
    }

    public func beginGPUUse() {
        lock.lock()
        activeUses += 1
        lock.unlock()
    }

    public func endGPUUse() {
        lock.lock()
        activeUses = max(0, activeUses - 1)
        lock.unlock()
    }

    /// Tracks an in-flight GPU use tied to `commandBuffer`'s lifetime.
    public func trackUse(in commandBuffer: MTLCommandBuffer) {
        beginGPUUse()
        let release = GPUUseReleaseGuard { [weak self] in
            self?.endGPUUse()
        }
        commandBuffer.addCompletedHandler { _ in
            release.complete()
        }
    }

    /// Writes `data` at `offset` directly into CPU-visible shared storage when the buffer is idle.
    public func writeInPlace(offset: Int, data: UnsafeRawBufferPointer) -> Bool {
        guard buffer.storageMode == .shared,
              isIdle,
              offset >= 0,
              offset + data.count <= buffer.length,
              let src = data.baseAddress else {
            return false
        }
        buffer.contents().advanced(by: offset).copyMemory(from: src, byteCount: data.count)
        return true
    }
}

/// Releases an in-flight GPU resource reference once, either when the command buffer completes or
/// if the command buffer is dropped uncommitted.
private final class GPUUseReleaseGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var released = false
    private let release: @Sendable () -> Void

    init(_ release: @escaping @Sendable () -> Void) {
        self.release = release
    }

    func complete() {
        lock.lock()
        let shouldRelease = !released
        released = true
        lock.unlock()
        if shouldRelease {
            release()
        }
    }

    deinit {
        complete()
    }
}

/// Metal `MTLTexture` wrapper conforming to `StagingTextureHandle`.
///
/// Supports Apple Silicon `replaceRegion` in-place writes on idle `MTLStorageMode.shared`
/// sampled textures (mirroring `crates/rune-gpu/src/metal/resource.rs` & `encode.rs`).
public final class MetalStagingTextureHandle: StagingTextureHandle, @unchecked Sendable {
    public let texture: MTLTexture
    public let bytesPerPixel: Int
    /// Whether this texture is eligible for CPU `replaceRegion` in-place writes when idle
    /// (Apple Silicon `supportsFamily(.apple1)`, `.shared` storage, single-sampled, non-render-target,
    /// non-storage-write).
    public let isDirectReplaceable: Bool
    public let supportsCopySource: Bool
    public var width: Int { texture.width }
    public var height: Int { texture.height }
    public var hasSingleBlockCopySize: Bool {
        bytesPerPixel > 0 && Self.hasSingleBlockCopySize(texture.pixelFormat)
    }
    public var stagingIdentityKey: ObjectIdentifier { ObjectIdentifier(texture) }

    /// Whether `pixelFormat` has a single copyable block size (`false` for combined depth-stencil).
    public static func hasSingleBlockCopySize(_ pixelFormat: MTLPixelFormat) -> Bool {
        switch pixelFormat {
        case .depth32Float_stencil8, .x32_stencil8:
            return false
        #if os(macOS)
        case .depth24Unorm_stencil8, .x24_stencil8:
            return false
        #endif
        default:
            return true
        }
    }

    private let lock = NSLock()
    private var activeUses: Int = 0

    public init(_ texture: MTLTexture, bytesPerPixel: Int = 4, isDirectReplaceable: Bool? = nil,
                supportsCopySource: Bool = true) {
        self.texture = texture
        self.supportsCopySource = supportsCopySource
        self.bytesPerPixel = bytesPerPixel
        self.isDirectReplaceable = isDirectReplaceable ?? Self.canUseDirectReplace(texture)
    }

    /// Matches upstream `crates/rune-gpu/src/metal/resource.rs::shared_texture`:
    /// `supportsFamily(.apple1)` excludes Intel iGPUs (which report `hasUnifiedMemory` but reject
    /// shared textures).
    public static func canUseDirectReplace(_ texture: MTLTexture) -> Bool {
        Self.hasSingleBlockCopySize(texture.pixelFormat)
            && texture.device.supportsFamily(.apple1)
            && texture.storageMode == .shared
            && texture.sampleCount == 1
            && !texture.usage.contains(.renderTarget)
            && !texture.usage.contains(.shaderWrite)
    }

    /// Whether this texture is eligible for direct replacement and has no active encoder or
    /// in-flight GPU reference.
    public var isIdle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeUses == 0
    }

    /// Current number of active in-flight GPU uses tracked on this texture.
    public var activeGPUUseCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeUses
    }

    public func beginGPUUse() {
        lock.lock()
        activeUses += 1
        lock.unlock()
    }

    public func endGPUUse() {
        lock.lock()
        activeUses = max(0, activeUses - 1)
        lock.unlock()
    }

    /// Tracks an in-flight GPU reference tied to `commandBuffer`'s lifetime so concurrent uploads
    /// fall back to staged blits until the GPU finishes reading/writing this texture.
    public func trackUse(in commandBuffer: MTLCommandBuffer) {
        beginGPUUse()
        let release = GPUUseReleaseGuard { [weak self] in
            self?.endGPUUse()
        }
        commandBuffer.addCompletedHandler { _ in
            release.complete()
        }
    }

    /// Lock both handle lifetimes in a stable order, so a competing GPU use
    /// cannot start between the idle check and the CPU copy.
    func copyRowsInPlace(to destination: MetalStagingTextureHandle, rows: Int) -> Bool {
        guard bytesPerPixel == destination.bytesPerPixel,
              let copy = SharedTextureRows(source: texture, destination: destination.texture,
                                           bytesPerPixel: bytesPerPixel, rows: rows) else { return false }
        let first = UInt(bitPattern: ObjectIdentifier(self)) < UInt(bitPattern: ObjectIdentifier(destination))
        let (a, b) = first ? (self, destination) : (destination, self)
        a.lock.lock()
        b.lock.lock()
        defer { b.lock.unlock(); a.lock.unlock() }
        guard activeUses == 0 && destination.activeUses == 0 else { return false }
        copy.transfer(from: texture, to: destination.texture, initialized: true)
        return true
    }

    /// Writes tightly packed full-width rows starting at `y` via `MTLTexture.replace(region:...)`
    /// if this is an idle Apple Silicon shared sampled texture; returns `false` to stage instead.
    public func replaceRowsInPlace(y: Int, rows: UnsafeRawBufferPointer) -> Bool {
        let rowBytes = width * bytesPerPixel
        guard rowBytes > 0 else { return false }
        let count = rows.count / rowBytes
        guard count > 0 else { return false }
        let slice = UnsafeRawBufferPointer(start: rows.baseAddress, count: rowBytes * count)
        return replaceRectInPlace(x: 0, y: y, width: width, height: count, data: slice)
    }

    /// Writes a tightly packed `width × height` rectangle at `(x, y)` via `MTLTexture.replace(region:...)`
    /// if this is an idle Apple Silicon shared sampled texture; returns `false` to stage instead.
    public func replaceRectInPlace(
        x: Int,
        y: Int,
        width rectWidth: Int,
        height rectHeight: Int,
        data: UnsafeRawBufferPointer
    ) -> Bool {
        guard isDirectReplaceable,
              hasSingleBlockCopySize,
              isIdle,
              rectWidth > 0,
              rectHeight > 0,
              x >= 0,
              y >= 0,
              bytesPerPixel > 0 else {
            return false
        }
        let (endX, xOverflow) = x.addingReportingOverflow(rectWidth)
        let (endY, yOverflow) = y.addingReportingOverflow(rectHeight)
        guard !xOverflow, endX <= width, !yOverflow, endY <= height else {
            return false
        }
        let (rowBytes, rowOverflow) = rectWidth.multipliedReportingOverflow(by: bytesPerPixel)
        guard !rowOverflow else { return false }
        let (needed, needOverflow) = rowBytes.multipliedReportingOverflow(by: rectHeight)
        guard !needOverflow, data.count >= needed, let base = data.baseAddress else {
            return false
        }
        let bpr = texture.textureType == .type1D ? 0 : rowBytes
        texture.replace(
            region: MTLRegionMake2D(x, y, rectWidth, rectHeight),
            mipmapLevel: 0,
            withBytes: base,
            bytesPerRow: bpr
        )
        return true
    }
}

/// Shared-memory `MTLBuffer` chunk for `MetalStagingBackend`.
public final class MetalStagingChunkBuffer: StagingChunkBuffer, @unchecked Sendable {
    public let buffer: MTLBuffer
    public var length: Int { buffer.length }

    public init(_ buffer: MTLBuffer) {
        self.buffer = buffer
    }

    public func withMappedBytes(_ body: (UnsafeMutableRawBufferPointer) -> Void) -> Bool {
        let span = UnsafeMutableRawBufferPointer(start: buffer.contents(), count: buffer.length)
        body(span)
        return true
    }

    public func unmap() {
        // Shared-memory Metal buffers remain CPU-addressable without unmap calls;
        // GPU synchronization is enforced by completion handlers below.
    }

    public func remapOnComplete(in encoder: any StagingCommandEncoder, completion: @escaping @Sendable (Bool) -> Void) {
        guard let metalEnc = encoder as? MetalStagingCommandEncoder else {
            completion(false)
            return
        }
        metalEnc.addCompletion(completion)
    }
}

/// Shared completion state owned by both `MetalStagingCommandEncoder` and the `MTLCommandBuffer`'s
/// completion handler. This ensures committed command buffers fire `true` even if the Swift encoder
/// wrapper is dropped before GPU execution finishes, while uncommitted command buffers fire `false`
/// when dropped.
private final class MetalStagingCompletionState: @unchecked Sendable {
    private let lock = NSLock()
    private var completions: [@Sendable (Bool) -> Void] = []

    func append(_ completion: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        completions.append(completion)
        lock.unlock()
    }

    func finish(succeeded: Bool) {
        lock.lock()
        let list = completions
        completions.removeAll()
        lock.unlock()
        for item in list {
            item(succeeded)
        }
    }

    deinit {
        finish(succeeded: false)
    }
}

/// Metal command buffer encoder recording blit copies and recycling staging chunks on completion.
public final class MetalStagingCommandEncoder: StagingCommandEncoder, @unchecked Sendable {
    public let commandBuffer: MTLCommandBuffer
    private let lock = NSLock()
    private let completionState = MetalStagingCompletionState()
    private var handlerInstalled = false

    public init(commandBuffer: MTLCommandBuffer) {
        self.commandBuffer = commandBuffer
    }

    public func copyBuffer(
        from src: any StagingChunkBuffer,
        sourceOffset: Int,
        to dst: any StagingBufferHandle,
        destinationOffset: Int,
        size: Int
    ) {
        guard let srcChunk = src as? MetalStagingChunkBuffer,
              let dstBuf = dst as? MetalStagingBufferHandle,
              let blit = commandBuffer.makeRuneBlitCommandEncoder() else {
            return
        }
        dstBuf.trackUse(in: commandBuffer)
        blit.copy(
            from: srcChunk.buffer,
            sourceOffset: sourceOffset,
            to: dstBuf.buffer,
            destinationOffset: destinationOffset,
            size: size
        )
        blit.endEncoding()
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
        guard let srcChunk = src as? MetalStagingChunkBuffer,
              let dstTex = dst as? MetalStagingTextureHandle,
              width > 0,
              height > 0,
              let blit = commandBuffer.makeRuneBlitCommandEncoder() else {
            return
        }
        dstTex.trackUse(in: commandBuffer)
        blit.copy(
            from: srcChunk.buffer,
            sourceOffset: sourceOffset,
            sourceBytesPerRow: bytesPerRow,
            sourceBytesPerImage: bytesPerRow * height,
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: dstTex.texture,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: x, y: y, z: 0)
        )
        blit.endEncoding()
    }

    public func copyTexture(from src: any StagingTextureHandle, to dst: any StagingTextureHandle,
                            width: Int, height: Int) -> Bool {
        guard let src = src as? MetalStagingTextureHandle, let dst = dst as? MetalStagingTextureHandle,
              width > 0, height > 0, let blit = commandBuffer.makeRuneBlitCommandEncoder() else { return false }
        src.trackUse(in: commandBuffer)
        dst.trackUse(in: commandBuffer)
        let origin = MTLOrigin(x: 0, y: 0, z: 0)
        blit.copy(from: src.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin,
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: dst.texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: origin)
        blit.endEncoding()
        return true
    }

    public func onSubmittedWorkDone(_ completion: @escaping @Sendable (Bool) -> Void) {
        addCompletion(completion)
    }

    func addCompletion(_ completion: @escaping @Sendable (Bool) -> Void) {
        completionState.append(completion)
        lock.lock()
        let shouldInstall = !handlerInstalled
        handlerInstalled = true
        lock.unlock()

        if shouldInstall {
            let state = completionState
            commandBuffer.addCompletedHandler { cb in
                state.finish(succeeded: cb.status == .completed)
            }
        }
    }
}

/// Metal backend for `Staging`.
public final class MetalStagingBackend: StagingBackend, @unchecked Sendable {
    public let device: MTLDevice
    public let queue: MTLCommandQueue

    public init(device: MTLDevice, queue: MTLCommandQueue) {
        self.device = device
        self.queue = queue
    }

    /// Whether a sampled texture with `descriptor` on `device` should use `MTLStorageMode.shared`
    /// for Apple Silicon in-place `replaceRegion` updates (matches `shared_texture` in upstream).
    public static func supportsDirectSharedTexture(device: MTLDevice, descriptor: MTLTextureDescriptor) -> Bool {
        device.supportsFamily(.apple1)
            && descriptor.sampleCount == 1
            && !descriptor.usage.contains(.renderTarget)
            && !descriptor.usage.contains(.shaderWrite)
    }

    /// Creates a sampled 2D texture using `MTLStorageMode.shared` on Apple Silicon (zero-initialized
    /// on the CPU without a blit encoder) or `.private` on discrete/non-Apple GPUs.
    public static func makeSampledTexture(
        device: MTLDevice,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .rgba8Unorm,
        bytesPerPixel: Int = 4,
        label: String? = nil
    ) -> MetalStagingTextureHandle? {
        guard width > 0, height > 0 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        let useShared = supportsDirectSharedTexture(device: device, descriptor: desc)
        desc.storageMode = useShared ? .shared : .private
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.label = label
        if useShared {
            let rowBytes = width * bytesPerPixel
            let zeroChunkSize = 64 * 1024
            let zeros = [UInt8](repeating: 0, count: max(zeroChunkSize, rowBytes))
            let strip = max(1, zeros.count / max(1, rowBytes))
            zeros.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var y = 0
                while y < height {
                    let rows = min(strip, height - y)
                    tex.replace(
                        region: MTLRegionMake2D(0, y, width, rows),
                        mipmapLevel: 0,
                        withBytes: base,
                        bytesPerRow: rowBytes
                    )
                    y += rows
                }
            }
        }
        return MetalStagingTextureHandle(tex, bytesPerPixel: bytesPerPixel, isDirectReplaceable: useShared)
    }

    /// Direct buffer writer for idle shared `MetalStagingBufferHandle` buffers.
    public static let directBufferWriter: StagingDirect = { buffer, offset, data in
        guard let metalBuf = buffer as? MetalStagingBufferHandle else { return false }
        return metalBuf.writeInPlace(offset: offset, data: data)
    }

    /// Direct full-width row writer for idle Apple Silicon shared `MetalStagingTextureHandle` textures.
    public static let directTextureWriter: StagingDirectTexture = { texture, y, rows in
        guard let metalTex = texture as? MetalStagingTextureHandle else { return false }
        return metalTex.replaceRowsInPlace(y: y, rows: rows)
    }

    /// Direct sub-rectangle writer for idle Apple Silicon shared `MetalStagingTextureHandle` textures.
    public static let directTextureRectWriter: StagingDirectTextureRect = { texture, x, y, width, height, data in
        guard let metalTex = texture as? MetalStagingTextureHandle else { return false }
        return metalTex.replaceRectInPlace(x: x, y: y, width: width, height: height, data: data)
    }

    public static let directTextureRowCopy: StagingDirectCopyTextureRows = { source, destination, rows in
        guard let source = source as? MetalStagingTextureHandle,
              let destination = destination as? MetalStagingTextureHandle else { return false }
        return source.copyRowsInPlace(to: destination, rows: rows)
    }

    /// Registers Metal's direct buffer, texture and texture migration hooks
    /// globally with `Staging` (matching `crates/rune-gpu/src/metal/mod.rs::instance`).
    public static func registerDirectWriters() {
        Staging.setDirect(directBufferWriter)
        Staging.setDirectTexture(directTextureWriter)
        Staging.setDirectTextureRect(directTextureRectWriter)
        Staging.setDirectCopyTextureRows(directTextureRowCopy)
    }

    public func createStagingChunk(size: Int) -> any StagingChunkBuffer {
        guard let buf = device.makeBuffer(length: max(256, size), options: .storageModeShared) else {
            fatalError("MetalStagingBackend failed to allocate \(size)-byte staging buffer")
        }
        buf.label = "rune staging"
        return MetalStagingChunkBuffer(buf)
    }

    public func createOversizedStagingChunk(size: Int) -> any StagingChunkBuffer {
        guard let buf = device.makeBuffer(length: max(256, size), options: .storageModeShared) else {
            fatalError("MetalStagingBackend failed to allocate \(size)-byte oversized staging buffer")
        }
        buf.label = "rune staging oversized"
        return MetalStagingChunkBuffer(buf)
    }

    public func createCommandEncoder() -> any StagingCommandEncoder {
        guard let cb = queue.makeCommandBuffer() else {
            fatalError("MetalStagingBackend failed to create MTLCommandBuffer")
        }
        cb.label = "rune uploads"
        return MetalStagingCommandEncoder(commandBuffer: cb)
    }

    public func submit(_ encoder: any StagingCommandEncoder) {
        guard let metalEnc = encoder as? MetalStagingCommandEncoder else { return }
        metalEnc.commandBuffer.commit()
    }

    public func writeQueueBuffer(_ buffer: any StagingBufferHandle, offset: Int, data: UnsafeRawBufferPointer) {
        guard let metalBuf = buffer as? MetalStagingBufferHandle,
              offset >= 0,
              offset + data.count <= metalBuf.length,
              let src = data.baseAddress else {
            return
        }
        metalBuf.buffer.contents().advanced(by: offset).copyMemory(from: src, byteCount: data.count)
    }

    public func writeQueueTextureRows(
        _ texture: any StagingTextureHandle,
        y: Int,
        bytesPerRow: Int,
        rows: Int,
        data: UnsafeRawBufferPointer
    ) {
        writeQueueTextureRect(
            texture,
            x: 0,
            y: y,
            width: texture.width,
            height: rows,
            bytesPerRow: bytesPerRow,
            data: data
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
        guard let metalTex = texture as? MetalStagingTextureHandle,
              width > 0,
              height > 0,
              let src = data.baseAddress else { return }
        metalTex.texture.replace(
            region: MTLRegionMake2D(x, y, width, height),
            mipmapLevel: 0,
            withBytes: src,
            bytesPerRow: bytesPerRow
        )
    }
}

public extension Staging {
    convenience init(device: MTLDevice, queue: MTLCommandQueue) {
        self.init(backend: MetalStagingBackend(device: device, queue: queue))
    }

    convenience init(
        device: MTLDevice,
        queue: MTLCommandQueue,
        directBuffer: Bool = false,
        directTexture: Bool
    ) {
        self.init(
            backend: MetalStagingBackend(device: device, queue: queue),
            direct: directBuffer ? MetalStagingBackend.directBufferWriter : nil,
            directTexture: directTexture ? MetalStagingBackend.directTextureWriter : nil,
            directTextureRect: directTexture ? MetalStagingBackend.directTextureRectWriter : nil
        )
    }
}
#endif
