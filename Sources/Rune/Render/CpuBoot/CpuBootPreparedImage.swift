import Foundation
import RuneRef

/// Geometry, atlas bounds and transfer function shared by all rows in one image draw.
/// The scalar sampler remains available for turned images and arbitrary subpixel samples.
struct CpuBootPreparedImage {
    struct Axis {
        let origin: Float
        let extent: Float
        let offset: Float
        let span: Float
        let lower: Int
        let upper: Int

        init(_ i: RenderInstance, axis n: Int, count: Int, wrap: UInt32) {
            origin = wrap <= 1 ? i.rect[n] : i.border[n]
            extent = wrap <= 1 ? i.rect[n + 2] : i.border[n + 2]
            offset = i.uv[n]
            span = i.uv[n + 2]
            if wrap <= 1 {
                // Swift also carries explicit sprite bounds for sub-texel crops.
                let bounded = i.border.z > i.border.x && i.border.w > i.border.y
                let lo = bounded ? i.border[n] : min(offset, offset + span)
                let hi = bounded ? i.border[n + 2] : max(offset, offset + span)
                let low = min(Float(count), max(0, lo))
                let high = min(Float(count), max(0, hi))
                lower = min(count - 1, Int(floorf(low + low * Float.ulpOfOne)))
                upper = min(count - 1, max(lower, Int(ceilf(high - high * Float.ulpOfOne)) - 1))
            } else {
                lower = CpuBootShade.saturatingInt32(offset)
                let last = max(1, CpuBootShade.saturatingInt32(span)) - 1
                upper = Int(Int32(clamping: Int64(lower) + Int64(last)))
            }
        }

        @inline(__always)
        func taps(_ value: Float, wrap: UInt32, nearest: Bool) -> Taps? {
            if wrap <= 1 {
                let coordinate = (value - origin) / extent
                guard coordinate.isFinite else { return nil }
                let t = offset + coordinate * span
                if nearest {
                    let index = min(upper, max(lower, CpuBootShade.saturatingInt32(floorf(t))))
                    return Taps(index, index, 0)
                }
                let clamped = min(Float(upper), max(Float(lower), t - 0.5))
                let base = floorf(clamped)
                let index = Int(base)
                return Taps(index, min(index + 1, upper), clamped - base)
            }
            var local = (value - origin) * span / extent
            guard local.isFinite else { return nil }
            let dimension = upper - lower + 1
            if wrap == 2 {
                local = min(max(local, -1), Float(dimension) + 1)
            } else if abs(local) > 1_048_576 {
                let period = Float(dimension) * (wrap == 4 ? 2 : 1)
                local = fmodf(local, period)
                if local < 0 { local += period }
            }
            if !nearest { local -= 0.5 }
            let base = floorf(local)
            let index = CpuBootShade.saturatingInt32(base)
            let first = lower &+ CpuBootShade.wrapTexel(index, count: dimension, mode: wrap)
            if nearest { return Taps(first, first, 0) }
            let next = index == Int(Int32.max) ? index : index + 1
            let last = lower &+ CpuBootShade.wrapTexel(next, count: dimension, mode: wrap)
            return Taps(first, last, local - base)
        }
    }

    struct Taps {
        let a: Int
        let b: Int
        let fraction: Float

        init(_ a: Int, _ b: Int, _ fraction: Float) {
            self.a = a
            self.b = b
            self.fraction = fraction
        }
    }

    struct Row {
        let y: Float
        let taps: Taps
    }

    let page: CpuBootImage
    let srgbBlend: Bool
    let primaries: ImagePrimaries
    let linearInput: Bool
    let premultiplied: Bool
    let nearest: Bool
    let tint: Bool
    let invert: Bool
    let wrap: UInt32
    let x: Axis
    let y: Axis
    let rectOrigin: SIMD2<Float>
    let half: SIMD2<Float>
    let radii: SIMD4<Float>
    let fill: SIMD4<Float>
    let interior: CpuBootBin.Solid?
    let directOffset: SIMD2<Int>?

