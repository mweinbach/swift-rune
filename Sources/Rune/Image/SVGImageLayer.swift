import Foundation
#if os(Android)
import Android
#endif

/// An SVG compositing surface. The preflight path creates the same layer graph
/// with no backing pixels, so its allocation checks match native rasterization.
internal final class SVGImageLayer {
    let width: Int
    let height: Int
    var rgba: [UInt8]

    init(width: Int, height: Int, render: Bool) {
        self.width = width
        self.height = height
        rgba = render ? Array(repeating: 0, count: width * height * 4) : []
    }

    func clear() {
        rgba.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
    }

    /// Source-over in unassociated color, matching SVGIconRenderer.
    private func over(_ index: Int, source: SVGImageLayer, pixel: Int, opacity: Float) {
        let alpha = Float(source.rgba[pixel + 3]) * opacity
        if alpha <= 0 { return }
        let remaining = Float(rgba[index + 3]) * (1 - alpha / 255)
        let result = (alpha + remaining).rounded(.toNearestOrEven)
        guard result > 0 else { return }
        for channel in 0..<3 {
            let value = Float(source.rgba[pixel + channel]) * alpha + Float(rgba[index + channel]) * remaining
            // The compositing target stores premultiplied eight-bit colors.
            let stored = (value / 255).rounded(.toNearestOrEven)
            rgba[index + channel] = UInt8(clamping: Int((stored * 255 / result).rounded()))
        }
        rgba[index + 3] = UInt8(clamping: Int(result.rounded()))
    }

    func composite(_ source: SVGImageLayer, x: Int, y: Int, opacity: Float, blend: String? = nil) {
        guard !rgba.isEmpty else { return }
        let left = max(0, x), top = max(0, y)
        let right = min(width, x + source.width), bottom = min(height, y + source.height)
        guard left < right, top < bottom else { return }
        for row in top..<bottom {
            for column in left..<right {
                let index = (row * width + column) * 4
                let pixel = ((row - y) * source.width + (column - x)) * 4
                if let blend {
                    var foreground = source.read(pixel, linear: false)
                    foreground.w *= opacity
                    guard foreground.w > 0 else { continue }
                    let backdrop = read(index, linear: false)
                    let value = SVGImageFilter.Primitive.blendOver(foreground, backdrop, mode: blend)
                    write(index, value, linear: false)
                } else {
                    over(index, source: source, pixel: pixel, opacity: opacity)
                }
            }
        }
    }

    func applyMask(_ mask: SVGImageLayer, luminance: Bool) {
        for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i + 3] != 0 {
            var alpha = Float(mask.rgba[i + 3]) / 255
            if luminance {
                let r = Float(mask.rgba[i]), g = Float(mask.rgba[i + 1]), b = Float(mask.rgba[i + 2])
                alpha *= (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
            }
            rgba[i + 3] = UInt8(clamping: Int((Float(rgba[i + 3]) * alpha).rounded()))
        }
    }

    func paint(_ tile: SVGImageLayer, through mask: SVGImageLayer, toTile matrix: GTransform) {
        guard !rgba.isEmpty else { return }
        let w = Float(tile.width), h = Float(tile.height)
        for y in 0..<height {
            for x in 0..<width {
                let pixel = (y * width + x) * 4
                let alpha = mask.rgba[pixel + 3]
                if alpha == 0 { continue }
                let p = matrix.transformPoint(.init(x: Float(x) + 0.5, y: Float(y) + 0.5))
                guard p.x.isFinite, p.y.isFinite else { continue }
                let u = Int(floor(p.x).truncatingRemainder(dividingBy: w))
                let v = Int(floor(p.y).truncatingRemainder(dividingBy: h))
                let index = (v < 0 ? v + tile.height : v) * tile.width + (u < 0 ? u + tile.width : u)
                over(pixel, source: tile, pixel: index * 4, opacity: Float(alpha) / 255)
            }
        }
    }

