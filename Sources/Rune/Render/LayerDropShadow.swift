import Foundation
import RuneRef

/// The shadow is cast by the painted subtree's alpha, including holes and
/// antialiasing. The box only establishes placement and an initial bound.
public let layerDropShadowParam: Float = 8
public let LAYER_DROP_SHADOW_PARAM = layerDropShadowParam
public let MAX_DROP_SHADOWS = 16
public let MAX_DROP_SHADOW_BLUR_SLOTS = 4
public let MAX_DROP_SHADOW_SIGMA = maxLayerBlurSigma

@inline(__always)
private func shadowFloat(_ x: Float) -> Float { x.isFinite && x != 0 ? x : 0 }

public struct DropShadowEntry: Sendable, Equatable {
    public var offsetPx: SIMD2<Float>
    public var sigmaPx: Float
    public var color: SIMD4<Float>

    public init(offsetPx: SIMD2<Float> = .zero, sigmaPx: Float = 0, color: SIMD4<Float> = .zero) {
        self.offsetPx = offsetPx
        self.sigmaPx = sigmaPx
        self.color = color
    }

    public func sanitized() -> Self? {
        guard color.w.isFinite, color.w > 0 else { return nil }
        return Self(offsetPx: SIMD2(shadowFloat(offsetPx.x), shadowFloat(offsetPx.y)),
                    sigmaPx: min(MAX_DROP_SHADOW_SIGMA, max(0, shadowFloat(sigmaPx))),
                    color: SIMD4(shadowFloat(color.x), shadowFloat(color.y), shadowFloat(color.z), color.w))
    }
}

public struct LayerDropShadowDraw: Sendable, Equatable {
    public var layerInstance: UInt32
    public private(set) var boxRect: SIMD4<Float>
    public let shadows: [DropShadowEntry]
    public var count: UInt8 { UInt8(shadows.count) }
    public let reachPx: SIMD4<Float>
    public let stateHash: UInt64

    public init?(layerInstance: UInt32, boxRect: SIMD4<Float>, raw: [DropShadowEntry]) {
        let box = SIMD4(shadowFloat(boxRect.x), shadowFloat(boxRect.y), shadowFloat(boxRect.z), shadowFloat(boxRect.w))
        var entries: [DropShadowEntry] = []
        var reach = SIMD4<Float>.zero
        for item in raw {
            guard let clean = item.sanitized() else { continue }
            let pad = (3 * clean.sigmaPx).rounded(.up)
            let x = clean.offsetPx.x, y = clean.offsetPx.y
            reach.x = max(reach.x, max(-x, 0) + pad)
            reach.y = max(reach.y, max(-y, 0) + pad)
            reach.z = max(reach.z, max(x, 0) + pad)
            reach.w = max(reach.w, max(y, 0) + pad)
            entries.append(clean)
            if entries.count == MAX_DROP_SHADOWS { break }
        }
        guard !entries.isEmpty else { return nil }
        self.layerInstance = layerInstance
        self.boxRect = box
        self.shadows = entries
        self.reachPx = reach
        // RuneMotion Fx over canonical little-endian f32 words. The absolute
        // translation belongs to the marker, so a pan does not evict a blur.
        var signature: UInt64 = 0
        Self.add(UInt64(box.z.bitPattern), to: &signature)
        Self.add(UInt64(box.w.bitPattern), to: &signature)
        Self.hash(entries, reach: reach, into: &signature)
        self.stateHash = signature
    }

    private static func add(_ word: UInt64, to hash: inout UInt64) {
        hash = ((hash << 5 | hash >> 59) ^ word) &* 0x517c_c1b7_2722_0a95
    }

    private static func hash(_ entries: [DropShadowEntry], reach: SIMD4<Float>, into hash: inout UInt64) {
        add(UInt64(entries.count), to: &hash)
        for entry in entries {
            add(UInt64(entry.offsetPx.x.bitPattern), to: &hash)
            add(UInt64(entry.offsetPx.y.bitPattern), to: &hash)
            add(UInt64(entry.sigmaPx.bitPattern), to: &hash)
            for i in 0..<4 { add(UInt64(entry.color[i].bitPattern), to: &hash) }
        }
        for i in 0..<4 { add(UInt64(reach[i].bitPattern), to: &hash) }
    }

