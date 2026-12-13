#if canImport(Metal)
@preconcurrency import Metal
import RuneStaging
import Foundation

/// MetalUploadQueue instances can share a device. Keep no queue or device
/// alive solely to poll for completed uses of a shared texture.
final class MetalSharedQueues: @unchecked Sendable {
    static let shared = MetalSharedQueues()
    private struct Weak {
        let device: UInt64
        weak var queue: MetalCommandRetirementQueue?
    }
    private let lock = NSLock()
    private var queues: [Weak] = []

    func register(_ queue: MetalCommandRetirementQueue, device: MTLDevice) {
        lock.withLock {
            queues.removeAll { $0.queue == nil }
            queues.append(Weak(device: device.registryID, queue: queue))
        }
    }

    func reap(_ device: MTLDevice) {
        let candidates = lock.withLock { queues.compactMap { $0.device == device.registryID ? $0.queue : nil } }
        for queue in candidates { queue.reap() }
    }
}

/// Poll driver completions without waiting or dispatching user callbacks.
public func reapSharedDevice(_ device: MTLDevice) {
    MetalSharedQueues.shared.reap(device)
}

public func sharedTextureFence(_ texture: MetalTextureResource) -> SharedTextureFence {
    guard texture.plan.shared else { return .idle }
    return texture.uses?.captureFence(completionOnly: true) ?? .idle
}

public func isSharedTextureFenceComplete(_ texture: MetalTextureResource, fence: inout SharedTextureFence) -> Bool {
    guard case .idle = fence else {
        return fence.advance(signaled: nil, idle: isSharedTextureIdle(texture))
    }
    return true
}

/// Claim and initialize only mip zero of an idle new shared texture.
public func initSharedTextureZero(_ texture: MetalTextureResource) {
    guard texture.plan.shared, texture.texture.storageMode == .shared,
          let tracker = texture.initialization, tracker.hasUninit, isSharedTextureIdle(texture) else { return }
    try? tracker.stepWith(.read(.single(mip: 0, layer: 0))) { effects in
        for case .clearSubresource(let cell) in effects { try texture.zeroShared(cell) }
    }
}

/// Copy a previously initialized, GPU-read-only mip rectangle into an idle
/// shared destination. Neither texture needs the COPY_SRC usage flag.
@discardableResult
public func copySharedTextureRect(from source: MetalTextureResource, to destination: MetalTextureResource,
                                  x: UInt32, y: UInt32, width: UInt32, height: UInt32) -> Bool {
    guard isSharedTextureIdle(destination) else { return false }
    guard width != 0 && height != 0 else { return true }
    let a = source.plan, b = destination.plan
    guard a.shared, b.shared, a.target.dimension == .d2, b.target.dimension == .d2,
          a.target.format == b.target.format, !a.target.format.isCompressed, !a.target.compactXr,
          !b.target.compactXr, a.usage.isDisjoint(with: [.renderAttachment, .storageBinding]),
          destination.initialization?.hasUninit != true,
          source.initialization?.isUninit(.init(mip: 0, layer: 0)) != true,
          let bytes = b.target.blockCopySize() else { return false }
    return copySharedTextureRect(from: source.texture, to: destination.texture,
                                 rect: SIMD4(x, y, width, height), bytesPerPixel: Int(bytes))
}

/// Internal callers own the destination and prove the source is read-only.
func copySharedTextureRect(from source: MTLTexture, to destination: MTLTexture,
                           rect: SIMD4<UInt32>, bytesPerPixel: Int) -> Bool {
    let x = Int(rect.x), y = Int(rect.y), width = Int(rect.z), height = Int(rect.w)
    guard source !== destination, source.device === destination.device,
          source.storageMode == .shared, destination.storageMode == .shared,
          source.pixelFormat == destination.pixelFormat, source.sampleCount == 1, destination.sampleCount == 1,
          (source.textureType == .type2D || source.textureType == .type2DArray),
          (destination.textureType == .type2D || destination.textureType == .type2DArray),
          x + width <= min(source.width, destination.width),
          y + height <= min(source.height, destination.height),
          width > 0, height > 0, bytesPerPixel > 0,
          width <= SharedTextureRows.byteLimit / bytesPerPixel else { return false }
    let stride = width * bytesPerPixel
    let batch = min(64, height, SharedTextureRows.byteLimit / stride)
    let scratch = UnsafeMutableRawPointer.allocate(byteCount: batch * stride, alignment: 64)
    defer { scratch.deallocate() }
    var row = 0
    while row < height {
        let count = min(height - row, batch)
        let region = MTLRegionMake2D(x, y + row, width, count)
        source.getBytes(scratch, bytesPerRow: stride, bytesPerImage: 0, from: region, mipmapLevel: 0, slice: 0)
        destination.replace(region: region, mipmapLevel: 0, slice: 0, withBytes: scratch,
                            bytesPerRow: stride, bytesPerImage: 0)
        row += count
    }
    return true
}

