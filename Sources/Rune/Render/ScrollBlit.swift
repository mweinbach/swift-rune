// crates/rune-render/src/damaged/scroll_blit.rs
#if canImport(Metal)
@preconcurrency import Metal
#endif

public let SCROLL_BACK_MAX_BYTES: UInt64 = 32 << 20
public let SCROLL_BACK_IDLE_FRAMES: UInt32 = 30

extension RetainedDamageSpec {
    static func logicalBytesFor(_ size: (UInt32, UInt32), bytesPerPixel: UInt32) -> UInt64 {
        let pixels = UInt64(size.0) * UInt64(size.1)
        let (count, overflow) = pixels.multipliedReportingOverflow(by: UInt64(bytesPerPixel))
        return overflow ? .max : count
    }
}

public func scrollBlitFits(_ size: (UInt32, UInt32), _ format: GpuTextureFormat) -> Bool {
    size.0 > 0 && size.1 > 0 &&
    RetainedDamageSpec.logicalBytesFor(size, bytesPerPixel: format.blockCopySize() ?? 4) <= SCROLL_BACK_MAX_BYTES
}

#if canImport(Metal)
extension RetainedDamageSpec {
    static func pixelBytes(_ format: MTLPixelFormat) -> UInt32 {
        switch format {
        case .rgba16Float, .rgba16Unorm, .rgba16Snorm, .rg32Float: 8
        case .rgba32Float: 16
        case .r8Unorm: 1
        case .rg8Unorm, .r16Float: 2
        default: 4
        }
    }
}

@_disfavoredOverload
public func scrollBlitFits(_ size: (UInt32, UInt32), _ format: MTLPixelFormat) -> Bool {
    size.0 > 0 && size.1 > 0 &&
    RetainedDamageSpec.logicalBytesFor(size, bytesPerPixel: RetainedDamageSpec.pixelBytes(format)) <= SCROLL_BACK_MAX_BYTES
}
#endif

/// Move a rectangular texel region from the previous retained frame into
/// another surface. Source and destination may overlap in viewport space.
public struct ScrollBlit: Sendable, Equatable, Hashable {
    public var srcX, srcY, dstX, dstY, width, height: UInt32

    public init(srcX: UInt32, srcY: UInt32, dstX: UInt32, dstY: UInt32, width: UInt32, height: UInt32) {
        self.srcX = srcX
        self.srcY = srcY
        self.dstX = dstX
        self.dstY = dstY
        self.width = width
        self.height = height
    }

    public func isValidFor(_ size: (UInt32, UInt32)) -> Bool {
        width > 0 && height > 0 && (srcX != dstX || srcY != dstY)
            && width <= size.0 && height <= size.1
            && max(srcX, dstX) <= size.0 - width && max(srcY, dstY) <= size.1 - height
    }

    public func srcXYWH() -> SIMD4<UInt32> { SIMD4(srcX, srcY, width, height) }
    public func dstXYWH() -> SIMD4<UInt32> { SIMD4(dstX, dstY, width, height) }
    public func srcRectI32() -> SIMD4<Int32> { edges(srcX, srcY) }
    public func dstRectI32() -> SIMD4<Int32> { edges(dstX, dstY) }

    private func edges(_ x: UInt32, _ y: UInt32) -> SIMD4<Int32> {
        SIMD4(Int32(clamping: x), Int32(clamping: y),
              Int32(clamping: UInt64(x) + UInt64(width)), Int32(clamping: UInt64(y) + UInt64(height)))
    }

    public func delta() -> (Int32, Int32) {
        (Int32(clamping: Int64(dstX) - Int64(srcX)), Int32(clamping: Int64(dstY) - Int64(srcY)))
    }

    /// Partitions the omitted area into disjoint horizontal and vertical strips.
    func forEachComplement(_ size: (UInt32, UInt32), _ emit: (SIMD4<UInt32>) -> Void) {
        guard isValidFor(size) else { return }
        let x1 = dstX + width, y1 = dstY + height
        if dstY > 0 { emit(SIMD4(0, 0, size.0, dstY)) }
        if y1 < size.1 { emit(SIMD4(0, y1, size.0, size.1 - y1)) }
        if dstX > 0 { emit(SIMD4(0, dstY, dstX, height)) }
        if x1 < size.0 { emit(SIMD4(x1, dstY, size.0 - x1, height)) }
    }

    public func complementStrips(_ size: (UInt32, UInt32)) -> [SIMD4<UInt32>] {
        var strips: [SIMD4<UInt32>] = []
        strips.reserveCapacity(4)
        forEachComplement(size) { strips.append($0) }
        return strips
    }

    /// Merge the destination with residual draw scissors for the window system.
    /// The scrolled region is copied, so it is never a redraw scissor itself.
    func presentationRects(drawing dirty: [SIMD4<UInt32>]) -> [SIMD4<UInt32>] {
        var regions: [SIMD4<UInt32>] = []
        for r in [dstXYWH()] + dirty {
            let right = UInt32(clamping: UInt64(r.x) + UInt64(r.z))
            let bottom = UInt32(clamping: UInt64(r.y) + UInt64(r.w))
            FrameDamage.addRect(&regions, SIMD4(r.x, r.y, right, bottom))
        }
        return regions.map { SIMD4($0.x, $0.y, $0.z - $0.x, $0.w - $0.y) }
    }

    static func stripCoveredByDirty(_ strip: SIMD4<UInt32>, _ dirty: [SIMD4<UInt32>]) -> Bool {
        let right = UInt32(clamping: UInt64(strip.x) + UInt64(strip.z))
        let bottom = UInt32(clamping: UInt64(strip.y) + UInt64(strip.w))
        return dirty.contains { rect in
            rect.x <= strip.x && rect.y <= strip.y
                && UInt64(rect.x) + UInt64(rect.z) >= UInt64(right)
                && UInt64(rect.y) + UInt64(rect.w) >= UInt64(bottom)
        }
    }
}
