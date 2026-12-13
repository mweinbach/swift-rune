import Foundation
import RuneRef

/// A retained snapshot of all RGBA mips while a renderer uploads one image.
public struct StandaloneUpload: Sendable {
    let decoded: DecodedImage
    let gpuOnly: GpuOnlyImage?

    public var size: SIMD2<UInt32> { SIMD2(decoded.width, decoded.height) }
    public var mipCount: Int { decoded.mipCount }

    public func mip(_ level: Int) -> (width: UInt32, height: UInt32, bytes: [UInt8])? {
        decoded.withMip(level) { ($0, $1, Array($2)) }
    }

    public func withMip<R>(_ level: Int, _ body: (UInt32, UInt32, Data) throws -> R) rethrows -> R? {
        try decoded.withMip(level, body)
    }
}

/// A draw refers to one mip, but all views of the image generation can be
/// satisfied by a single texture on each device. Each pending CPU lease is
/// released independently by its upload receipt.
public final class ImageTextureSource: @unchecked Sendable {
    public let blockMeta: BlockPageMeta?
    public let standaloneMeta: StandalonePageMeta?
    public let size: SIMD2<UInt32>
    public let sourceId: UInt64
    public let generation: UInt64
    public let gpuAllocID: UInt64
    public let atlasID: UInt64?
    public let budgetScope: UInt64?
    public let level: Int
    public let gamut: ColorGamut
    public let opaque: Bool
    public var linear: Bool { blockMeta?.srgb == false }
    public var premultiplied: Bool { blockMeta?.premultiplied ?? true }

    private weak var pixels: Pixels?
    private let gpuOnly: GpuOnlyImage?
    private let retained: DecodedImage?
    private let lock = NSLock()
    private var pending: DecodedImage?
    private var uploaded: Bool

    init(pixels: Pixels, sample: PixelsPresentation, meta: GpuOnlyMeta,
         level: Int, size: SIMD2<UInt32>, preuploaded: Bool,
         residency: ImageAtlasResidency? = nil) {
        atlasID = residency?.id
        budgetScope = residency?.scope
        self.pixels = pixels
        gpuOnly = sample.gpuOnly
        retained = sample.gpuOnly == nil ? sample.still : nil
        pending = sample.gpuOnly == nil || preuploaded ? nil : sample.still
        uploaded = preuploaded
        sourceId = pixels.id
        generation = sample.generation
        gpuAllocID = residency.map {
            ImageResidency.headAllocationID(scope: $0.scope, sourceID: pixels.id, generation: sample.generation)
        } ?? 0
        gamut = meta.gamut
        opaque = sample.opaque
        self.level = level
        self.size = size
        let mipCount = residency == nil ? meta.mipCount :
            ImageResidency.headMipCount(baseSize: meta.size, mipCount: meta.mipCount)
        if var info = meta.block {
            if mipCount != meta.mipCount {
                let sizeBytes = ImageResidency.blockHeadBytes(
                    format: info.format, baseSize: meta.size, mipCount: meta.mipCount
                )
                info = BlockUploadInfo(
                    format: info.format, srgb: info.srgb, premultiplied: info.premultiplied,
                    baseSize: info.baseSize, mipCount: UInt32(mipCount),
                    totalBlockBytes: Int(clamping: sizeBytes), maxAlloc: info.maxAlloc
                )
            }
            blockMeta = BlockPageMeta(
                sourceId: pixels.id, mipLevel: UInt32(level), gamut: meta.gamut,
                levelBytes: info.format.levelByteLen(width: size.x, height: size.y) ?? 0,
                generation: sample.generation, gpuAllocID: gpuAllocID, info: info
            )
            standaloneMeta = nil
        } else {
            blockMeta = nil
            standaloneMeta = StandalonePageMeta(
                sourceId: pixels.id, baseSize: meta.size, mipLevel: UInt32(level),
                mipCount: UInt32(mipCount), gamut: meta.gamut, generation: sample.generation,
                gpuAllocID: gpuAllocID, levelBytes: Int(size.x) * Int(size.y) * 4
            )
        }
    }

    var isUploaded: Bool { lock.withLock { uploaded } }
    var hasCPU: Bool { decoded != nil }
    func noteHandoverUpload() { lock.withLock { uploaded = true } }
    func invalidate() { lock.withLock { uploaded = false } }
    var hasPending: Bool { lock.withLock { pending != nil } }

    private var decoded: DecodedImage? {
        if let retained { return retained }
        if let queued = lock.withLock({ pending }) { return queued }
        guard let gpuOnly, let pixels, pixels.generation == generation else { return nil }
        return gpuOnly.snapshot
    }

    public func gpuHandle(deviceKey: UInt64) -> GpuImageHandle? {
        pixels?.imageState?.gpu.handle(deviceKey: deviceKey, generation: generation)
    }

    @discardableResult
    public func requestUpload(deviceKey: UInt64) -> Bool {
        guard let pixels, let state = pixels.imageState, pixels.generation == generation else { return false }
        return state.dispatchGpuUpload(pixels: pixels, targetDevice: deviceKey)
    }

    public func requestReload() {
        guard let gpuOnly, gpuOnly.snapshot == nil, pixels?.generation == generation else { return }
        gpuOnly.requestReload()
    }

    public func takeStandaloneUpload() -> StandaloneUpload? {
        guard standaloneMeta != nil, let image = decoded, image.primaryMips.count > 0 else { return nil }
        return StandaloneUpload(decoded: image, gpuOnly: gpuOnly)
    }