    init?(_ i: RenderInstance, page: CpuBootImage, srgbBlend: Bool) {
        guard page.width > 0, page.height > 0, page.width <= Int.max / 4, page.height <= Int.max / 4,
              i.rect.z > 0, i.rect.w > 0,
              (0..<4).allSatisfy({ i.rect[$0].isFinite && i.uv[$0].isFinite }) else { return nil }
        let flags = i.params.z.isFinite ? CpuBootShade.saturatingUInt32(i.params.z + 0.5) : 0
        wrap = i.params.w.isFinite ? CpuBootShade.saturatingUInt32(i.params.w + 0.5) : 0
        if wrap > 1 {
            guard i.border.z > 0, i.border.w > 0,
                  (0..<4).allSatisfy({ i.border[$0].isFinite }) else { return nil }
        }
        self.page = page
        self.srgbBlend = srgbBlend
        tint = flags & IMAGE_FLAG_TINT != 0
        invert = flags & IMAGE_FLAG_INVERT != 0
        primaries = tint ? .srgb : ImagePrimaries(flags: flags)
        linearInput = flags & IMAGE_FLAG_LINEAR != 0
        premultiplied = flags & IMAGE_FLAG_PREMULTIPLIED != 0
        fill = i.fill
        guard tint ? i.fill != .zero : i.fill.w != 0 else { return nil }
        x = Axis(i, axis: 0, count: page.width, wrap: wrap)
        y = Axis(i, axis: 1, count: page.height, wrap: wrap)
        rectOrigin = SIMD2(i.rect.x, i.rect.y)
        half = SIMD2(i.rect.z, i.rect.w) * 0.5
        radii = i.radii
        let integer = abs(i.rect.x) <= 1_048_576 && abs(i.rect.y) <= 1_048_576
            && i.rect.z <= 16_384 && i.rect.w <= 16_384 && i.rect.rounded(.down) == i.rect
        if (0..<4).allSatisfy({ i.radii[$0].isFinite }) {
            var rounded = i.radii
            for n in 0..<4 {
                if rounded[n] < 0 { rounded[n] -= 0.01 }
                else if rounded[n] > 0 { rounded[n] += 0.01 }
            }
            // Keep both sides of the midpoint row conservative for continuous corners.
            if min(rounded.x, rounded.w) < 0 {
                rounded.x = min(rounded.x, rounded.w)
                rounded.w = rounded.x
            }
            if min(rounded.y, rounded.z) < 0 {
                rounded.y = min(rounded.y, rounded.z)
                rounded.z = rounded.y
            }
            let edges = SIMD4(i.rect.x, i.rect.y, i.rect.x + i.rect.z, i.rect.y + i.rect.w)
            interior = CpuBootBin.Solid(edges: edges, radii: rounded, inset: integer ? 0.5 : 0.5005)
        } else {
            interior = nil
        }
        let aligned = isUnitAlignedImage(i)
        nearest = flags & IMAGE_FLAG_NEAREST != 0 || aligned
        if aligned && wrap <= 1 && i.uv.z == i.rect.z && i.uv.w == i.rect.w
            && srgbBlend && !tint && !invert && !linearInput && primaries == .srgb
            && i.fill.w == 1 && interior != nil
            && x.lower <= Int(i.uv.x) && y.lower <= Int(i.uv.y)
            && Int(i.uv.x + i.uv.z) <= x.upper + 1 && Int(i.uv.y + i.uv.w) <= y.upper + 1
            && Int(i.uv.y + i.uv.w) <= page.data.count / (page.width * 4) {
            directOffset = SIMD2(Int(i.uv.x - i.rect.x), Int(i.uv.y - i.rect.y))
        } else {
            directOffset = nil
        }
    }

    @inline(__always)
    func prepareRow(_ index: UInt32) -> Row? {
        let py = Float(index) + 0.5
        guard let taps = y.taps(py, wrap: wrap, nearest: nearest) else { return nil }
        return Row(y: py, taps: taps)
    }

    @inline(__always)
    func texel(_ u: Int, _ v: Int) -> SIMD4<Float> {
        CpuBootShade.imageTexel(page, x: u, y: v, premultiplied: premultiplied,
                                srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput)
    }

    @inline(__always)
    func sample(_ row: Row, at px: Float, interior: Bool) -> SIMD4<Float> {
        guard let tx = x.taps(px, wrap: wrap, nearest: nearest) else { return .zero }
        let ty = row.taps
        var c = texel(tx.a, ty.a)
        if !nearest {
            let top = CpuBootShade.mix4(c, texel(tx.b, ty.a), tx.fraction)
            let bottom = CpuBootShade.mix4(texel(tx.a, ty.b), texel(tx.b, ty.b), tx.fraction)
            c = CpuBootShade.mix4(top, bottom, ty.fraction)
        }
        let cov: Float
        if interior {
            cov = 1
        } else {
            let p = SIMD2(px, row.y) - rectOrigin - half
            cov = CpuBootShade.clamp01(0.5 - CpuBootShade.sdRounded(p, half: half, radii: radii))
        }
        if tint { return fill * (c.w * cov) }
        if invert { c = RefShader.invertImage(c, srgbBlend: srgbBlend) }
        return c * (fill.w * cov)
    }
}

extension CpuBootPreparedImage {
    /// Only a certified interior span on the root BGRA surface reaches this path.
    /// The four-wide copy keeps alpha bytes intact and falls back per translucent texel.
    func blit(_ start: UInt32, _ end: UInt32, y: UInt32, offset: SIMD2<Int>,
              into destination: UnsafeMutablePointer<UInt8>) -> (opaque: UInt64, shaded: UInt64) {
        let sx = Int(start) + offset.x, sy = Int(y) + offset.y
        let n = Int(end - start)
        precondition(sx >= 0 && sy >= 0 && sx + n <= page.width && sy < page.height)
        let first = 4 * (sy * page.width + sx)
        precondition(first + n * 4 <= page.data.count)
        return page.data.withUnsafeBytes { bytes in
            var i = 0
            var shaded: UInt64 = 0
            while i < n {
                #if _endian(little)
                if i + 4 <= n {
                    typealias Quad = SIMD4<UInt32>
                    let rgba = bytes.loadUnaligned(fromByteOffset: first + i * 4, as: Quad.self)
                    if rgba & Quad(repeating: 0xff00_0000) == Quad(repeating: 0xff00_0000) {
                        let ga = rgba & Quad(repeating: 0xff00_ff00)
                        let red = (rgba & Quad(repeating: 0x0000_00ff)) &<< 16
                        let blue = (rgba & Quad(repeating: 0x00ff_0000)) &>> 16
                        UnsafeMutableRawPointer(destination).storeBytes(of: ga | red | blue,
                                                                       toByteOffset: i * 4, as: Quad.self)
                        i += 4
                        continue
                    }
                }
                #endif
                let j = first + i * 4
                let alpha = bytes[j + 3]
                if alpha == 255 {
                    destination[i * 4] = bytes[j + 2]
                    destination[i * 4 + 1] = bytes[j + 1]
                    destination[i * 4 + 2] = bytes[j]
                    destination[i * 4 + 3] = 255
                } else {
                    shaded += 1
                    if alpha != 0 {
                        CpuBootBlend.overRGBA(destination, at: i * 4, c: texel(sx + i, sy))
                    }
                }
                i += 1
            }
            return (UInt64(n) - shaded, shaded)
        }
    }
}
