import Foundation

/// A paint operation that cannot be resolved without its own render target,
/// texture or external shader.
public enum UnsupportedReason: String, Sendable, Codable {
    case image
    case backdropBlur = "backdrop_blur"
    case layerBlur = "layer_blur"
    case customShader = "custom_shader"
    case isolatedLayer = "isolated_layer"
    case transformedLayer = "transformed_layer"
    case conicGradient = "conic_gradient"
    case invalidAtlas = "invalid_atlas"
    case layerDepthExceeded = "layer_depth_exceeded"
    case unbalancedLayer = "unbalanced_layer"
    case nonFinitePrimitive = "non_finite_primitive"
    case unknownKind = "unknown_kind"
}

public struct UnsupportedHit: Sendable, Equatable, Codable {
    public let index: Int
    public let node: UInt32
    public let source: String
    public let kind: UInt32
    public let reason: UnsupportedReason
}

public struct PixelContribution: Sendable, Equatable, Codable {
    public let index: Int
    public let node: UInt32
    public let source: String
    public let kind: UInt32
    public let premulRGBA: [Float]
    public let alpha: Float
    public let opaque: Bool

    enum CodingKeys: String, CodingKey {
        case index, node, source, kind, alpha, opaque
        case premulRGBA = "premul_rgba"
    }
}

/// A bounded, back-to-front history of draws at one pixel. When incomplete,
/// resolvedRGBA includes only the supported fragments and the clear color.
public struct PixelAttribution: Sendable, Equatable, Codable {
    public static let defaultMaxContributors = 32
    public static let maxContributorsLimit = 256
    public static let maxUnsupportedHits = 64

    public let x, y: UInt32
    public let inBounds: Bool
    public let complete: Bool
    public let resolvedRGBA: [UInt8]
    public let lastContributor: PixelContribution?
    public let translucentTop: Bool
    public let totalContributors: Int
    public let contributors: [PixelContribution]
    public let contributorsTruncated: Bool
    public let droppedContributors: Int
    public let unsupported: [UnsupportedHit]
    public let totalUnsupported: Int
    public let unsupportedTruncated: Bool

    enum CodingKeys: String, CodingKey {
        case x, y, complete, contributors, unsupported
        case inBounds = "in_bounds"
        case resolvedRGBA = "resolved_rgba"
        case lastContributor = "last_contributor"
        case translucentTop = "translucent_top"
        case totalContributors = "total_contributors"
        case contributorsTruncated = "contributors_truncated"
        case droppedContributors = "dropped_contributors"
        case totalUnsupported = "total_unsupported"
        case unsupportedTruncated = "unsupported_truncated"
    }

    public func encode(to encoder: any Encoder) throws {
        var out = encoder.container(keyedBy: CodingKeys.self)
        try out.encode(x, forKey: .x)
        try out.encode(y, forKey: .y)
        try out.encode(inBounds, forKey: .inBounds)
        try out.encode(complete, forKey: .complete)
        try out.encode(resolvedRGBA, forKey: .resolvedRGBA)
        // Serde represents an absent owner explicitly as null.
        try out.encode(lastContributor, forKey: .lastContributor)
        try out.encode(translucentTop, forKey: .translucentTop)
        try out.encode(totalContributors, forKey: .totalContributors)
        try out.encode(contributors, forKey: .contributors)
        try out.encode(contributorsTruncated, forKey: .contributorsTruncated)
        try out.encode(droppedContributors, forKey: .droppedContributors)
        try out.encode(unsupported, forKey: .unsupported)
        try out.encode(totalUnsupported, forKey: .totalUnsupported)
        try out.encode(unsupportedTruncated, forKey: .unsupportedTruncated)
    }
}

/// A bounded ring keeps the front of the paint stack, even for very large scenes.
private struct PixelHistory {
    let cap: Int
    private var unsupported: [UnsupportedHit] = []
    private var totalUnsupported = 0
    private var ring: [PixelContribution] = []
    private var oldest = 0
    private var total = 0
    private var last: PixelContribution?

    init(_ limit: Int) {
        cap = max(0, min(PixelAttribution.maxContributorsLimit, limit))
        ring.reserveCapacity(min(cap, 32))
    }

