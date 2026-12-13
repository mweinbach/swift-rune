import Foundation

/// Two independent byte fingerprints plus the smaller batch key used by the
/// render planner. Only changed blocks need kind, page and image classification.
struct InstanceBlockDigest: Sendable, Equatable {
    var first: UInt64
    var second: UInt64
    var batch: UInt64

    private static let k0: UInt64 = 0x9E37_79B9_7F4A_7C15
    private static let k1: UInt64 = 0xBF58_476D_1CE4_E5B9
    private static let k2: UInt64 = 0x94D0_49BB_1331_11EB
    private static let k3: UInt64 = 0xA076_1D64_78BD_642F

    @inline(__always) private static func mix(_ x: UInt64, _ k: UInt64) -> UInt64 {
        let value = x &* k
        return value ^ (value >> 31)
    }

    @inline(__always) private static func rotate(_ x: UInt64, _ count: Int) -> UInt64 {
        (x << count) | (x >> (64 - count))
    }

    /// Each 16-byte lane contributes four little-endian words, including
    /// signed zeros, NaN payloads and the packed fade/clip tail.
    static func hashBytes(_ items: ArraySlice<RenderInstance>) -> (UInt64, UInt64) {
        items.withUnsafeBytes { hashBytes($0) }
    }

    static func hashBytes(_ bytes: UnsafeRawBufferPointer) -> (UInt64, UInt64) {
        precondition(bytes.count % InstanceBytes.stride == 0)
        let count = UInt64(bytes.count / InstanceBytes.stride)
        var h0 = (count &* k0) ^ 0x243F_6A88_85A3_08D3
        var h1 = (count &* k1) ^ 0x1319_8A2E_0370_7344
        var offset = 0
        while offset < bytes.count {
            let w0 = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
            let w1 = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self))
            h0 = rotate(mix(h0 ^ (w0 &* k2), k0), 27) &+ h1
            h1 = rotate(mix(h1 ^ (w1 &* k3), k1), 31) &+ h0
            offset += 16
        }
        h0 = mix(h0 ^ rotate(h1, 29), k2)
        h1 = mix(h1 ^ rotate(h0, 33), k3)
        return (h0, h1)
    }

    static func hashBatchAndImages(_ items: ArraySlice<RenderInstance>) -> (UInt64, SpanImageScan) {
        var h = (UInt64(items.count) &* k0) ^ 0x517C_C1B7_2722_0A95
        var scan = SpanImageScan.provenNone
        for (offset, item) in items.enumerated() {
            let kind = item.params.y
            var page: UInt32 = 0
            var mode: UInt64 = 0
            if kind == KIND_IMAGE || kind == KIND_GLYPH || kind == KIND_RECT {
                if kind == KIND_IMAGE {
                    scan.observe(offset: offset, instance: item)
                    page = item.params.x.bitPattern
                } else if kind == KIND_GLYPH {
                    page = item.params.z.bitPattern
                }
                mode = RunKind.of(item).batchTag
            }
            let packed = UInt64(kind.bitPattern) | (UInt64(page) << 32)
            h = rotate(mix(h ^ (packed &* k1) ^ (mode &* k2), k0), 19)
        }
        return (mix(h, k2), scan)
    }

    static func blocks(_ instances: [RenderInstance]) -> [Self] {
        let length = InstanceBytes.block
        return stride(from: 0, to: instances.count, by: length).map { start in
            let block = instances[start..<min(start + length, instances.count)]
            let (a, b) = hashBytes(block)
            return Self(first: a, second: b, batch: hashBatchAndImages(block).0)
        }
    }
}

struct InstanceDiffOutcome: Equatable {
    var rebatch = false
    var layerStructureChanged = false
    var invalidateOcclusion = false
    var layersTouched = false
    var firstChanged: Int?

    static func full(changed: Bool, rebatch: Bool) -> Self {
        Self(rebatch: rebatch, layerStructureChanged: true, invalidateOcclusion: changed, layersTouched: true)
    }

    private var complete: Bool {
        rebatch && layerStructureChanged && invalidateOcclusion && layersTouched
    }

    private static func structural(_ item: RenderInstance) -> Bool {
        switch item.primitiveKind {
        case .layer, .layerEnd, .effect, .backdropBlur: true
        default: false
        }
    }

    static func changesLayerStructure(_ old: RenderInstance, _ new: RenderInstance) -> Bool {
        old.params.y.bitPattern != new.params.y.bitPattern && (structural(old) || structural(new))
    }

