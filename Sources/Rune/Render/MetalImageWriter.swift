#if canImport(Metal)
import Foundation
import Metal

/// A Metal texture view keeps a single immutable, fully populated mip chain
/// alive. A receiver can retain one level without copying the texture.
final class MetalImageTexture: @unchecked Sendable {
    let storage: MTLTexture
    let view: MTLTexture

    init(storage: MTLTexture, view: MTLTexture) {
        self.storage = storage
        self.view = view
    }
}

final class MetalImageWriter: ImageTextureWriter, @unchecked Sendable {
    let device: MTLDevice
    let features: GpuRequiredFeatures
    let workerCount = 2

    init(device: MTLDevice) {
        self.device = device
        features = MetalCapabilities(device: device, includeCounters: false).features
            .intersection([.textureCompressionBC, .textureCompressionASTC])
    }

    /// Used by Swift's custom decode pool when the client owns the texture.
    static func makeTexture(device: MTLDevice, image: DecodedImage) -> MTLTexture? {
        let writer = MetalImageWriter(device: device)
        let input = ImageTextureInput.decoded(image)
        let texture = writer.upload(input, deviceKey: 0, sourceId: 0, generation: 0,
                                    limit: UInt32(MetalTextureLimits.max2D(on: device)),
                                    shouldContinue: { true })
        guard texture?.plan.levels == 0..<input.mipCount else { return nil }
        return texture?.view(0, as: MetalImageTexture.self)?.storage
    }

    /// Like a new standalone image, a shared tail is a CPU-written sampled
    /// texture. The pool supplies aligned, disjoint regions or recycled slots
    /// proven idle. No blit encoder or wait on an unrelated frame is needed.
    func encodeDeviceTail(_ tile: DeviceTailTile, origin: SIMD2<UInt32>,
                          target: UploadedImageTexture?, worker: Int) -> (any Sendable)? {
        let view: MetalImageTexture
        if let target {
            guard let existing: MetalImageTexture = target.view(0) else { return nil }
            view = existing
        } else {
            guard let format = tile.plan.format.metalPixelFormat else { return nil }
            let size = tile.meta.size
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: Int(size.x), height: Int(size.y), mipmapped: false)
            descriptor.storageMode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
            descriptor.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            texture.label = "rune.image.device_tail"
            let bytes = tile.plan.levelBytes(size)
            let row = tile.plan.block.map { Int(size.x / $0.blockDimensions.width) * 16 } ?? Int(size.x) * 4
            [UInt8](repeating: 0, count: bytes).withUnsafeBytes { data in
                guard let zeros = data.baseAddress else { return }
                texture.replace(region: MTLRegionMake2D(0, 0, Int(size.x), Int(size.y)), mipmapLevel: 0,
                                withBytes: zeros, bytesPerRow: row)
            }
            view = MetalImageTexture(storage: texture, view: texture)
            ImageUploadThreadCounters.increment(\.texturesCreated)
        }
        let region = MTLRegionMake2D(Int(origin.x), Int(origin.y), Int(tile.copySize.x), Int(tile.copySize.y))
        tile.bytes.withUnsafeBytes { data in
            guard let base = data.baseAddress else { return }
            view.storage.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: tile.rowBytes)
        }
        ImageUploadThreadCounters.increment(\.textureWrites)
        return view
    }

    func encodeTail(_ tail: NativeImageTail, plan: ImageTexturePlan) -> (any Sendable)? {
        guard let format = plan.format.metalPixelFormat, let tiles = tail.patches else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: Int(tail.meta.size.x), height: Int(tail.meta.size.y),
            mipmapped: false)
        descriptor.storageMode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.label = "rune.image.tail"
        let bw = tail.format.blockDimensions.width
        for tile in tiles {
            tile.bytes.withUnsafeBytes { source in
                guard let bytes = source.baseAddress else { return }
                texture.replace(region: MTLRegionMake2D(Int(tile.x), Int(tile.y), Int(tile.width),
                                                        Int(tile.height)), mipmapLevel: 0,
                                withBytes: bytes, bytesPerRow: Int(tile.width / bw) * 16)
            }
            ImageUploadThreadCounters.increment(\.textureWrites)
        }
        ImageUploadThreadCounters.increment(\.texturesCreated)
        return MetalImageTexture(storage: texture, view: texture)
    }

    func encode(_ input: ImageTextureInput, plan: ImageTexturePlan, worker: Int?,
                halfWritten: (@Sendable () -> Void)?, shouldContinue: () -> Bool) -> [any Sendable]? {
        guard let format = plan.format.metalPixelFormat, shouldContinue() else { return nil }
        let base = input.dimensions(plan.levels.lowerBound)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: Int(base.x), height: Int(base.y),
            mipmapped: plan.levels.count > 1)
        descriptor.mipmapLevelCount = plan.levels.count
        descriptor.storageMode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
        descriptor.usage = [.shaderRead, .pixelFormatView]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.label = "rune.image.mips"
        var views: [any Sendable] = []
        for (dest, level) in plan.levels.enumerated() {
            guard shouldContinue() else { return nil }
            let wrote: Bool? = input.withLevel(level, plan: plan) { size, bytes in
                guard let ptr = bytes.baseAddress else { return nil }
                let width = Int(size.x), height = Int(size.y)
                let row: Int
                if let block = plan.block {
                    let bw = Int(block.blockDimensions.width)
                    row = ((width - 1) / bw + 1) * 16
                } else { row = width * 4 }
                // Metal accepts partial blocks only along the right or bottom
                // edge. Native uploads always cover the complete mip region.
                let split = halfWritten != nil && dest == 0 && plan.block == nil && height > 1
                let rows = split ? height / 2 : height
                texture.replace(region: MTLRegionMake2D(0, 0, width, rows), mipmapLevel: dest,
                                withBytes: ptr, bytesPerRow: row)
                if split {
                    halfWritten?()
                    guard shouldContinue() else { return nil }
                    texture.replace(region: MTLRegionMake2D(0, rows, width, height - rows),
                                    mipmapLevel: dest, withBytes: ptr.advanced(by: row * rows), bytesPerRow: row)
                }
                ImageUploadThreadCounters.increment(\.textureWrites)
                return true
            }
            guard wrote == true else { return nil }
            if plan.levels.count == 1 {
                views.append(MetalImageTexture(storage: texture, view: texture))
            } else {
                guard let view = texture.makeTextureView(pixelFormat: format, textureType: .type2D,
                          levels: NSRange(location: dest, length: 1),
                          slices: NSRange(location: 0, length: 1)) else { return nil }
                views.append(MetalImageTexture(storage: texture, view: view))
            }
        }
        ImageUploadThreadCounters.increment(\.texturesCreated)
        return views
    }
}

extension MetalRenderer {
    func attachImageWriter(to tracker: GpuDeviceTracker) {
        let writer = MetalImageWriter(device: device)
        let limit = UInt32(MetalTextureLimits.max2D(on: device))
        let key = deviceKey.rawValue
        imageUploadGuard = tracker.imageOwnerForDevice(key, limit: limit, writer: writer)
        uploader.nativeImageBindings = ImageTextureBindings(deviceKey: key, writer: writer, limit: limit)
    }

    func setDisabledCompressionFeatures(_ features: GpuRequiredFeatures) {
        uploader.nativeImageBindings?.setDisabled(features)
        imageUploadGuard?.setDisabled(features)
    }
}
#endif
