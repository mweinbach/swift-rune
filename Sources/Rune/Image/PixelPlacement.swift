// MARK: - Sub-Pixel / Non-Finite Safe Image Placement (`rune_image::pixels::{fit, fit_in}`)

/// Safe image placement and crop-window geometry matching `rune_image::pixels::{fit, fit_in}`.
public enum ImagePlacement: Sendable {
    /// Where an image of `size` texels draws in `rect` (`[x, y, w, h]`, device pixels) and which
    /// normalized window `[x0, y0, x1, y1]` of it shows.
    /// Safe against sub-pixel (`< 1.0`), zero, negative, and non-finite boxes (`#1610`).
    public static func fit(
        _ fit: SurfaceFit?,
        place: SurfacePlace = .centered,
        rect: SIMD4<Float>,
        size: (UInt32, UInt32)
    ) -> (rect: SIMD4<Float>, uvWindow: SIMD4<Float>) {
        fitIn(fit, place: place, rect: rect, size: size, snapWeight: 1.0)
    }

    /// Placement with continuous blend `snapWeight` between exact and pixel-snapped rest layout.
    public static func fitIn(
        _ fit: SurfaceFit?,
        place: SurfacePlace = .centered,
        rect: SIMD4<Float>,
        size: (UInt32, UInt32),
        snapWeight: Float
    ) -> (rect: SIMD4<Float>, uvWindow: SIMD4<Float>) {
        fitInExact(fit, place: place, rect: rect, exactSize: SIMD2(rect.z, rect.w), size: size, snapWeight: snapWeight)
    }

    /// Fit against the unsnapped physical size, then map into the snapped box.
    /// A spare fraction of a device pixel is absorbed so equal-aspect images
    /// stay flush while either edge moves across a pixel boundary.
    public static func fitInExact(
        _ fit: SurfaceFit?, place: SurfacePlace = .centered,
        rect: SIMD4<Float>, exactSize: SIMD2<Float>, size: (UInt32, UInt32), snapWeight: Float = 1
    ) -> (rect: SIMD4<Float>, uvWindow: SIMD4<Float>) {
        let whole = SIMD4<Float>(0, 0, 1, 1)
        let x = rect.x
        let y = rect.y
        let w = rect.z
        let h = rect.w
        let iw = Float(size.0)
        let ih = Float(size.1)
        guard let fit, iw > 0, ih > 0, w.isFinite, h.isFinite, w > 0, h > 0 else {
            return (rect, whole)
        }
        let (kx, ky) = place.share
        let u: Float
        if abs(w - w.rounded()) < 1.0 / 512.0 && abs(h - h.rounded()) < 1.0 / 512.0 && !snapWeight.isNaN {
            u = min(max(snapWeight, 0.0), 1.0)
        } else {
            u = 0.0
        }
        func blend(_ exact: SIMD4<Float>, _ snapped: SIMD4<Float>) -> SIMD4<Float> {
            if u <= 0.0 { return exact }
            if u >= 1.0 { return snapped }
            return exact + (snapped - exact) * u
        }
        func window(span: Float, share: Float) -> (Float, Float) {
            if share == 0.5 {
                return ((1.0 - span) * 0.5, (1.0 + span) * 0.5)
            }
            let a = (1.0 - span) * share
            return (a, a + span)
        }

        if place.unscaled {
            let dw = min(iw, w)
            let dh = min(ih, h)
            let sx = dw / iw
            let sy = dh / ih
            let (x0, x1) = window(span: sx, share: kx)
            let (y0, y1) = window(span: sy, share: ky)
            let exact = SIMD4<Float>(x + (w - dw) * kx, y + (h - dh) * ky, dw, dh)
            let snapped = SIMD4<Float>(x + ((w - dw) * kx).rounded(), y + ((h - dh) * ky).rounded(), dw, dh)
            return (blend(exact, snapped), SIMD4<Float>(x0, y0, x1, y1))
        }

        if fit == .stretch { return (rect, whole) }

        if fit == .fit {
            let valid = exactSize.x.isFinite && exactSize.y.isFinite && exactSize.x > 0 && exactSize.y > 0
            let (we, he) = valid ? (Double(exactSize.x), Double(exactSize.y)) : (Double(w), Double(h))
            let (iw64, ih64) = (Double(size.0), Double(size.1))
            let (ew, eh) = we * ih64 <= he * iw64 ? (we, we * ih64 / iw64) : (he * iw64 / ih64, he)
            let minW = min(w, 1.0), minH = min(h, 1.0)
            let dw = min(w, max(minW, Float(we == Double(w) ? ew : Double(w) * (ew / we))))
            let dh = min(h, max(minH, Float(he == Double(h) ? eh : Double(h) * (eh / he))))
            let exact = SIMD4<Float>(x + (w - dw) * kx, y + (h - dh) * ky, dw, dh)
            if u <= 0.0 { return (exact, whole) }
            let sw = we - ew < 1 ? w : min(max(Float(ew).rounded(), minW), w)
            let sh = he - eh < 1 ? h : min(max(Float(eh).rounded(), minH), h)
            let snapped = SIMD4<Float>(x + ((w - sw) * kx).rounded(), y + ((h - sh) * ky).rounded(), sw, sh)
            return (blend(exact, snapped), whole)
        }

        let k = max(w / iw, h / ih)
        guard k > 0.0 && k.isFinite else {
            return (rect, whole)
        }
        let sx = min(max(w / (iw * k), 0.0), 1.0)
        let sy = min(max(h / (ih * k), 0.0), 1.0)
        let (x0, x1) = window(span: sx, share: kx)
        let (y0, y1) = window(span: sy, share: ky)
        return (rect, SIMD4<Float>(x0, y0, x1, y1))
    }
    internal static func map(_ window: SIMD4<Float>, into uv: SIMD4<Float>) -> SIMD4<Float> {
        guard window != SIMD4<Float>(0, 0, 1, 1) else { return uv }
        let span = SIMD4(uv.z - uv.x, uv.w - uv.y, uv.z - uv.x, uv.w - uv.y)
        return SIMD4(uv.x, uv.y, uv.x, uv.y) + window * span
    }
}

