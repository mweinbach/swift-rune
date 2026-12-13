// crates/rune-render/src/fill.rs
#if canImport(Metal)
import Metal
#endif
#if canImport(CRuneGL)
import CRuneGL
#endif

/// Byte differences between the resident analytic glyph masks and their
/// software rasterization. Counts exclude any glyph that has not been filled.
public struct FillDrift: Sendable, Equatable {
    public private(set) var masks = 0
    public private(set) var texels: UInt64 = 0
    /// Numbers of texels off by one, two and at least three intensity levels.
    public private(set) var offBy = SIMD3<UInt64>.zero
    public private(set) var max: UInt8 = 0

    public init() {}

    struct Page {
        let width: Int
        let height: Int
        let bytes: [UInt8]
    }

    static func measure(
        _ masks: [(page: Int, rect: SIMD4<UInt32>, bytes: [UInt8])],
        read: (Int) throws -> Page?
    ) throws -> FillDrift {
        var result = FillDrift()
        let pages = Dictionary(grouping: masks, by: \.page)
        for index in pages.keys.sorted() {
            guard let page = try read(index) else { continue }
            guard page.width > 0, page.height > 0, page.height <= page.bytes.count / page.width else {
                throw OffscreenRenderError.capture("Invalid glyph page readback")
            }
            for mask in pages[index] ?? [] {
                guard let x = Int(exactly: mask.rect.x), let y = Int(exactly: mask.rect.y),
                      let w = Int(exactly: mask.rect.z), let h = Int(exactly: mask.rect.w),
                      w <= page.width - x, h <= page.height - y, mask.bytes.count == w * h else {
                    throw OffscreenRenderError.capture("Mask is outside the resident glyph page")
                }
                result.masks += 1
                result.texels += UInt64(mask.bytes.count)
                for row in 0..<h {
                    let source = row * w
                    let resident = (row + y) * page.width + x
                    for column in 0..<w {
                        let cpu = Int(mask.bytes[source + column])
                        let gpu = Int(page.bytes[resident + column])
                        let delta = abs(gpu - cpu)
                        if delta > 0 {
                            result.offBy[min(delta, 3) - 1] += 1
                            result.max = Swift.max(result.max, UInt8(delta))
                        }
                    }
                }
            }
        }
        return result
    }
}

#if canImport(CRuneGL)
extension PortableGLRenderer {
    func fillDrift(_ atlas: GlyphAtlas) throws -> FillDrift {
        guard let handle, !gpuTracker.isLost else { throw RenderError("No live GL device for glyph readback") }
        return try FillDrift.measure(atlas.gpuFills()) { page in
            var width: Int32 = 0, height: Int32 = 0
            let status = rune_gl_read_glyph_page(handle, resolver, page, &width, &height, nil, 0)
            if status == 0 { return nil }
            guard status > 0, width > 0, height > 0, Int(height) <= Int.max / Int(width) else {
                throw RenderError("Invalid GL glyph page")
            }
            var bytes = [UInt8](repeating: 0, count: Int(width) * Int(height))
            let read = bytes.withUnsafeMutableBufferPointer { data in
                rune_gl_read_glyph_page(handle, resolver, page, &width, &height, data.baseAddress, data.count)
            }
            guard read > 0 else { throw RenderError("GL glyph page readback failed") }
            return FillDrift.Page(width: Int(width), height: Int(height), bytes: bytes)
        }
    }
}
#endif

#if canImport(Metal)
extension MetalRenderer {
    /// Wait for previous draws on the renderer queue before inspecting its
    /// private R8 atlas. Only pages with completed mask placements are copied.
    public func fillDrift(_ atlas: GlyphAtlas) throws -> FillDrift {
        try FillDrift.measure(atlas.gpuFills()) { page in
            guard uploader.glyphTextures.indices.contains(page) else { return nil }
            let texture = uploader.glyphTextures[page]
            let stride = (texture.width + 255) & ~255
            guard texture.pixelFormat == .r8Unorm,
                  let buffer = device.makeBuffer(length: stride * texture.height, options: .storageModeShared),
                  let command = commandQueue.makeCommandBuffer(),
                  let copy = command.makeRuneBlitCommandEncoder() else {
                throw OffscreenRenderError.capture("Cannot prepare Metal glyph page readback")
            }
            copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: stride,
                      destinationBytesPerImage: stride * texture.height)
            copy.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            guard command.status == .completed else {
                throw OffscreenRenderError.capture("Metal glyph page readback did not complete")
            }
            var bytes = [UInt8](repeating: 0, count: texture.width * texture.height)
            bytes.withUnsafeMutableBytes { output in
                for row in 0..<texture.height {
                    output.baseAddress!.advanced(by: row * texture.width).copyMemory(
                        from: buffer.contents().advanced(by: row * stride), byteCount: texture.width
                    )
                }
            }
            return FillDrift.Page(width: texture.width, height: texture.height, bytes: bytes)
        }
    }
}
#endif

extension OffscreenGPURenderer {
    /// This diagnostic blocks until the GPU has finished filling the atlas.
    public func fillDrift(_ atlas: GlyphAtlas) throws -> FillDrift {
        #if canImport(Metal)
        return try metal.fillDrift(atlas)
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        return try gl.fillDrift(atlas)
        #else
        throw OffscreenRenderError.unavailable("No native GPU glyph readback")
        #endif
    }
}
