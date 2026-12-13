import Foundation
#if os(Android)
import Android
#endif

/// The SVG turbulence algorithm uses a single seeded lattice and four
/// independent sets of normalized gradients, one per color component.
private struct SVGNoise {
    private var permutation = Array(0..<256)
    private var gx = [SIMD4<Double>](repeating: .zero, count: 256)
    private var gy = [SIMD4<Double>](repeating: .zero, count: 256)

    init(seed: Float) {
        let modulus: Int64 = 2_147_483_647
        let raw = Int64(max(-2_147_483_648, min(2_147_483_647, Double(seed))))
        var state = raw <= 0 ? (-raw) % (modulus - 1) + 1 : min(modulus - 1, raw)
        func next() -> Int {
            state = (state * 16_807) % modulus
            return Int(state)
        }
        for channel in 0..<4 {
            for cell in 0..<256 {
                let x = Double(next() % 512 - 256)
                let y = Double(next() % 512 - 256)
                let length = max(1, sqrt(x * x + y * y))
                gx[cell][channel] = x / length
                gy[cell][channel] = y / length
            }
        }
        for cell in (1..<256).reversed() { permutation.swapAt(cell, next() % 256) }
    }

    private struct Axis {
        let low: Int, high: Int
        let distance: Double, weight: Double

        init(_ position: Double, period: Double, wrap: Double) {
            let shifted = position + 4_096
            let edge = floor(shifted)
            func cell(_ index: Double) -> Int {
                let local = index >= wrap ? index - period : index
                return Int(local.truncatingRemainder(dividingBy: 256)) & 255
            }
            low = cell(edge)
            high = cell(edge + 1)
            distance = shifted - edge
            weight = distance * distance * (3 - 2 * distance)
        }
    }

    private func noise(_ u: Axis, _ v: Axis) -> SIMD4<Double> {
        func value(_ col: Int, _ row: Int, _ x: Double, _ y: Double) -> SIMD4<Double> {
            let index = permutation[(permutation[col] + row) & 255]
            return gx[index] * x + gy[index] * y
        }
        let x = u.distance, y = v.distance
        let a = value(u.low, v.low, x, y)
        let b = value(u.high, v.low, x - 1, y)
        let c = value(u.low, v.high, x, y - 1)
        let d = value(u.high, v.high, x - 1, y - 1)
        let top = a + u.weight * (b - a)
        let bottom = c + u.weight * (d - c)
        return top + v.weight * (bottom - top)
    }

    func evaluate(_ location: SIMD2<Double>, count: Int, fractal: Bool,
                  period: SIMD2<Double>, threshold: SIMD2<Double>) -> SIMD4<Float> {
        guard location.x.isFinite && location.y.isFinite else { return .zero }
        var sum = SIMD4<Double>.zero
        var scale = 1.0
        for _ in 0..<count {
            let u = Axis(location.x * scale, period: period.x * scale, wrap: 4_096 + threshold.x * scale)
            let v = Axis(location.y * scale, period: period.y * scale, wrap: 4_096 + threshold.y * scale)
            var sample = noise(u, v)
            if !fractal { for c in 0..<4 { sample[c] = abs(sample[c]) } }
            sum += sample / scale
            scale *= 2
        }
        return SIMD4<Float>(fractal ? (sum + 1) * 0.5 : sum)
    }
}

extension SVGImageFilter.Primitive {
    var octaveCount: Int {
        // Additional octaves have less than one Float ULP of influence on
        // the final eight-bit channel, regardless of the requested scale.
        Int(min(32, max(0, Renderer.numeric(fields["numOctaves"], default: 1).rounded())))
    }

    func turbulence(output: SVGImageLayer, area: Region, extent: Region, transform: GTransform) {
        let sx = Double(hypot(transform.xx, transform.xy)), sy = Double(hypot(transform.yx, transform.yy))
        guard sx > 0 && sy > 0 else { return }
        let stitch = fields["stitchTiles"] == "stitch"
        let size = SIMD2(Double(extent.z - extent.x), Double(extent.w - extent.y))
        let values = SVGIconRenderer.parseNumbers(fields["baseFrequency"] ?? "")
        func frequency(_ raw: Float?, length: Double) -> Double {
            let value = max(0, Double(raw ?? 0))
            guard stitch, value > 0 else { return value }
            let low = floor(length * value) / length, high = ceil(length * value) / length
            return value / low < high / value ? low : high
        }
        let frequencies = SIMD2(frequency(values.first, length: size.x), frequency(values.last, length: size.y))
        let period = stitch ? (frequencies * size).rounded(.toNearestOrAwayFromZero) : .zero
        let noise = SVGNoise(seed: Renderer.numeric(fields["seed"]))
        let count = octaveCount, fractal = fields["type"] == "fractalNoise"
        output.generate(area, linear: linear) { x, y in
            let position = SIMD2((Double(x) - Double(transform.tx)) / sx, (Double(y) - Double(transform.ty)) / sy)
            let tile = SIMD2(Double(x - extent.x), Double(y - extent.y))
            let thresholds = (tile * frequencies + period).rounded(.down)
            let sample = noise.evaluate(position * frequencies, count: count, fractal: fractal,
                                        period: period, threshold: thresholds)
            return (sample * 255).rounded(.toNearestOrAwayFromZero) / 255
        }
    }
}
