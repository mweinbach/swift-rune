import Foundation

/// Pixel placement used when a window shows a playing clip in its own DirectComposition visual.
internal struct WindowsVideoLayerGeometry: Equatable {
    let x, y: Int32
    let width, height: UInt32
    let clip: SIMD4<Int32>
    let sourceWidth, sourceHeight: UInt32
    let format: SurfacePixelFormat
    let color: SurfaceColorInfo

    static func destination(_ frame: RenderFrame, index: Int, picture: NativeSurfaceVideoFrame) -> Self? {
        let draw = frame.surfaces[index]
        guard draw.opacity == 1, draw.radii == .zero, draw.fade == .zero, draw.clipFade == .zero else { return nil }
        let image = draw.imageGeometry(frame: picture).rect
        let right = image.x + image.z, bottom = image.y + image.w
        guard let x = Int32(exactly: image.x), let y = Int32(exactly: image.y),
              let width = UInt32(exactly: image.z), let height = UInt32(exactly: image.w),
              width > 0, height > 0, width <= 16_384, height <= 16_384 else { return nil }
        let left = max(0, image.x, draw.clip.x, draw.rect.x)
        let top = max(0, image.y, draw.clip.y, draw.rect.y)
        let visibleRight = min(Float(frame.width), right, draw.clip.z, draw.rect.x + draw.rect.z)
        let visibleBottom = min(Float(frame.height), bottom, draw.clip.w, draw.rect.y + draw.rect.w)
        guard left < visibleRight, top < visibleBottom,
              let l = Int32(exactly: left - image.x), let t = Int32(exactly: top - image.y),
              let r = Int32(exactly: visibleRight - image.x), let b = Int32(exactly: visibleBottom - image.y) else { return nil }
        // The UI's WGL/DXGI presentation is opaque. A top visual is equivalent to
        // the original painter order only when no later operation can touch it.
        func overlaps(_ rect: SIMD4<Float>, extra: Float = 0) -> Bool {
            rect.x - extra < visibleRight && rect.y - extra < visibleBottom &&
            rect.x + rect.z + extra > left && rect.y + rect.w + extra > top
        }
        let stop = Int(draw.beforeInstance)
        guard stop <= frame.instances.count else { return nil }
        var depth = 0
        for p in frame.instances[..<stop] {
            if p.params.y == KIND_LAYER { depth += 1 }
            if p.params.y == KIND_LAYER_END { depth -= 1 }
        }
        guard depth == 0 else { return nil }
        for p in frame.instances[stop...] {
            switch p.params.y {
            case KIND_GLYPH where p.params.x != 0:
                return nil // a rotated glyph's ink can fall outside its original quad
            case KIND_RECT, KIND_GLYPH, KIND_IMAGE, KIND_GRADIENT, KIND_INSET, KIND_RADIAL, KIND_DASHED:
                if overlaps(p.rect, extra: 2 + max(0, p.params.z) * 2) { return nil }
            case KIND_SHADOW:
                if overlaps(p.rect, extra: max(0, p.params.z) * 3 + 2) { return nil }
            default:
                // Custom effects, transformed groups and backdrop kernels may sample
                // pixels beyond their instance rectangle.
                return nil
            }
        }
        guard !frame.surfaces[(index + 1)...].contains(where: { overlaps($0.rect, extra: 1) }) else { return nil }
        return .init(x: x, y: y, width: width, height: height, clip: SIMD4(l, t, r, b), sourceWidth: picture.size.0,
                     sourceHeight: picture.size.1, format: picture.format, color: picture.color)
    }
}

extension WindowsVideoLayerGeometry {
    /// Retain unrounded coordinates to see motion even before a rounded DComp
    /// offset changes. The clip can animate independently of the video node.
    struct Place: Equatable {
        let image, node, radii, clip, fade: SIMD4<Float>
        let fadeOrigin: SIMD2<Float>
        let clipFade: SIMD4<UInt32>
        let opacity: Float

        init(_ draw: SurfaceDraw, picture: NativeSurfaceVideoFrame) {
            image = draw.imageGeometry(frame: picture).rect
            node = draw.rect
            radii = draw.radii
            clip = draw.clip
            fade = draw.fade
            fadeOrigin = draw.fadeOrigin
            clipFade = draw.clipFade
            opacity = draw.opacity
        }
    }