    public func takeBlockUpload() -> BlockUpload? {
        guard blockMeta != nil, let image = decoded, image.blocks != nil else { return nil }
        return BlockUpload(decoded: image, gpuOnly: gpuOnly)
    }

    public func finishStandaloneUpload(_ upload: StandaloneUpload) {
        finish(upload.decoded, owner: upload.gpuOnly)
    }

    public func finishBlockUpload(_ upload: BlockUpload) {
        finish(upload.decoded, owner: upload.gpuOnly)
    }

    private func finish(_ decoded: DecodedImage, owner: GpuOnlyImage?) {
        guard owner === gpuOnly else { return }
        lock.withLock {
            uploaded = true
            if pending?.primaryMips === decoded.primaryMips { pending = nil }
        }
        owner?.releaseCPU(decoded)
    }

    /// A previously uploaded sibling or a renderer cache hit may acknowledge this
    /// page without taking a snapshot. Only release bytes actually queued here.
    public func markUploaded() {
        let held = lock.withLock {
            uploaded = true
            defer { pending = nil }
            return pending
        }
        if let held { gpuOnly?.releaseCPU(held) }
    }

    internal var canReadback: Bool {
        guard let block = blockMeta else { return true }
        return UInt64(size.x) * UInt64(size.y) * 4 <= block.info.maxAlloc
    }

    /// Public atlas readback expects the sRGB transfer curve. Renderer-side
    /// fallback textures retain linear UNORM when their instance has the linear flag.
    func readRGBA(nativeTransfer: Bool) -> [UInt8] {
        guard canReadback else { return [] }
        guard let image = decoded else {
            requestReload()
            return [UInt8](repeating: 0, count: byteCount)
        }
        if let blocks = image.blocks {
            guard var raw = try? blocks.decodeRaw(level), raw.width == size.x, raw.height == size.y else { return [] }
            if !nativeTransfer && linear {
                for i in stride(from: 0, to: raw.bytes.count, by: 4) {
                    for c in i..<(i + 3) {
                        raw.bytes[c] = LinearMipGenerator.linearToSrgb(Float(raw.bytes[c]) / 255)
                    }
                }
            }
            return raw.bytes
        }
        guard let mip = image.primaryMips.level(level), mip.width == size.x, mip.height == size.y else { return [] }
        return Array(mip.rgba)
    }
}

extension ImageTextureSource: AtlasByteSource {
    // A compressed texture can fit its caller's budget when the dense fallback
    // would not. Only a backend that can consume the blocks can draw it then.
    package var byteCount: Int { canReadback ? Int(size.x) * Int(size.y) * 4 : 4 }

    package func makeTexels() -> [UInt8] {
        let bytes = readRGBA(nativeTransfer: true)
        return bytes.count == byteCount ? bytes : [UInt8](repeating: 0, count: byteCount)
    }

    var atlas: RGBA8Atlas {
        RGBA8Atlas(width: canReadback ? Int(size.x) : 1, height: canReadback ? Int(size.y) : 1, source: self)
    }
}

extension RGBA8Atlas {
    var imageTextureSource: ImageTextureSource? { deferredSource as? ImageTextureSource }
    var blockMeta: BlockPageMeta? { imageTextureSource?.blockMeta }
    var standaloneMeta: StandalonePageMeta? { imageTextureSource?.standaloneMeta }
}

extension PixelsPresentation {
    enum Dedicated {
        case shelf
        case pending
        case texture(ImageTextureSource)
    }

    /// Pick once from the complete sample so the worker, atlas and renderer all
    /// observe the same generation. A synchronous uploader can publish in enqueue.
    func dedicatedTexture(
        for pixels: Pixels, drawnSize: SIMD2<Float>, filter: ImageFilter, limit: UInt32,
        device: UInt64?, dedicateReleasable: Bool = false,
        existing: (_ level: Int) -> ImageTextureSource?, uploadedSibling: () -> Bool
    ) -> Dedicated {
        guard !animated, let meta = still.map(GpuOnlyMeta.init) ?? gpuOnly?.meta, meta.mipCount > 0 else { return .shelf }
        let state = pixels.imageState
        func live() -> Bool {
            guard let slot = state?.gpu else { return false }
            if let device { return slot.handle(deviceKey: device, generation: generation) != nil }
            return slot.anyLiveHandle(generation: generation) != nil
        }
        let resident = live()
        guard meta.block != nil || resident || isStandaloneSize(width, height)
                || (dedicateReleasable && gpuOnly != nil) else { return .shelf }
        let level = meta.level(for: drawnSize, filter: filter, limit: limit)
        let size = SIMD2(max(1, meta.size.x >> level), max(1, meta.size.y >> level))
        guard size.x <= limit, size.y <= limit else { return .pending }
        if let shown = existing(level), shown.budgetScope == nil, shown.generation == generation, shown.size == size,
           shown.sourceId == pixels.id, shown.blockMeta?.info == meta.block {
            return .texture(shown)
        }
        var preuploaded = resident
        if !preuploaded && (device != nil || still == nil) {
            preuploaded = uploadedSibling()
            if !preuploaded, let device, let state,
               state.dispatchGpuUpload(pixels: pixels, targetDevice: device) {
                guard live() else { return .pending }
                preuploaded = true
            }
        }
        if !preuploaded && still == nil {
            if let device { state?.gpu.notePendingReload(device) }
            gpuOnly?.requestReload()
            return .pending
        }
        return .texture(ImageTextureSource(pixels: pixels, sample: self, meta: meta,
                                           level: level, size: size, preuploaded: preuploaded))
    }
}
