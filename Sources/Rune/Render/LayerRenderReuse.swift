import Foundation

/// A stamp describes the contents of a temporary isolation texture. Its
/// outer marker only affects composition, so a new opacity or transform
/// can reuse those pixels. A zero stamp always requires a fresh render.
struct LayerRenderReuse {
    typealias Stamp = SIMD2<UInt64>

    private struct Digest {
        var stamp = Stamp(0xcbf2_9ce4_8422_2325, 0x9e37_79b9_7f4a_7c15)

        mutating func mix(_ word: UInt32) {
            withUnsafePointer(to: word) {
                DamageHazards.mix(&stamp, words: UnsafeBufferPointer(start: $0, count: 1))
            }
        }

        mutating func mix64(_ value: UInt64) {
            mix(UInt32(truncatingIfNeeded: value))
            mix(UInt32(value >> 32))
        }

        mutating func mix(_ pair: Stamp) { mix64(pair.x); mix64(pair.y) }

        mutating func mix(_ vector: SIMD4<Float>) {
            mix(vector.x.bitPattern)
            mix(vector.y.bitPattern)
            mix(vector.z.bitPattern)
            mix(vector.w.bitPattern)
        }

        /// Publicly constructed frames have no trusted upload receipt.
        /// Hash only sampled bytes, once per frame and page. Runtime-owned
        /// atlases take the revision fast path instead.
        mutating func mixBytes(_ bytes: [UInt8]) {
            mix64(UInt64(bytes.count))
            bytes.withUnsafeBytes { raw in
                var i = 0
                while i + 4 <= raw.count {
                    mix(raw.loadUnaligned(fromByteOffset: i, as: UInt32.self))
                    i += 4
                }
                while i < raw.count {
                    mix(UInt32(raw[i]))
                    i += 1
                }
            }
        }
    }

    private let frame: RenderFrame
    private let scopes: [LayerPlanScope]
    private let dispositions: [LayerDisposition]?
    private let format: GpuTextureFormat
    private let directImages: Bool
    private let dropShadows: DropShadowAnalysis
    private var imagePages: [Int: Stamp] = [:]
    private var glyphPages: [Int: Stamp] = [:]

    static func signatures(
        _ frame: RenderFrame, scopes: [LayerPlanScope], format: GpuTextureFormat,
        directImages: Bool, dispositions: [LayerDisposition]? = nil
    ) -> [Stamp] {
        guard !scopes.isEmpty else { return [] }
        var walk = Self(frame: frame, scopes: scopes, dispositions: dispositions,
                        format: format, directImages: directImages,
                        dropShadows: DropShadowAnalysis(frame.instances, draws: frame.layerDropShadows,
                                                       motion: frame.layerMotionBlurs))
        var result: [Stamp] = []
        result.reserveCapacity(scopes.count)
        for i in scopes.indices { result.append(walk.signature(i) ?? .zero) }
        return result
    }

    /// A page can be retained when all of its captures and packed filter
    /// geometry match. Outer opacity and a small tile's Gaussian are read
    /// only at composite time. Nested composites are baked into the parent.
    static func atlasSignatures(_ frame: RenderFrame, scopes: [LayerPlanScope],
                                plan: BlurAtlasPlan, format: GpuTextureFormat,
                                directImages: Bool) -> [Stamp] {
        var walk = Self(frame: frame, scopes: scopes, dispositions: nil,
                        format: format, directImages: directImages,
                        dropShadows: DropShadowAnalysis(frame.instances, draws: frame.layerDropShadows,
                                                       motion: frame.layerMotionBlurs))
        return plan.pages.map { page in
            var d = Digest()
            d.mix(page.size.x)
            d.mix(page.size.y)
            d.mix(UInt32(clamping: page.depth))
            d.mix(UInt32(clamping: page.tiles.count))
            for tile in page.tiles {
                guard let key = walk.signature(tile.layerIndex, filterInComposite: tile.tier == .small)
                else { return .zero }
                d.mix(tile.position.x)
                d.mix(tile.position.y)
                d.mix(tile.size.x)
                d.mix(tile.size.y)
                d.mix(key)
            }
            return d.stamp
        }
    }

