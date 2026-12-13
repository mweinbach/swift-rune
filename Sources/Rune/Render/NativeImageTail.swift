import RuneRef

/// Compressed tails are shared pages. Tile boxes are in texels, but the upload
/// stride is measured in 16-byte blocks, including padding at each tile's edge.
struct NativeImageTail {
    let atlas: RGBA8Atlas
    let meta: TailPageMeta
    let format: BlockFormat
    let srgb: Bool
    let pageID: UInt64
    let generation: UInt64

    init?(_ atlas: RGBA8Atlas, pageID: UInt64, generation: UInt64) {
        guard let meta = atlas.tailMeta, case .block(let format, let srgb, _) = meta,
              format.isValid, Int(meta.size.x) == atlas.width, Int(meta.size.y) == atlas.height
        else { return nil }
        self.atlas = atlas
        self.meta = meta
        self.format = format
        self.srgb = srgb
        self.pageID = pageID
        self.generation = generation
    }

    var bytes: Int { format.levelByteLen(width: meta.size.x, height: meta.size.y) ?? 0 }

    var patches: [BlockTailPatch]? {
        let patches = atlas.blockTailPatches
        let (bw, bh) = format.blockDimensions
        for tile in patches {
            guard tile.width > 0, tile.height > 0, tile.x % bw == 0, tile.y % bh == 0,
                  tile.width % bw == 0, tile.height % bh == 0,
                  tile.width <= meta.size.x, tile.height <= meta.size.y,
                  tile.x <= meta.size.x - tile.width, tile.y <= meta.size.y - tile.height,
                  tile.bytes.count == format.levelByteLen(width: tile.width, height: tile.height)
            else { return nil }
        }
        return patches
    }

    /// A GL compressed level is initialized by one image definition on all
    /// supported GLES versions, including those without immutable texture storage.
    func packedLevel() -> [UInt8]? {
        guard let patches else { return nil }
        let (bw, bh) = format.blockDimensions
        let stride = Int(meta.size.x / bw) * 16
        var level = [UInt8](repeating: 0, count: bytes)
        level.withUnsafeMutableBytes { destination in
            guard let base = destination.baseAddress else { return }
            for patch in patches {
                let x = Int(patch.x / bw) * 16, y = Int(patch.y / bh)
                let row = Int(patch.width / bw) * 16
                patch.bytes.withUnsafeBytes { src in
                    guard let source = src.baseAddress else { return }
                    for i in 0..<Int(patch.height / bh) {
                        (base + x + (y + i) * stride).copyMemory(from: source + i * row, byteCount: row)
                    }
                }
            }
        }
        return level
    }
}
