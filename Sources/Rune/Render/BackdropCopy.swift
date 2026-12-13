import Foundation

extension BackdropBlurSchedule {
    /// The 13-tap downsample operates on unclamped linear values, preserving
    /// negative wide-gamut channels and highlights above SDR white.
    public static func jimenezDown13(_ taps: [SIMD4<Float>]) -> SIMD4<Float> {
        precondition(taps.count == 13)
        let inner = (taps[3] + taps[4] + taps[8] + taps[9]) * 0.125
        let tl = (taps[0] + taps[1] + taps[6] + taps[5]) * 0.03125
        let tr = (taps[1] + taps[2] + taps[7] + taps[6]) * 0.03125
        let bl = (taps[5] + taps[6] + taps[11] + taps[10]) * 0.03125
        let br = (taps[6] + taps[7] + taps[12] + taps[11]) * 0.03125
        return inner + tl + tr + bl + br
    }

    public struct CopyRect: Equatable, Sendable {
        public var source: SIMD2<UInt32>
        public var destination: SIMD2<UInt32>
        public var size: SIMD2<UInt32>
        public var area: UInt64 { UInt64(size.x) * UInt64(size.y) }

        public init(source: SIMD2<UInt32>, destination: SIMD2<UInt32>, size: SIMD2<UInt32>) {
            self.source = source
            self.destination = destination
            self.size = size
        }

        public init(srcX: UInt32, srcY: UInt32, dstX: UInt32, dstY: UInt32, w: UInt32, h: UInt32) {
            self.init(source: SIMD2(srcX, srcY), destination: SIMD2(dstX, dstY), size: SIMD2(w, h))
        }

        public var srcX: UInt32 { get { source.x } set { source.x = newValue } }
        public var srcY: UInt32 { get { source.y } set { source.y = newValue } }
        public var dstX: UInt32 { get { destination.x } set { destination.x = newValue } }
        public var dstY: UInt32 { get { destination.y } set { destination.y = newValue } }
        public var w: UInt32 { get { size.x } set { size.x = newValue } }
        public var h: UInt32 { get { size.y } set { size.y = newValue } }

        public func packOffset() -> UInt32? { packedOffset }

        public var texelOffset: SIMD2<Int32>? {
            guard let x = Int32(exactly: Int64(source.x) - Int64(destination.x)),
                  let y = Int32(exactly: Int64(source.y) - Int64(destination.y)) else { return nil }
            return [x, y]
        }

        public var packedOffset: UInt32? {
            texelOffset.flatMap(BackdropBlurSchedule.packTexelOffset)
        }

        public func union(_ other: Self) -> Self {
            let src = SIMD2(min(source.x, other.source.x), min(source.y, other.source.y))
            let dst = SIMD2(min(destination.x, other.destination.x), min(destination.y, other.destination.y))
            func span(_ axis: Int) -> UInt32 {
                let far = max(UInt64(source[axis]) + UInt64(size[axis]),
                              UInt64(other.source[axis]) + UInt64(other.size[axis]))
                return UInt32(clamping: far - UInt64(src[axis]))
            }
            return Self(source: src, destination: dst, size: SIMD2(span(0), span(1)))
        }
    }

    public static func clampCopyRect(_ edges: SIMD4<Float>, origin: SIMD2<Float>, source: SIMD2<UInt32>,
                                     copyOrigin: SIMD2<UInt32>, copySize: SIMD2<UInt32>) -> CopyRect? {
        guard FrameDamage.finite(edges), origin.x.isFinite, origin.y.isFinite else { return nil }
        var rect = CopyRect(source: .zero, destination: .zero, size: .zero)
        for axis in 0..<2 {
            let lo = max(floor(Double(edges[axis])), ceil(Double(origin[axis])), Double(copyOrigin[axis]))
            let hi = min(ceil(Double(edges[axis + 2])), Double(origin[axis]) + Double(source[axis]),
                         Double(copyOrigin[axis]) + Double(copySize[axis]))
            guard hi - lo >= 1, let size = UInt32(exactly: floor(hi - lo)),
                  let start = UInt32(exactly: lo - ceil(Double(origin[axis]))),
                  let dst = UInt32(exactly: lo - Double(copyOrigin[axis])) else { return nil }
            rect.source[axis] = start
            rect.destination[axis] = dst
            rect.size[axis] = size
        }
        return rect
    }
}

