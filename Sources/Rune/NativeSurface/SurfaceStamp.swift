/// Exact visible content and placement of a native surface at presentation.
/// Keep float bit patterns so NaN payloads and signed zeros compare reliably.
public struct SurfaceStamp: Sendable, Hashable {
    fileprivate let revision: UInt64
    fileprivate let place: SurfacePlace
    internal let filter: ImageFilter
    fileprivate let fit: SurfaceFit
    fileprivate let beforeInstance: UInt32
    fileprivate let rect, radii, clip, fade, clipFade: SIMD4<UInt32>
    fileprivate let fadeOrigin: SIMD2<UInt32>
    fileprivate let opacity: UInt32
}

public extension SurfaceDraw {
    var place: SurfacePlace {
        get { surface.place }
        set { surface = surface.placed(newValue) }
    }

    var imageFilter: ImageFilter {
        get { surface.imageFilter }
        set { surface = surface.filtered(newValue) }
    }

    func withPlace(_ value: SurfacePlace) -> Self {
        var draw = self
        draw.place = value
        return draw
    }

    func withImageFilter(_ value: ImageFilter) -> Self {
        var draw = self
        draw.imageFilter = value
        return draw
    }

    func stamp() -> SurfaceStamp { stamp(revision: surface.revision) }

    /// Use the revision captured alongside the image, never a later producer update.
    internal func stamp(revision: UInt64) -> SurfaceStamp {
        func bits(_ v: SIMD4<Float>) -> SIMD4<UInt32> {
            SIMD4(v.x.bitPattern, v.y.bitPattern, v.z.bitPattern, v.w.bitPattern)
        }
        return SurfaceStamp(revision: revision, place: place, filter: imageFilter,
                            fit: fit, beforeInstance: beforeInstance,
                            rect: bits(rect), radii: bits(radii), clip: bits(clip),
                            fade: bits(fade), clipFade: clipFade,
                            fadeOrigin: SIMD2(fadeOrigin.x.bitPattern, fadeOrigin.y.bitPattern),
                            opacity: opacity.bitPattern)
    }
}