    /// The UI shader punches its normal fractional clip and opacity out of
    /// the premultiplied swap chain. Only the visual itself needs rounding.
    static func underlay(_ frame: RenderFrame, index: Int, picture: NativeSurfaceVideoFrame) -> Self? {
        let draw = frame.surfaces[index]
        guard draw.surface.imageFilter == .linear, draw.opacity > 0, draw.opacity.isFinite else { return nil }
        let image = draw.imageGeometry(frame: picture).rect
        guard image.z > 0, image.w > 0,
              let x = Int32(exactly: image.x.rounded()), let y = Int32(exactly: image.y.rounded()),
              let width = UInt32(exactly: max(1, image.z.rounded())),
              let height = UInt32(exactly: max(1, image.w.rounded())),
              width <= 16_384, height <= 16_384 else { return nil }
        let left = max(0, image.x, draw.clip.x, draw.rect.x)
        let top = max(0, image.y, draw.clip.y, draw.rect.y)
        let right = min(Float(frame.width), image.x + image.z, draw.clip.z, draw.rect.x + draw.rect.z)
        let bottom = min(Float(frame.height), image.y + image.w, draw.clip.w, draw.rect.y + draw.rect.w)
        guard left < right, top < bottom,
              let l = Int32(exactly: max(0, (left - Float(x)).rounded(.down))),
              let t = Int32(exactly: max(0, (top - Float(y)).rounded(.down))),
              let r = Int32(exactly: min(Float(width), (right - Float(x)).rounded(.up))),
              let b = Int32(exactly: min(Float(height), (bottom - Float(y)).rounded(.up))),
              l < r, t < b else { return nil }
        return Self(x: x, y: y, width: width, height: height, clip: SIMD4(l, t, r, b),
                    sourceWidth: picture.size.0, sourceHeight: picture.size.1,
                    format: picture.format, color: picture.color)
    }

    /// The renderer plans layers in painter order. A scissor-only layer stays
    /// in the main pass, while a transformed, blurred, masked or blended group
    /// needs its video in the offscreen target before that target is composited.
    static func isolatedSurfaces(_ frame: RenderFrame) -> [Bool] {
        let surfaces = frame.surfaces
        var result = [Bool](repeating: false, count: surfaces.count)
        guard !surfaces.isEmpty, !frame.instances.isEmpty else { return result }
        let order = surfaces.indices.sorted { surfaces[$0].beforeInstance < surfaces[$1].beforeInstance }
        var stack: [(isolates: Bool, additive: Bool)] = []
        var depth = 0
        var i = 0
        for index in order {
            let end = min(frame.instances.count, Int(clamping: surfaces[index].beforeInstance))
            while i < end {
                let instance = frame.instances[i]
                i += 1
                if instance.params.y == KIND_LAYER {
                    let additive = instance.layerBlend == .plusLighter
                    let effect = instance.params.w
                    let isolates = effect == 1 || effect == layerShaderParam || effect == layerMaskParam ||
                        effect == layerMotionBlurParam || effect == layerScrollFadeBlurParam || effect == layerDropShadowParam ||
                        instance.fill.w < 1 || additive || instance.layerIsolated || instance.layerBlendMode != .normal ||
                        stack.last?.additive == true || instance.params.z > 0 || instance.fade.w != 0 ||
                        !CpuBootBin.Bins.isScissorClip(instance.clip, fade: instance.fade) ||
                        instance.layerTransform != nil || instance.radii.w != 0
                    if isolates { depth += 1 }
                    stack.append((isolates, additive))
                } else if instance.params.y == KIND_LAYER_END, stack.popLast()?.isolates == true {
                    depth -= 1
                }
            }
            result[index] = depth != 0
        }
        return result
    }

    static func duplicatedSurfaces(_ draws: [SurfaceDraw]) -> Set<UInt> {
        var seen: Set<UInt> = []
        var duplicates: Set<UInt> = []
        for draw in draws where !seen.insert(draw.surface.key).inserted {
            duplicates.insert(draw.surface.key)
        }
        return duplicates
    }
}
