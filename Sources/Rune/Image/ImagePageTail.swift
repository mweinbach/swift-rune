import RuneRef

/// Smallest mip levels share a fixed page while high-resolution levels
/// remain independently evictable. Existing slots never move.
public enum TailPageMeta: Hashable, Sendable {
    case rgba8
    case block(format: BlockFormat, srgb: Bool, premultiplied: Bool)

    public var size: SIMD2<UInt32> {
        switch self {
        case .rgba8: return SIMD2(256, 256)
        case .block(let format, _, _):
            let (w, h) = format.blockDimensions
            return SIMD2((512 / w) * w, (512 / h) * h)
        }
    }

    public var bytes: UInt64 {
        let dimensions = size
        switch self {
        case .rgba8: return UInt64(dimensions.x) * UInt64(dimensions.y) * 4
        case .block(let format, _, _):
            return UInt64(format.levelByteLen(width: dimensions.x, height: dimensions.y) ?? 0)
        }
    }

    func aligned(_ width: UInt32, _ height: UInt32) -> SIMD2<UInt32> {
        guard case .block(let format, _, _) = self else { return SIMD2(width, height) }
        let (bw, bh) = format.blockDimensions
        return SIMD2(((width + bw - 1) / bw) * bw, ((height + bh - 1) / bh) * bh)
    }
}

/// One tightly packed, block-aligned upload into a shared compressed page.
public struct BlockTailPatch: Sendable, Equatable {
    public let x, y, width, height: UInt32
    public let bytes: [UInt8]
}

/// These sublevels deliberately retain only their small mip bytes, never
/// the parent chain. They survive CPU release, device loss and head eviction.
final class TailUploadReceipt: @unchecked Sendable {
    private weak var owner: GpuOnlyImage?
    private weak var chain: ImageMipChain?

    init(_ owner: GpuOnlyImage, _ decoded: DecodedImage) {
        self.owner = owner
        chain = decoded.primaryMips
    }

    func finish() {
        guard let owner, let current = owner.snapshot, current.primaryMips === chain else { return }
        owner.releaseCPU(current)
    }
}

struct ImageTailTile: Sendable {
    let rect: SIMD4<UInt32>
    let bytes: [UInt8]
    let maxAlloc: UInt64
    var release: TailUploadReceipt?

    func canUpload(_ meta: TailPageMeta, nativeOK: Bool) -> Bool {
        if case .block = meta, !nativeOK {
            return UInt64(rect.z) * UInt64(rect.w) * 4 <= min(maxAlloc, IMAGE_MAX_ALLOC)
        }
        return true
    }

    func native(_ meta: TailPageMeta) -> BlockTailPatch {
        let padded = meta.aligned(rect.z, rect.w)
        return BlockTailPatch(x: rect.x, y: rect.y, width: padded.x, height: padded.y, bytes: bytes)
    }

    func rgba(_ meta: TailPageMeta, nativeTransfer: Bool) -> [UInt8]? {
        guard case .block(let format, let srgb, _) = meta else { return bytes }
        guard var rgba = try? format.decode(
            width: rect.z, height: rect.w, bytes: bytes, srgb: srgb, maxAlloc: maxAlloc
        ) else { return nil }
        if !nativeTransfer && !srgb {
            for index in stride(from: 0, to: rgba.count, by: 4) {
                for channel in index..<(index + 3) {
                    rgba[channel] = LinearMipGenerator.linearToSrgb(Float(rgba[channel]) / 255)
                }
            }
        }
        return rgba
    }
}

/// The reference painter requests texels lazily. A GPU that accepts the
/// compressed format reads the complete tile set without inflating it.
private final class ImageTailSnapshot: AtlasByteSource {
    let meta: TailPageMeta
    let tiles: [SIMD2<UInt32>: ImageTailTile]
    let shared: SharedTailPageRef?

    init(_ meta: TailPageMeta, tiles: [SIMD2<UInt32>: ImageTailTile], shared: SharedTailPageRef? = nil) {
        self.shared = shared
        self.meta = meta
        self.tiles = tiles
    }

    var byteCount: Int { Int(meta.size.x) * Int(meta.size.y) * 4 }

    var nativePatches: [BlockTailPatch] {
        guard case .block = meta else { return [] }
        return tiles.values.map { $0.native(meta) }
    }

    func makeTexels() -> [UInt8] { read(nativeTransfer: true) }