    /// Only outer scopes are needed. Nested intervals are already accounted for.
    static func scopes(_ instances: [RenderInstance]) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        var depth = 0, start = 0
        for (index, item) in instances.enumerated() {
            if item.params.y == KIND_LAYER {
                if depth == 0 { start = index }
                depth += 1
            } else if item.params.y == KIND_LAYER_END && depth > 0 {
                depth -= 1
                if depth == 0 { result.append(start...index) }
            }
        }
        if depth > 0 { result.append(start...(instances.count - 1)) }
        return result
    }

    static func inScope(_ index: Int, scopes: [ClosedRange<Int>]) -> Bool {
        var lower = 0, upper = scopes.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if scopes[middle].upperBound < index { lower = middle + 1 } else { upper = middle }
        }
        return lower < scopes.count && scopes[lower].lowerBound <= index
    }

    static func changesBatch(_ old: RenderInstance, _ new: RenderInstance, patched: Bool) -> Bool {
        if patched {
            if old.params.y != new.params.y { return true }
            if new.params.y == KIND_IMAGE && old.params.x != new.params.x { return true }
            if new.params.y == KIND_GLYPH && old.params.z != new.params.z { return true }
        } else if unsafeBitCast(old.params, to: SIMD4<UInt32>.self)
                    != unsafeBitCast(new.params, to: SIMD4<UInt32>.self) {
            return true
        }
        if new.params.y == KIND_RECT || new.params.y == KIND_IMAGE || new.params.y == KIND_GLYPH {
            return RunKind.of(old) != RunKind.of(new)
        }
        return false
    }

    /// This scan also feeds the image uploader. Once every damage/batch flag
    /// is known, retain the exact prefix so the renderer only scans the tail.
    mutating func classify(old: [RenderInstance], new: [RenderInstance], range: Range<Int>,
                           scopes: [ClosedRange<Int>], patched: Bool) -> SpanImageScan {
        guard !complete else { return .unknown }
        var scan = SpanImageScan.provenNone
        return old.withUnsafeBytes { a in
            new.withUnsafeBytes { b in
                for index in range {
                    let offset = index - range.lowerBound
                    guard index < old.count else { return scan.truncated(at: offset) }
                    let before = old[index], item = new[index]
                    if !rebatch && Self.changesBatch(before, item, patched: patched) { rebatch = true }
                    if !layerStructureChanged && Self.changesLayerStructure(before, item) { layerStructureChanged = true }
                    if complete { return scan.truncated(at: offset) }
                    scan.observe(offset: offset, instance: item)
                    // Once coverage is invalidated, a flat non-marker can no
                    // longer contribute any new outcome flags. Keep the page
                    // and image classifications above, skip its byte compare.
                    if invalidateOcclusion && (layersTouched || (scopes.isEmpty
                        && before.params.y != KIND_LAYER && before.params.y != KIND_LAYER_END
                        && item.params.y != KIND_LAYER && item.params.y != KIND_LAYER_END)) { continue }
                    if InstanceBytes.same(a, b, index) { continue }
                    if !invalidateOcclusion && !InstanceOcclusion.preservesOcclusion(old: before, new: item) {
                        invalidateOcclusion = true
                    }
                    if !layersTouched && (before.params.y == KIND_LAYER || before.params.y == KIND_LAYER_END
                        || item.params.y == KIND_LAYER || item.params.y == KIND_LAYER_END
                        || Self.inScope(index, scopes: scopes)) {
                        layersTouched = true
                    }
                }
                return scan
            }
        }
    }
}


private extension RunKind {
    /// Rune's block digest uses the Rust RunKind discriminants. Preserve the
    /// Swift raw values exposed before fast and opaque rects were added.
    var batchTag: UInt64 {
        switch self {
        case .rect: 0
        case .rectLarge: 1
        case .rectFast: 2
        case .rectFastLarge: 3
        case .rectOpaqueFlat: 4
        case .rectOpaqueFlatLarge: 5
        case .shadow: 6
        case .atlasGlyph: 7
        case .outlineGlyph: 8
        case .lcdGlyph: 9
        case .lcdOutlineGlyph: 10
        case .fastImage: 11
        case .fastImageLarge: 12
        case .image: 13
        case .imageLarge: 14
        case .triangle: 15
        case .other: 16
        case .unknown: 17
        }
    }
}