public func usesSharedTextures(_ device: MTLDevice) -> Bool {
    MetalSharedTexturePolicy.sharedTextures(on: device)
}

public func isSharedTextureIdle(_ texture: MetalTextureResource) -> Bool {
    guard texture.plan.shared, let uses = texture.uses, uses.activeCount != 0 else { return true }
    reapSharedDevice(texture.texture.device)
    return uses.activeCount == 0
}

/// Write an unpublished rectangle while other regions of the same shared page
/// may be sampled. The first partial write can require clearing a whole mip,
/// which is allowed only while the texture has no recorded users.
@discardableResult
public func writeSharedTextureDisjoint(_ texture: MetalTextureResource, mipLevel: UInt32,
                                       origin: GpuOrigin3D, data: [UInt8],
                                       layout: GpuTexelCopyLayout, size: GpuExtent3D) -> Bool {
    let plan = texture.plan
    guard plan.shared, texture.texture.storageMode == .shared else { return false }
    let place = MetalWriteCheck.Place(target: plan.target, usage: plan.usage, mip: mipLevel, origin: origin)
    do {
        guard let write = try MetalWriteCheck.prepareWrite(place: place, size: size, layout: layout, data: data)
        else { return true }
        func replace() throws {
            try MetalDeviceCapabilities.writeTexture(texture.texture, format: plan.target.format, usage: plan.usage,
                                                      mip: mipLevel, origin: origin, size: size, layout: layout, data: data)
        }
        if let tracker = texture.initialization, tracker.hasUninit {
            guard isSharedTextureIdle(texture) else { return false }
            let volume = plan.target.dimension == .d3
            let range = LazyTextureInit.SubresourceRange(baseMip: mipLevel, mips: 1,
                                                         baseLayer: volume ? 0 : origin.z,
                                                         layers: volume ? 1 : size.depthOrArrayLayers)
            let full = write.fullMip && (!volume || (origin.z == 0 &&
                size.depthOrArrayLayers == max(1, plan.target.size.depthOrArrayLayers >> mipLevel)))
            try tracker.stepWith(full ? .writeFull(range) : .writePartial(range)) { effects in
                for case .clearSubresource(let cell) in effects { try texture.zeroShared(cell) }
                try replace()
            }
        } else {
            try replace()
        }
        return true
    } catch { return false }
}

public extension MetalUploadQueue {
    /// Grow a shared atlas even when the original texture does not permit
    /// COPY_SRC. A false return leaves the destination and its tracker intact.
    @discardableResult
    func tryCopySharedTextureRows(from source: MetalTextureResource, to destination: MetalTextureResource,
                                  rows: Int) -> Bool {
        guard source.texture.device === device, destination.texture.device === device,
              source.plan.shared, destination.plan.shared, recordingCount == 0,
              source.plan.target.format == destination.plan.target.format,
              !source.plan.target.compactXr, !destination.plan.target.compactXr,
              !source.plan.target.format.isCompressed,
              let bytes = destination.plan.target.blockCopySize(),
              let target = destination.initialization,
              let plan = SharedTextureRows(source: source.texture, destination: destination.texture,
                                           bytesPerPixel: Int(bytes), rows: rows) else { return false }
        if hasPendingUploads {
            do { try submit() } catch { return false }
        }
        guard isSharedTextureIdle(source), isSharedTextureIdle(destination) else { return false }
        guard retirement.lostReason == nil else { return false }
        let initialized = source.initialization?.isUninit(.init(mip: 0, layer: 0)) != true
        target.stepWith(.writeFull(.single(mip: 0, layer: 0))) { _ in
            plan.transfer(from: source.texture, to: destination.texture, initialized: initialized)
        }
        return true
    }
}
#endif