    mutating func reject(_ index: Int, _ node: UInt32, _ source: String, _ kind: UInt32, _ reason: UnsupportedReason) {
        totalUnsupported += 1
        guard unsupported.count < PixelAttribution.maxUnsupportedHits else { return }
        unsupported.append(.init(index: index, node: node, source: source, kind: kind, reason: reason))
    }

    mutating func push(_ hit: PixelContribution) {
        total += 1
        last = hit
        if ring.count < cap { ring.append(hit) }
        else if cap > 0 {
            ring[oldest] = hit
            oldest = (oldest + 1) % cap
        }
    }

    mutating func result(x: UInt32, y: UInt32, rgba: [UInt8], inBounds: Bool = true) -> PixelAttribution {
        if oldest > 0 { ring = Array(ring[oldest...] + ring[..<oldest]) }
        return .init(x: x, y: y, inBounds: inBounds, complete: inBounds && totalUnsupported == 0, resolvedRGBA: rgba,
                     lastContributor: last, translucentTop: last?.opaque == false, totalContributors: total,
                     contributors: ring, contributorsTruncated: total > ring.count, droppedContributors: total - ring.count,
                     unsupported: unsupported, totalUnsupported: totalUnsupported,
                     unsupportedTruncated: totalUnsupported > unsupported.count)
    }
}

private extension OraclePrimitive {
    var hasFinitePaint: Bool {
        @inline(__always) func valid(_ v: [Float]) -> Bool { v.count == 4 && v.allSatisfy(\.isFinite) }
        return valid(rect) && valid(radii) && valid(fill) && valid(border) && valid(params)
            && valid(uv) && valid(clip) && valid(fade) && valid(fadeOrigin ?? clip)
            && valid(clipRadii ?? clip) && (turn.map { $0.count == 3 && $0.allSatisfy(\.isFinite) } ?? true)
    }

    func touches(_ x: Float, _ y: Float) -> Bool {
        if clip != oracleNoClip && (x < clip[0] || x >= clip[2] || y < clip[1] || y >= clip[3]) { return false }
        return x >= rect[0] - 1 && x < rect[0] + max(0, rect[2]) + 1
            && y >= rect[1] - 1 && y < rect[1] + max(0, rect[3]) + 1
    }

    var isInlineScissor: Bool {
        params[3] == 0 && fill[3] == 1 && params[0] == 0 && params[2] == 0
            && OraclePrimitive.packClipRadii(clip: clip, radii: clipRadii ?? border) == 0
            && OracleLayer.isScissorClip(clip, fade) && radii[3] == 0 && turn == nil
    }
}

public func blamePixel(_ scene: OracleScene, x: UInt32, y: UInt32) -> PixelAttribution {
    scene.blamePixel(x: x, y: y)
}