    private static func canReuse(_ scope: LayerPlanScope, strip: Bool = false) -> Bool {
        scope.cache == nil && (!scope.shader || strip) && scope.blur.isFinite &&
        scope.edges.x.isFinite && scope.edges.y.isFinite && scope.edges.z.isFinite && scope.edges.w.isFinite
    }

    private mutating func image(_ index: Int) -> Stamp? {
        if let prior = imagePages[index] { return prior }
        var d = Digest()
        d.mix64(UInt64(index))
        d.mix(directImages ? 1 : 0)
        if frame.imagePageRevisions.indices.contains(index) {
            d.mix64(frame.imagePageRevisions[index])
        } else {
            guard !directImages else { return nil }
            let page = frame.imagePages.isEmpty && index == 0 ? frame.images
                : (frame.imagePages.indices.contains(index) ? frame.imagePages[index] : nil)
            guard let page, page.width > 0, page.height > 0 else { return nil }
            d.mix64(UInt64(page.width))
            d.mix64(UInt64(page.height))
            d.mixBytes(page.texels)
        }
        imagePages[index] = d.stamp
        return d.stamp
    }

    private mutating func glyph(_ index: Int) -> Stamp? {
        if let prior = glyphPages[index] { return prior }
        var d = Digest()
        d.mix64(UInt64(index))
        d.mix64(frame.glyphGeneration)
        if frame.glyphPageRevisions.indices.contains(index) {
            d.mix64(frame.glyphPageRevisions[index])
        } else {
            guard (index != 0 || frame.maskFills == nil),
                  !frame.glyphPageFills.indices.contains(index) || frame.glyphPageFills[index] == nil else { return nil }
            let page = frame.baseGlyphPages.isEmpty && index == 0 ? frame.baseGlyphAtlas
                : (frame.baseGlyphPages.indices.contains(index) ? frame.baseGlyphPages[index] : nil)
            guard let page, page.width > 0, page.height > 0,
                  page.materializedByteCount != nil else { return nil }
            d.mix64(UInt64(page.width))
            d.mix64(UInt64(page.height))
            d.mixBytes(page.texels)
        }
        glyphPages[index] = d.stamp
        return d.stamp
    }