    /// Gaussian filtering uses a four-step recursive approximation at small
    /// radii and five sliding box averages from two pixels up.
    /// The recursive path retains a single Float channel
    /// between axes to avoid quantizing faint alpha twice.
    static func recursive(_ x: Float, _ y: Float) -> Bool {
        let value = max(x, y)
        return value >= 0.05 && value < 2
    }

    func blur(_ sigmaX: Float, _ sigmaY: Float) {
        guard !rgba.isEmpty else { return }
        func deviation(_ value: Float) -> Double { value >= 0.05 ? min(1_000_000, Double(value)) : 0 }
        let sx = deviation(sigmaX), sy = deviation(sigmaY)
        guard sx > 0 || sy > 0 else { return }
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = Int(rgba[i + 3])
            for c in i..<(i + 3) { rgba[c] = UInt8((Int(rgba[c]) * alpha + 127) / 255) }
        }
        if Self.recursive(sigmaX, sigmaY) {
            recursiveBlur(sx, sy)
        } else {
            let horizontal = Self.boxRadii(sx), vertical = Self.boxRadii(sy)
            for i in horizontal.indices {
                if vertical[i] > 0 { boxBlur(radius: vertical[i], horizontal: false) }
                if horizontal[i] > 0 { boxBlur(radius: horizontal[i], horizontal: true) }
            }
        }
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = Int(rgba[i + 3])
            for c in i..<(i + 3) {
                rgba[c] = alpha == 0 ? 0 : UInt8(clamping: (Int(rgba[c]) * 255 + alpha / 2) / alpha)
            }
        }
    }

    private static func boxRadii(_ sigma: Double) -> [Int] {
        let variance = 12 * sigma * sigma
        var lower = Int(sqrt(variance / 5) + 1)
        if lower.isMultiple(of: 2) { lower -= 1 }
        let w = Double(lower)
        let bands = ((5 * (w * w + 4 * w + 3) - variance) / (4 * (w + 1))).rounded()
        return (0..<5).map { Double($0) < bands ? lower / 2 : lower / 2 + 1 }
    }

    private func boxBlur(radius: Int, horizontal: Bool) {
        let length = horizontal ? width : height
        let step = horizontal ? 4 : width * 4
        let count = horizontal ? height : width
        let divisor = radius * 2 + 1
        var line = [Int](repeating: 0, count: length)
        for n in 0..<count {
            let first = horizontal ? n * width * 4 : n * 4
            for channel in 0..<4 {
                let base = first + channel
                var sum = 0
                for i in 0..<length {
                    line[i] = Int(rgba[base + i * step])
                    if i <= radius { sum += line[i] }
                }
                for i in 0..<length {
                    rgba[base + i * step] = UInt8((sum + radius) / divisor)
                    if i >= radius { sum -= line[i - radius] }
                    if i + radius + 1 < length { sum += line[i + radius + 1] }
                }
            }
        }
    }

    private func recursiveBlur(_ sx: Double, _ sy: Double) {
        var plane = [Float](repeating: 0, count: width * height)
        let passes = [(sx, width, height, 1), (sy, height, width, width)]
        for channel in 0..<4 {
            for i in plane.indices { plane[i] = Float(rgba[4 * i + channel]) }
            var gain = 1.0
            for (sigma, length, lines, step) in passes where sigma > 0 {
                let lambda = sigma * sigma / 8
                let feedback = (2 * lambda) / (1 + 2 * lambda + sqrt(1 + 4 * lambda))
                let weight = Float(feedback)
                gain *= pow(feedback / lambda, 4)
                for line in 0..<lines {
                    let base = step == 1 && length == width ? line * width : line
                    for _ in 0..<4 {
                        for i in 1..<length {
                            let idx = base + i * step
                            plane[idx] += weight * plane[idx - step]
                        }
                        for i in (1..<length).reversed() {
                            let idx = base + i * step
                            plane[idx - step] += weight * plane[idx]
                        }
                    }
                }
            }
            for i in plane.indices { rgba[4 * i + channel] = UInt8(clamping: Int(plane[i] * Float(gain))) }
        }
    }
}