/// A missing adapter uses the platform default, as during startup before device selection.
public func shouldPreferBackdropBlit(_ backend: GpuBackend?, baseVertex: Bool = true) -> Bool {
    if let backend { return backend == .metal && baseVertex }
    #if canImport(Metal)
    return true
    #else
    return false
    #endif
}

/// A render-pass copy lets a Metal drawable stay on the tile render path.
/// Other devices use native texture copies when their attachment allows it.
public enum BackdropCopyPath: Sendable, Equatable {
    case copyTexture
    case renderPassBlit

    public static func select(usage: GpuTextureUsage, backend: GpuBackend, blitReady: Bool) -> Self? {
        if shouldPreferBackdropBlit(backend), blitReady, usage.contains(.textureBinding) { return .renderPassBlit }
        return usage.contains(.copySrc) ? .copyTexture : nil
    }

    static func supportsBlit(_ format: GpuTextureFormat) -> Bool {
        switch format.formatClass {
        case .depthStencil, .int32Single, .intColor, .rgb10a2Uint, .unmappedOther: return false
        default: return true
        }
    }

    static func sampleable(_ source: MetalWriteCheck.Target, view: GpuTextureFormat) -> Bool {
        source.dimension == .d2 && source.samples == 1 && source.size.depthOrArrayLayers == 1 &&
            source.mips >= 1 && source.format.removingSrgbSuffix() == view.removingSrgbSuffix()
    }
}

extension BackdropBlurSchedule {
    /// Packs a signed texel delta into firstInstance. The largest possible
    /// word cannot name a one-instance range with a representable upper end.
    static func packTexelOffset(_ delta: SIMD2<Int32>) -> UInt32? {
        guard let x = UInt16(exactly: Int64(delta.x) + 32_768),
              let y = UInt16(exactly: Int64(delta.y) + 32_768) else { return nil }
        let word = UInt32(y) << 16 | UInt32(x)
        return word == .max ? nil : word
    }

    static func unpackTexelOffset(_ packed: UInt32) -> SIMD2<Int32> {
        [Int32(packed & 0xffff) - 32_768, Int32(packed >> 16) - 32_768]
    }

    enum CopyPlan: Equatable, Sendable {
        case empty
        case single(CopyRect)
        case many([CopyRect])

        var allOffsetsPackable: Bool {
            switch self {
            case .empty: true
            case let .single(rect): rect.packedOffset != nil
            case let .many(rects): rects.allSatisfy { $0.packedOffset != nil }
            }
        }

        /// Clearing an isolated layer prevents stale pixels from showing
        /// through. A partial root copy must leave untouched regions intact.
        func clearsDestination(inLayer: Bool, size: SIMD2<UInt32>) -> Bool {
            if inLayer { return true }
            guard case let .single(rect) = self else { return false }
            return rect.destination == .zero && rect.size == size
        }

        func forEach(_ encode: (CopyRect) -> Void) {
            switch self {
            case .empty: break
            case let .single(rect): encode(rect)
            case let .many(rects): rects.forEach(encode)
            }
        }
    }

    /// Coalesce compact groups into a single copy. Far-apart regions keep
    /// separate scissors to avoid reading the otherwise unused area between.
    static func planCopy(_ areas: [SIMD4<Float>]?, origin: SIMD2<Float>, source: SIMD2<UInt32>,
                         copyOrigin: SIMD2<UInt32>, copySize: SIMD2<UInt32>) -> CopyPlan {
        guard origin.x.isFinite && origin.y.isFinite else { return .empty }
        guard let areas else {
            var rect = CopyRect(source: .zero, destination: .zero, size: .zero)
            for axis in 0..<2 {
                guard let src = UInt32(exactly: max(0, -origin[axis]).rounded(.towardZero)),
                      let dst = UInt32(exactly: max(0, origin[axis]).rounded(.towardZero)),
                      src < source[axis], dst < copySize[axis] else { return .empty }
                rect.source[axis] = src
                rect.destination[axis] = dst
                rect.size[axis] = min(source[axis] - src, copySize[axis] - dst)
            }
            return .single(rect)
        }
        let rects = areas.compactMap {
            clampCopyRect($0, origin: origin, source: source, copyOrigin: copyOrigin, copySize: copySize)
        }
        guard var bounds = rects.first else { return .empty }
        var sum = bounds.area
        for rect in rects.dropFirst() {
            let addition = sum.addingReportingOverflow(rect.area)
            sum = addition.overflow ? .max : addition.partialValue
            bounds = bounds.union(rect)
        }
        return sum > UInt64.max / 2 || bounds.area <= 2 * sum ? .single(bounds) : .many(rects)
    }
}