    func hashRelative(to origin: SIMD2<Float>, into hash: inout UInt64) {
        let local = boxRect - SIMD4(origin.x, origin.y, 0, 0)
        for i in 0..<4 {
            let v = (local[i] * 64).rounded()
            let q: Int64 = v.isNaN ? 0 : v >= Float(Int64.max) ? .max : v <= Float(Int64.min) ? .min : Int64(v)
            Self.add(UInt64(bitPattern: q), to: &hash)
        }
        Self.hash(shadows, reach: reachPx, into: &hash)
    }

    public func entries() -> [DropShadowEntry] { shadows }

    /// The layer's translation is excluded from stateHash. After retained
    /// composition the surviving marker is authoritative, even when another
    /// draw at a different origin had the very same hash and was discarded.
    mutating func rebase(to index: UInt32, marker: RenderInstance) {
        layerInstance = index
        boxRect.x = shadowFloat(marker.rect.x)
        boxRect.y = shadowFloat(marker.rect.y)
    }

    public mutating func translate(dx: Float, dy: Float) {
        boxRect.x = shadowFloat(boxRect.x + dx)
        boxRect.y = shadowFloat(boxRect.y + dy)
    }

    public mutating func shiftInstances(from at: UInt32, by delta: UInt32) {
        if layerInstance >= at { layerInstance += min(UInt32.max - layerInstance, delta) }
    }

    public func resolveSigmaSlots() -> (sigmas: [Float], distinct: Int, map: [Int8]) {
        var sigmas = [Float](repeating: 0, count: MAX_DROP_SHADOWS)
        var map = [Int8](repeating: -1, count: MAX_DROP_SHADOWS)
        var distinct = 0
        for (i, sh) in shadows.enumerated() where sh.sigmaPx > 0 {
            if let match = sigmas[..<distinct].firstIndex(of: sh.sigmaPx) {
                map[i] = Int8(match)
            } else {
                sigmas[distinct] = sh.sigmaPx
                map[i] = Int8(distinct)
                distinct += 1
            }
        }
        return (sigmas, distinct, map)
    }

    /// Four entries per record keep the existing GL and web filter stride.
    /// Every active entry is emitted even when every sigma is unique.
    func records(content: SIMD4<Float>? = nil) -> [[SIMD4<Float>]] {
        stride(from: 0, to: shadows.count, by: MAX_DROP_SHADOW_BLUR_SLOTS).map { i in
            let end = min(shadows.count, i + MAX_DROP_SHADOW_BLUR_SLOTS)
            var rows = [reachPx, SIMD4(Float(i), Float(end - i), Float(shadows.count), 0)]
            for entry in shadows[i..<end] {
                rows.append(SIMD4(entry.offsetPx.x, entry.offsetPx.y, entry.sigmaPx, 0))
                rows.append(entry.color)
            }
            if i == 0, let content {
                // The unused fourth component of each geometry vector
                // carries an edge. Preserve the 42-word filter packet ABI.
                while rows.count < 10 { rows.append(.zero) }
                rows[1].w = 1
                for lane in 0..<4 { rows[2 + 2 * lane].w = content[lane] }
            }
            return rows
        }
    }
}

public func dropShadowBlurDimensions(contentSize: SIMD2<UInt32>, sigma: Float)
    -> (pad: Float, padded: SIMD2<Float>, reduced: SIMD2<Float>) {
    let sigma = min(MAX_DROP_SHADOW_SIGMA, max(0.001, shadowFloat(sigma)))
    let pad = (3 * sigma).rounded(.up)
    let padded = SIMD2(Float(max(1, contentSize.x)), Float(max(1, contentSize.y))) + 2 * pad
    let reduced = padded / min(8, max(1, sigma / 3))
    return (pad, padded, SIMD2(reduced.x.rounded(.up), reduced.y.rounded(.up)))
}