extension SurfacePlace {
    public static func anchored(_ horizontal: Align, _ vertical: Align) -> SurfacePlace {
        SurfacePlace(anchor: (horizontal, vertical))
    }

    public func withUnscaled(_ enabled: Bool) -> SurfacePlace {
        var place = self
        place.unscaled = enabled
        return place
    }
}

public extension SurfaceFit {
    /// The drawn rectangle in element-local points and the visible normalized crop [x0, y0, x1, y1].
    /// Use the window scale to match the device-pixel snapping applied by `El.pixelsFit`.
    func placement(
        _ place: SurfacePlace = .centered, elementSize: SIMD2<Float>, imageSize: (UInt32, UInt32),
        scale: Float = 1, snapWeight: Float = 1
    ) -> (rect: SIMD4<Float>, crop: SIMD4<Float>)? {
        guard let (rect, crop) = pixelPlacement(place, elementSize, imageSize, scale, snapWeight) else { return nil }
        let logical = rect / scale
        guard logical.x.isFinite, logical.y.isFinite, logical.z.isFinite, logical.w.isFinite,
              logical.z > 0, logical.w > 0 else { return nil }
        return (logical, crop)
    }

    /// Invert the painted crop. With `clamped` enabled, a drag into the letterbox stays
    /// on the nearest visible source edge.
    func sourcePoint(
        _ point: SIMD2<Float>, place: SurfacePlace = .centered, elementSize: SIMD2<Float>,
        imageSize: (UInt32, UInt32), scale: Float = 1, clamped: Bool = false, snapWeight: Float = 1
    ) -> SIMD2<Float>? {
        guard point.x.isFinite, point.y.isFinite,
              let (rect, crop) = pixelPlacement(place, elementSize, imageSize, scale, snapWeight) else { return nil }
        let p = point * scale
        let right = rect.x + rect.z, bottom = rect.y + rect.w
        guard right.isFinite, bottom.isFinite else { return nil }
        if !clamped && (p.x < rect.x || p.x > right || p.y < rect.y || p.y > bottom) { return nil }
        func fraction(_ value: Float, start: Float, end: Float, span: Float) -> Float {
            if value <= start { return 0 }
            if value >= end { return 1 }
            return min(1, max(0, (value - start) / span))
        }
        let x = fraction(p.x, start: rect.x, end: right, span: rect.z)
        let y = fraction(p.y, start: rect.y, end: bottom, span: rect.w)
        let loX = crop.x * Float(imageSize.0), hiX = crop.z * Float(imageSize.0)
        let loY = crop.y * Float(imageSize.1), hiY = crop.w * Float(imageSize.1)
        let sx = min(hiX, max(loX, loX + (hiX - loX) * x))
        let sy = min(hiY, max(loY, loY + (hiY - loY) * y))
        return sx.isFinite && sy.isFinite ? SIMD2(sx, sy) : nil
    }

