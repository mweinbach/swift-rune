import Foundation

/// A dirty texel can affect a record inside an otherwise unchanged prefix.
/// Keep its first index even when that image is clipped out of this draw.
public struct FrameImageDamagePlan: Equatable, Sendable {
    public var plan: FrameDamagePlan
    public var firstDirtyImage: Int?

    public init(plan: FrameDamagePlan, firstDirtyImage: Int? = nil) {
        self.plan = plan
        self.firstDirtyImage = firstDirtyImage
    }
}

extension FrameDamage {
    enum ImageDamage {
        case none
        case rects([PixelRect], first: Int)
        case whole
    }

    private enum TexelOverlap {
        case unsafe, none
        case region(SIMD4<Float>)
    }

    /// Expand by one filtered texel while respecting atlas allocation
    /// boundaries. Dirt on an adjacent sprite must leave this sprite intact.
    private static func dirtyTexelOverlap(_ instance: RenderInstance, _ dirty: DirtyAtlasRect) -> TexelOverlap {
        let page = instance.params.x
        guard page >= 0, Int(exactly: page) == dirty.page else { return .none }
        let uv = instance.uv, rect = instance.rect
        guard finite(rect), finite(instance.clip), finite(uv), instance.params.w.isFinite,
              uv.z >= 0, uv.w >= 0 else { return .unsafe }
        let d = dirty.rect, slot = dirty.slot
        guard uv.z > 0, uv.w > 0, rect.z > 0, rect.w > 0, d.z > 0, d.w > 0,
              slot.z > 0, slot.w > 0 else { return .none }
        func upper(_ start: UInt32, _ length: UInt32) -> Float {
            Float(start + min(length, UInt32.max - start))
        }
        let x0 = max(uv.x, Float(d.x) - 1, Float(slot.x))
        let y0 = max(uv.y, Float(d.y) - 1, Float(slot.y))
        let x1 = min(uv.x + uv.z, upper(d.x, d.z) + 1, upper(slot.x, slot.z))
        let y1 = min(uv.y + uv.w, upper(d.y, d.w) + 1, upper(slot.y, slot.w))
        guard x1 > x0, y1 > y0 else { return .none }
        return .region(SIMD4(x0, y0, x1, y1))
    }

    private static func mapDirtyToScreen(_ instance: RenderInstance, dirty: DirtyAtlasRect,
                                         texels: SIMD4<Float>, size: (UInt32, UInt32)) -> PixelRect? {
        if instance.params.w >= 1.5 || dirty.rect == dirty.slot {
            return instanceBounds(instance, size: size)
        }
        let uv = instance.uv, rect = instance.rect
        func x(_ t: Float) -> Float { rect.x + min(1, max(0, (t - uv.x) / uv.z)) * rect.z }
        func y(_ t: Float) -> Float { rect.y + min(1, max(0, (t - uv.y) / uv.w)) * rect.w }
        let quad = SIMD4(x(texels.x), y(texels.y), x(texels.z), y(texels.w))
        return boundsFromQuad(quad, clip: instance.clip, size: size)
    }

    static func collectImageDamage(_ instances: [RenderInstance], dirty: [DirtyAtlasRect], size: (UInt32, UInt32),
                                   clipStack: inout [PixelRect]) -> ImageDamage {
        clipStack.removeAll(keepingCapacity: true)
        var unsafeDepth: Int?
        var first: Int?
        var rects: [PixelRect] = []
        for (i, instance) in instances.enumerated() {
            switch instance.primitiveKind {
            case .layer:
                if unsafeDepth == nil && (!layerInPlace(instance) || instance.params.w != 0) {
                    unsafeDepth = clipStack.count
                }
                let bounds = clipBounds(instance.clip, size: size)
                let clip = clipStack.last.map { intersectRect($0, bounds) ?? .zero } ?? bounds
                clipStack.append(clip)
            case .layerEnd:
                guard clipStack.popLast() != nil else { return .whole }
                if unsafeDepth == clipStack.count { unsafeDepth = nil }
            case .image:
                for patch in dirty {
                    switch dirtyTexelOverlap(instance, patch) {
                    case .none: continue
                    case .unsafe: return .whole
                    case .region(let texels):
                        guard unsafeDepth == nil else { return .whole }
                        if first == nil { first = i }
                        guard var rect = mapDirtyToScreen(instance, dirty: patch, texels: texels, size: size)
                        else { continue }
                        if let clip = clipStack.last {
                            guard let clipped = intersectRect(rect, clip) else { continue }
                            rect = clipped
                        }
                        rects.append(rect)
                    }
                }
            default: break
            }
        }
        guard clipStack.isEmpty else { return .whole }
        if let first { return .rects(rects, first: first) }
        return .none
    }
}

/// Inputs that affect a surface's pixels independently of instance bytes.
public struct PresentInput: Equatable, Sendable {
    public var size: SIMD2<UInt32>
    public var swap: UInt64
    public var fadeStops: SIMD2<Float>
    public var atlas: FrameDamageGlyphAtlas
    public var instancesOnly: Bool

    public init(size: SIMD2<UInt32>, swap: UInt64, fadeStops: SIMD2<Float> = .zero,
                atlas: FrameDamageGlyphAtlas = FrameDamageGlyphAtlas(), instancesOnly: Bool = true) {
        self.size = size
        self.swap = swap
        self.fadeStops = fadeStops
        self.atlas = atlas
        self.instancesOnly = instancesOnly
    }
}

/// Present-only history for surfaces that can submit damage rectangles
/// even though the renderer paints the whole buffer.
public struct PresentDamage: Sendable {
    private var damage = FrameDamage()

    public init() {}

    public mutating func planAndCommit(_ instances: [RenderInstance], input: PresentInput,
                                       forceWholeFrames: Bool? = nil) -> [SIMD4<Int32>]? {
        guard input.size.x > 0, input.size.y > 0, input.instancesOnly,
              !(forceWholeFrames ?? FrameDamage.wholeFrames) else { reset(); return nil }
        let plan = damage.plan(instances: instances, size: (input.size.x, input.size.y), clear: .zero,
                               swap: input.swap, atlas: input.atlas, fadeStops: input.fadeStops, forceWholeFrames: false)
        if case let .part(_, present) = plan { return present }
        return nil
    }

    public mutating func reset() { damage = FrameDamage() }

    public static func overlay(isLayer: Bool, surfacePresentsRects: Bool,
                               forceWholeFrames: Bool? = nil) -> PresentDamage? {
        guard isLayer, surfacePresentsRects, !(forceWholeFrames ?? FrameDamage.wholeFrames) else { return nil }
        return PresentDamage()
    }
}