public extension OracleScene {
    /// Scan one pixel without allocating the frame, layer targets or owner surfaces.
    /// Only the topmost maxContributors hits are retained. A zero limit still reports the last draw.
    func blamePixel(x: UInt32, y: UInt32, maxContributors: Int = PixelAttribution.defaultMaxContributors)
        -> PixelAttribution {
        var history = PixelHistory(maxContributors)
        guard x < width, y < height else {
            return history.result(x: x, y: y, rgba: [0, 0, 0, 0], inBounds: false)
        }
        let sx = Float(x) + 0.5, sy = Float(y) + 0.5
        let atlasOK = atlas.width > 0 && atlas.height > 0
            && UInt64(atlas.width) * UInt64(atlas.height) == UInt64(atlas.data.count)
        var rgba = OracleFrame.encode(clear.count == 4 && clear.allSatisfy(\.isFinite) ? clear : [0,0,0,0])
        var contexts = [OracleLayer.LayerCtx.root((width, height))]

        func reject(_ index: Int, _ kind: UInt32, _ reason: UnsupportedReason) {
            let p = primitives[index]
            history.reject(index, p.node, p.source, kind, reason)
        }

        var index = 0
        while index < primitives.count {
            let at = index, p = primitives[index]
            index += 1
            guard p.hasFinitePaint else { reject(at, .max, .nonFinitePrimitive); continue }
            guard let kind = UInt32(exactly: p.params[1]), kind <= 100 else {
                reject(at, .max, .unknownKind)
                continue
            }

            if kind == 8 {
                let close = OracleLayer.findLayerClose(primitives, start: at, end: primitives.count)
                guard close < primitives.count else { reject(at, kind, .unbalancedLayer); break }
                let parent = contexts[contexts.count - 1]
                if p.isInlineScissor {
                    if contexts.count > Self.maxLayerDepth {
                        reject(at, kind, .layerDepthExceeded)
                        index = close + 1
                        continue
                    }
                    // A single point either survives this scissor or skips the complete scope.
                    if p.clip != oracleNoClip && (Float(x) < floorf(p.clip[0]) || Float(x) >= ceilf(p.clip[2])
                        || Float(y) < floorf(p.clip[1]) || Float(y) >= ceilf(p.clip[3])) {
                        index = close + 1
                        continue
                    }
                    contexts.append(parent.inlineChild(p.clip))
                    continue
                }
                index = close + 1
                let blur = p.params[2] != 0
                let pad = blur ? abs(p.params[2]) * 3 + 1 : 1
                guard p.fill[3] > 0, scopeMayCover(at, close: close, parent: parent, x: sx, y: sy, pad: pad) else { continue }
                if blur { reject(at, kind, .layerBlur) }
                else if p.layerTransform != nil || (p.turn?.first ?? 0) != 0 { reject(at, kind, .transformedLayer) }
                else if OracleShader.layerClipCoverage(p, screen: (sx, sy)) > 0 { reject(at, kind, .isolatedLayer) }
                continue
            }
            if kind == 9 {
                if contexts.count == 1 { reject(at, kind, .unbalancedLayer) }
                else { contexts.removeLast() }
                continue
            }

            let reason: UnsupportedReason?
            switch kind {
            case 7: reason = .image
            case 13: reason = .backdropBlur
            case 12: reason = .customShader
            case 11 where p.uv[2] < 0: reason = .conicGradient
            case 2 where !atlasOK || p.params[3] <= 0: reason = .invalidAtlas
            case 0...6, 10, 11: reason = nil
            default:
                reject(at, kind, .unknownKind)
                continue
            }
            if let reason {
                if p.touches(sx, sy) || (kind == 12 && p.rect[2] == 0 && p.rect[3] == 0) { reject(at, kind, reason) }
                continue
            }
            let color = OracleShader.fragment(p, atlas: atlas, screen: (sx, sy))
            guard color.3 > 0 else { continue }
            guard color.0.isFinite, color.1.isFinite, color.2.isFinite, color.3.isFinite else {
                reject(at, kind, .nonFinitePrimitive)
                continue
            }
            let dst = OracleFrame.decode4(rgba[0], rgba[1], rgba[2], rgba[3])
            let k = 1 - color.3
            rgba = OracleFrame.encode([color.0 + dst.0 * k, color.1 + dst.1 * k, color.2 + dst.2 * k, color.3 + dst.3 * k])
            history.push(.init(index: at, node: p.node, source: p.source, kind: kind,
                               premulRGBA: [color.0, color.1, color.2, color.3],
                               alpha: color.3, opaque: color.3 >= 1 - 1e-6))
        }
        if contexts.count != 1, let p = primitives.last {
            let kind = p.params.count >= 2 ? UInt32(exactly: p.params[1]) ?? .max : .max
            reject(primitives.count - 1, kind, .unbalancedLayer)
        }
        return history.result(x: x, y: y, rgba: rgba)
    }

    private func scopeMayCover(_ start: Int, close: Int, parent: OracleLayer.LayerCtx,
                               x: Float, y: Float, pad: Float) -> Bool {
        let p = primitives[start]
        if p.clip != oracleNoClip && (x < p.clip[0] - 1 || y < p.clip[1] - 1
            || x >= p.clip[2] + 1 || y >= p.clip[3] + 1) { return false }
        var depth = 0
        for child in primitives[(start + 1)..<close] {
            guard child.hasFinitePaint else { return true }
            if child.params[1] == 8 { depth += 1 }
            if child.params[1] == 9 { depth -= 1 }
            // Inspection may run on unvalidated scene files. Bound the planner's recursion.
            if depth > Self.maxLayerDepth { return true }
        }
        let scope = OracleLayer.planScope(primitives, start: start, close: close, parent: parent)
        let bounds: [Float]
        if scope.visible {
            let (l, t, r, b) = scope.target
            let expanded = [Float(l) - pad, Float(t) - pad, Float(r) + pad, Float(b) + pad]
            if let transform = p.layerTransform {
                guard let projected = transform.bounds(expanded) else { return false }
                bounds = projected
            } else if let turn = p.turn, turn[0] != 0 {
                bounds = OracleLayer.turnedBounds(expanded, angle: turn[0], pivot: (turn[1], turn[2]))
            } else {
                let b = scope.outer
                bounds = [b[0] - pad, b[1] - pad, b[2] + pad, b[3] + pad]
            }
        } else {
            guard pad > 1 else { return false }
            var loX = Float.infinity, loY = Float.infinity, hiX = -Float.infinity, hiY = -Float.infinity
            for item in primitives[start..<close] where item.rect[2] > 0 && item.rect[3] > 0 {
                loX = min(loX, item.rect[0]); loY = min(loY, item.rect[1])
                hiX = max(hiX, item.rect[0] + item.rect[2]); hiY = max(hiY, item.rect[1] + item.rect[3])
            }
            bounds = [loX - pad, loY - pad, hiX + pad, hiY + pad]
        }
        return x >= bounds[0] && y >= bounds[1] && x < bounds[2] && y < bounds[3]
    }
}