    private func pixelPlacement(_ place: SurfacePlace, _ elementSize: SIMD2<Float>, _ imageSize: (UInt32, UInt32),
                                _ scale: Float, _ snapWeight: Float) -> (SIMD4<Float>, SIMD4<Float>)? {
        let size = elementSize * scale
        guard scale > 0, scale.isFinite, size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0,
              imageSize.0 > 0, imageSize.1 > 0 else { return nil }
        let (rect, crop) = ImagePlacement.fitIn(
            self, place: place, rect: SIMD4(0, 0, size.x, size.y), size: imageSize, snapWeight: snapWeight
        )
        guard rect.x.isFinite, rect.y.isFinite, rect.z.isFinite, rect.w.isFinite,
              crop.x.isFinite, crop.y.isFinite, crop.z.isFinite, crop.w.isFinite,
              rect.z > 0, rect.w > 0, crop.z > crop.x, crop.w > crop.y else { return nil }
        return (rect, crop)
    }
}


/// Both reference and GPU paths use this result to choose the same mip and
/// apply the same source crop or screen-space tile geometry.
internal struct ImageDrawGeometry {
    let rect: SIMD4<Float>
    let crop: SIMD4<Float>
    let tile: SIMD4<Float>?
    let wrap: Float
    let mipSize: SIMD2<Float>
    let snapCropOrigin: Bool

    init?(
        box: SIMD4<Float>, exactSize: SIMD2<Float>, size: (UInt32, UInt32),
        fit: SurfaceFit?, place: SurfacePlace, snapWeight: Float,
        tile spec: (rect: [Float], mode: PixelsWrap)?, scale: SIMD2<Float>
    ) {
        snapCropOrigin = place.snapCropOrigin && spec == nil
        if let spec {
            guard spec.rect.count >= 4 else { return nil }
            let bounds = SIMD4(box.x + spec.rect[0] * scale.x, box.y + spec.rect[1] * scale.y,
                               spec.rect[2] * scale.x, spec.rect[3] * scale.y)
            guard bounds.x.isFinite, bounds.y.isFinite, bounds.z.isFinite, bounds.w.isFinite,
                  bounds.z > 0, bounds.w > 0 else { return nil }
            rect = box
            crop = SIMD4(0, 0, 1, 1)
            tile = bounds
            mipSize = SIMD2(bounds.z, bounds.w)
            switch spec.mode {
            case .extend: wrap = Float(IMAGE_WRAP_EXTEND)
            case .repeat: wrap = Float(IMAGE_WRAP_REPEAT)
            case .mirror: wrap = Float(IMAGE_WRAP_MIRROR)
            }
        } else {
            (rect, crop) = ImagePlacement.fitInExact(
                fit, place: place, rect: box, exactSize: exactSize, size: size, snapWeight: snapWeight
            )
            guard crop.z > crop.x, crop.w > crop.y else { return nil }
            tile = nil
            wrap = 1
            mipSize = SIMD2(rect.z / (crop.z - crop.x), rect.w / (crop.w - crop.y))
        }
        guard rect.z > 0, rect.w > 0, mipSize.x.isFinite, mipSize.y.isFinite else { return nil }
    }

    func uv(in edges: SIMD4<Float>) -> SIMD4<Float> {
        guard snapCropOrigin, crop != SIMD4(0, 0, 1, 1) else { return ImagePlacement.map(crop, into: edges) }
        let w = edges.z - edges.x, h = edges.w - edges.y
        // Keep the origin in this atlas slot even for a sub-texel crop
        // anchored at the far edge of an image.
        let x = edges.x + min((crop.x * w).rounded(), max(0, w - 1))
        let y = edges.y + min((crop.y * h).rounded(), max(0, h - 1))
        return SIMD4(x, y, x + (crop.z - crop.x) * w, y + (crop.w - crop.y) * h)
    }

    func bounds(in edges: SIMD4<Float>) -> SIMD4<Float> {
        if let tile { return tile }
        guard crop != SIMD4(0, 0, 1, 1) else { return .zero }
        guard snapCropOrigin else { return edges }
        // The whole-texel sampler clamps each tap to the cropped image.
        // A span smaller than one texel samples just its starting texel.
        let uv = uv(in: edges)
        let w = (crop.z - crop.x) * (edges.z - edges.x)
        let h = (crop.w - crop.y) * (edges.w - edges.y)
        return SIMD4(uv.x, uv.y, min(edges.z, uv.x + max(1, w.rounded(.down))),
                     min(edges.w, uv.y + max(1, h.rounded(.down))))
    }

    func radii(_ radii: SIMD4<Float>, fitted: Bool) -> SIMD4<Float> {
        guard fitted && tile == nil else { return radii }
        let r = min(rect.z, rect.w) * 0.5
        return SIMD4(min(radii.x, r), min(radii.y, r), min(radii.z, r), min(radii.w, r))
    }
}