    func read(nativeTransfer: Bool) -> [UInt8] {
        let size = meta.size
        var result = [UInt8](repeating: 0, count: byteCount)
        result.withUnsafeMutableBytes { dst in
            for tile in tiles.values {
                guard let bytes = tile.rgba(meta, nativeTransfer: nativeTransfer) else { continue }
                let rect = tile.rect
                let stride = Int(size.x) * 4, length = Int(rect.z) * 4
                let start = Int(rect.y) * stride + Int(rect.x) * 4
                bytes.withUnsafeBytes { src in
                    guard let source = src.baseAddress, let target = dst.baseAddress else { return }
                    for y in 0..<Int(rect.w) {
                        (target + start + y * stride).copyMemory(from: source + y * length, byteCount: length)
                    }
                }
            }
        }
        return result
    }
}

extension RGBA8Atlas {
    func finishTailUpload(nativeOK: Bool = false) {
        guard let snapshot = deferredSource as? ImageTailSnapshot else { return }
        for tile in snapshot.tiles.values where tile.canUpload(snapshot.meta, nativeOK: nativeOK) {
            tile.release?.finish()
        }
    }

    var sharedTailRef: SharedTailPageRef? { (deferredSource as? ImageTailSnapshot)?.shared }
    var tailMeta: TailPageMeta? { (deferredSource as? ImageTailSnapshot)?.meta }
    var blockTailPatches: [BlockTailPatch] { (deferredSource as? ImageTailSnapshot)?.nativePatches ?? [] }
}

extension ImagePage {
    public var isSharedTailPage: Bool { sharedTailRef != nil }
    public var isTailPage: Bool { tailMeta != nil }

    public var tailPageBytes: UInt64 {
        guard isActive, !isSharedTailPage, let tailMeta else { return 0 }
        switch tailMeta {
        case .rgba8: return UInt64(width) * UInt64(height) * 4
        case .block(let format, _, _): return UInt64(format.levelByteLen(width: width, height: height) ?? 0)
        }
    }

    var tailAtlas: RGBA8Atlas? {
        guard let tailMeta else { return nil }
        let source = ImageTailSnapshot(tailMeta, tiles: tailTiles, shared: sharedTailRef)
        return RGBA8Atlas(width: Int(width), height: Int(height), source: source)
    }

    func readTailRGBA() -> [UInt8]? {
        guard let tailMeta else { return nil }
        return ImageTailSnapshot(tailMeta, tiles: tailTiles).read(nativeTransfer: false)
    }

    mutating func allocateTail(w: UInt32, h: UInt32) -> (UInt32, UInt32)? {
        guard active, !isSharedTailPage, let tailMeta else { return nil }
        let aligned = tailMeta.aligned(w, h)
        return shelves.allocShelf(w: aligned.x, h: aligned.y, pageWidth: width, pageHeight: height)
    }

    mutating func writeTail(_ tile: ImageTailTile) {
        guard let tailMeta else { return }
        let r = tile.rect
        tailTiles[SIMD2(r.x, r.y)] = tile
        if case .rgba8 = tailMeta {
            write(tile.bytes, x: r.x, y: r.y, w: r.z, h: r.w)
        } else {
            queuePending(PendingPageWrite(x: r.x, y: r.y, w: r.z, h: r.w, bytes: tile.bytes, slot: r))
            let end = r.y + r.w
            dirty = dirty.map { min($0.lowerBound, r.y)..<max($0.upperBound, end) } ?? r.y..<end
        }
    }
}

/// The first small mip is prepared before a worker releases its CPU
/// snapshot. It can therefore be drawn on the first frame after a purge.
struct ImageTailMip: Sendable {
    let generation: UInt64
    let level: Int
    let meta: TailPageMeta
    let width, height: UInt32
    let bytes: [UInt8]
    let maxAlloc: UInt64
    let gamut: ColorGamut

    init?(_ image: DecodedImage, level: Int, generation: UInt64) {
        self.generation = generation
        self.level = level
        gamut = image.gamut
        if let info = image.blockInfo {
            guard let block = image.blockLevel(level) else { return nil }
            meta = .block(format: info.format, srgb: info.srgb, premultiplied: info.premultiplied)
            maxAlloc = info.maxAlloc
            width = block.width
            height = block.height
            bytes = block.bytes
        } else {
            guard let mip = image.primaryMips.level(level) else { return nil }
            meta = .rgba8
            maxAlloc = IMAGE_MAX_ALLOC
            width = mip.width
            height = mip.height
            bytes = Array(mip.rgba)
        }
        guard width > 0 && height > 0 && ImageResidency.isBudgetTailLevel(width, height) else { return nil }
    }

    func tile(x: UInt32, y: UInt32) -> ImageTailTile {
        ImageTailTile(rect: SIMD4(x, y, width, height), bytes: bytes, maxAlloc: maxAlloc)
    }
}