public extension RefScene {
    /// Inspect Swift's native 36-float scenes using their own atlas pages, shader
    /// and final color encoding. Native primitives have no node IDs, so the draw
    /// index is also reported as the node. Isolated groups are never flattened.
    func blamePixel(x: UInt32, y: UInt32, maxContributors: Int = PixelAttribution.defaultMaxContributors)
        throws(RefSceneError) -> PixelAttribution {
        var history = PixelHistory(maxContributors)
        try validate()
        guard x < width, y < height else {
            return history.result(x: x, y: y, rgba: [0, 0, 0, 0], inBounds: false)
        }
        let frag = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
        let alpha = RefShader.clamp01(clearColor.w)
        var dst = SIMD4(clearColor.x * alpha, clearColor.y * alpha, clearColor.z * alpha, alpha)
        var skip = 0
        for (index, p) in primitives.enumerated() {
            if skip != 0 {
                if p.kind == .layerBegin { skip += 1 }
                if p.kind == .layerEnd { skip -= 1 }
                continue
            }
            let kind = UInt32(p.kind.rawValue)
            let node = UInt32(clamping: index)
            let coverage = RefShader.clipCoverage(pixelCenter: frag, clip: p.clip)
            switch p.kind {
            case .layerBegin:
                skip = 1
                guard p.params.x > 0, coverage > 0 else { continue }
                let reason: UnsupportedReason
                if p.params.w >= 0.5 {
                    reason = .layerBlur
                } else if p.layerTransform != nil || p.turn != 0 {
                    reason = .transformedLayer
                } else if p.params.x >= 1, p.params.z < 0.5, p.radii == .zero, p.fade.z == 0, coverage == 1 {
                    skip = 0
                    continue
                } else {
                    reason = .isolatedLayer
                }
                history.reject(index, node, String(describing: p.kind), kind, reason)
            case .layerEnd:
                continue
            case .effectSlot, .backdropBlur:
                guard coverage > 0, frag.x >= p.rect.x - 1, frag.y >= p.rect.y - 1,
                      frag.x < p.rect.x + p.rect.z + 1, frag.y < p.rect.y + p.rect.w + 1 else { continue }
                if p.kind == .backdropBlur && (p.params.x <= 0 || p.backdropOpacity <= 0) { continue }
                history.reject(index, node, String(describing: p.kind), kind,
                               p.kind == .backdropBlur ? .backdropBlur : .customShader)
            default:
                let color = RefShader.evaluatePrimitive(
                    p, fragCoord: frag,
                    glyphs: p.kind == .glyph ? glyphAtlas(forPage: p.glyphPage) : glyphs,
                    images: p.kind == .image ? imageAtlas(forPage: p.imagePage) : images, srgbBlend: srgbBlend
                )
                guard color.w > 0 else { continue }
                dst = color + dst * (1 - color.w)
                history.push(.init(index: index, node: node, source: String(describing: p.kind), kind: kind,
                                   premulRGBA: [color.x, color.y, color.z, color.w],
                                   alpha: color.w, opaque: color.w >= 1 - 1e-6))
            }
        }
        let out = RuneRef.outputPixel(dst, srgbBlend: srgbBlend)
        return history.result(x: x, y: y, rgba: [out.x, out.y, out.z, out.w])
    }
}