    private mutating func signature(_ index: Int, filterInComposite: Bool = false) -> Stamp? {
        let scope = scopes[index]
        guard let begin = Int(exactly: scope.begin), frame.instances.indices.contains(begin) else { return nil }
        let marker = frame.instances[begin]
        let strip = marker.scrollStripEdge
        let shadow = marker.params.w == layerDropShadowParam && dropShadows.bounds[scope.begin] != nil
        guard scope.planned == .inline, Self.canReuse(scope, strip: strip != nil || shadow),
              scope.begin < scope.end, scope.end - scope.begin > 1,
              Int(scope.end) < frame.instances.count,
              marker.params.z.isFinite,
              !frame.surfaces.contains(where: { $0.beforeInstance > scope.begin && $0.beforeInstance <= scope.end })
        else { return nil }
        let rect: SIMD4<Float>
        if let dispositions {
            guard dispositions.indices.contains(index),
                  case .render(let bounds, nil) = dispositions[index] else { return nil }
            rect = bounds
        } else {
            rect = LayerPlannerConstants.rectOf(scope.edges)
        }
        guard rect.x.isFinite, rect.y.isFinite, rect.z.isFinite, rect.w.isFinite,
              rect.z > 0, rect.w > 0 else { return nil }

        var digest = Digest()
        var relativeTo: SIMD2<Float>?
        if shadow {
            let source = dropShadows.content(scope.begin, rendered: rect)
            relativeTo = SIMD2(source.rect.x, source.rect.y)
            digest.mix(source.clipped ? 1 : 0)
            digest.mix(source.rect.z.bitPattern)
            digest.mix(source.rect.w.bitPattern)
        } else {
            digest.mix(rect)
        }
        if let strip {
            // The first progressive Gaussian pass belongs to the reusable
            // pixels. Their signature must include the edge and blur curve.
            digest.mix(UInt32(strip + 1))
            digest.mix(marker.uv)
            digest.mix(marker.rect)
            digest.mix(marker.clip)
        }
        digest.mix(filterInComposite ? 0 : scope.blur.bitPattern)
        digest.mix(scope.blend == .plusLighter ? 1 : 0)
        digest.mix(LayerPolicy.formatTag(format))
        digest.mix(frame.srgbBlend ? 1 : 0)
        digest.mix(frame.fadeStops.x.bitPattern)
        digest.mix(frame.fadeStops.y.bitPattern)
        for j in (index + 1)..<scopes.count {
            let child = scopes[j]
            guard child.begin < scope.end else { break }
            let nestedShadow = shadow && dropShadows.bounds[child.begin] != nil
            guard Self.canReuse(child, strip: nestedShadow), child.end < scope.end,
                  frame.instances[Int(child.begin)].params.z.isFinite else { return nil }
            if let relativeTo {
                // This stamp indexes only an alpha mask. The sharp layer is
                // still repainted and its current transform applied each frame.
                if nestedShadow {
                    guard let draw = frame.layerDropShadows.first(where: { $0.layerInstance == child.begin }) else { return nil }
                    var state: UInt64 = 0
                    draw.hashRelative(to: relativeTo, into: &state)
                    digest.mix64(state)
                }
                continue
            }
            if let dispositions {
                guard dispositions.indices.contains(j) else { return nil }
                switch dispositions[j] {
                case .skip: digest.mix(0)
                case .inline: digest.mix(1)
                case .render(let bounds, nil):
                    digest.mix(2)
                    digest.mix(bounds)
                case .render, .cached: return nil
                }
            } else {
                digest.mix(child.planned == .hidden ? 0 : 2)
                digest.mix(child.edges)
            }
            digest.mix(child.blur.bitPattern)
            let mode = UInt32(child.blendMode.rawValue) << 1
            digest.mix(mode | (child.blend == .plusLighter ? 1 : 0) | (child.isolated ? 0x100 : 0))
        }
        let contents = frame.instances[(Int(scope.begin) + 1)..<Int(scope.end)]
        var hasGlyphs = false, hasOutlines = false
        var lastGlyph = -1, lastImage = -1
        for item in contents {
            switch item.primitiveKind {
            case .effect, .backdropBlur: return nil
            case .image:
                guard let page = Int(exactly: item.params.x.rounded(.towardZero)), page >= 0 else { return nil }
                if page != lastImage {
                    guard let id = image(page) else { return nil }
                    digest.mix(id)
                    lastImage = page
                }
            case .glyph:
                hasGlyphs = true
                if item.radii.w > 0 { hasOutlines = true; continue }
                guard let page = Int(exactly: item.params.z.rounded(.towardZero)), page >= 0 else { return nil }
                if page != lastGlyph {
                    guard let id = glyph(page) else { return nil }
                    digest.mix(id)
                    lastGlyph = page
                }
            default: break
            }
        }
        if hasGlyphs {
            digest.mix(frame.subpixelGeometry.red)
            digest.mix(frame.subpixelGeometry.green)
            digest.mix(frame.subpixelGeometry.blue)
            digest.mix(frame.subpixelGeometry.params)
        }
        if hasOutlines {
            guard let atlas = frame.outlines else { return nil }
            withUnsafeBytes(of: atlas.storeID.uuid) { bytes in
                digest.mix64(bytes.loadUnaligned(as: UInt64.self))
                digest.mix64(bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
            }
            digest.mix64(atlas.generation)
            digest.mix64(UInt64(clamping: atlas.usedTexels))
        }
        if let relativeTo {
            var hasher = Hasher()
            hasher.combine(contents.count)
            for item in contents {
                item.hashRelative(origin: item.params.y == KIND_LAYER_END ? .zero : relativeTo, into: &hasher)
            }
            digest.mix64(UInt64(bitPattern: Int64(hasher.finalize())))
        } else {
            digest.mix(DamageHazards.hashInstances(contents))
        }
        return digest.stamp
    }
}
