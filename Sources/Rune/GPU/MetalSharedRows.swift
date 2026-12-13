#if canImport(Metal)
@preconcurrency import Metal
import RuneStaging

public func usesSharedTextures(_ device: MTLDevice) -> Bool {
    MetalSharedTexturePolicy.sharedTextures(on: device)
}

public func isSharedTextureIdle(_ texture: MetalTextureResource) -> Bool {
    !texture.plan.shared || (texture.uses?.activeCount ?? 0) == 0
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
        if let uses = source.uses, !retirement.waitTextureIdle(uses) { return false }
        if let uses = destination.uses, !retirement.waitTextureIdle(uses) { return false }
        guard retirement.lostReason == nil else { return false }
        let initialized = source.initialization?.isUninit(.init(mip: 0, layer: 0)) != true
        target.stepWith(.writeFull(.single(mip: 0, layer: 0))) { _ in
            plan.transfer(from: source.texture, to: destination.texture, initialized: initialized)
        }
        return true
    }
}
#endif
