import Foundation

extension SVGImageFilter.Primitive {
    struct Kernel {
        private let width: Int, height: Int, tx: Int, ty: Int
        private let weights: [Float]
        private let divisor: Float, bias: Float
        private let keepAlpha: Bool
        private let edge: String
        var sampleCount: Int { weights.count }

        init?(_ fields: SVGAttributes) {
            let order = SVGIconRenderer.parseNumbers(fields["order"] ?? "3")
            guard let width = Int(exactly: (order.first ?? 0).rounded(.towardZero)),
                  let height = Int(exactly: (order.last ?? 0).rounded(.towardZero)),
                  width > 0, height > 0 else { return nil }
            let weights = SVGIconRenderer.parseNumbers(fields["kernelMatrix"] ?? "")
            guard height <= weights.count / width, width * height == weights.count else { return nil }
            let x = Renderer.numeric(fields["targetX"], default: Float(width / 2))
            let y = Renderer.numeric(fields["targetY"], default: Float(height / 2))
            guard let tx = Int(exactly: x.rounded(.towardZero)), let ty = Int(exactly: y.rounded(.towardZero)),
                  tx >= 0 && tx < width && ty >= 0 && ty < height else { return nil }
            let sum = (weights.reduce(0, +) * 1_000_000).rounded() / 1_000_000
            let divisor = Renderer.numeric(fields["divisor"], default: sum == 0 ? 1 : sum)
            guard divisor.isFinite && divisor != 0 else { return nil }
            self.width = width
            self.height = height
            self.tx = tx
            self.ty = ty
            self.weights = weights
            self.divisor = divisor
            bias = Renderer.numeric(fields["bias"])
            keepAlpha = fields["preserveAlpha"] == "true"
            edge = fields["edgeMode"] ?? "duplicate"
        }

        func process(_ input: Filter.Input, output: SVGImageLayer, area: Region, extent: Region, linear: Bool) {
            func address(_ index: Int, _ lo: Int, _ hi: Int) -> Int {
                switch edge {
                case "none": return index
                case "wrap":
                    let offset = (index - lo) % (hi - lo)
                    return offset < 0 ? hi + offset : lo + offset
                default: return min(hi - 1, max(lo, index))
                }
            }
            output.generate(area, linear: linear) { x, y in
                var value = Pixel.zero
                var index = weights.count
                for row in 0..<height {
                    let yy = address(y - ty + row, extent.y, extent.w)
                    for column in 0..<width {
                        index -= 1
                        let factor = weights[index]
                        if factor == 0 { continue }
                        let xx = address(x - tx + column, extent.x, extent.z)
                        let sample = keepAlpha ? input.straight8(xx, yy, linear: linear)
                                               : Filter.premultiply(input.read(xx, yy, linear: linear))
                        value += sample * factor
                    }
                }
                value /= divisor
                let alpha = keepAlpha ? input.read(x, y, linear: linear).w : value.w + bias
                value += bias * alpha
                value.w = Filter.unit(alpha)
                // The kernel writes associated bytes. Round the channels
                // before dividing by the rounded coverage, preserving faint
                // highlights at translucent edges.
                if keepAlpha { return value }
                let stored = (255 * value).rounded(.toNearestOrAwayFromZero) / 255
                return Filter.straight(stored)
            }
        }
    }

    func displace(input: Filter.Input, map: Filter.Input, output: SVGImageLayer, area: Region, scale: SIMD2<Float>) {
        func channel(_ name: String?) -> Int {
            switch name { case "R": 0; case "G": 1; case "B": 2; default: 3 }
        }
        let xc = channel(fields["xChannelSelector"]), yc = channel(fields["yChannelSelector"])
        let distance = scale * Renderer.numeric(fields["scale"])
        output.generate(area, linear: linear) { x, y in
            let step = map.straight8(x, y, linear: linear)
            let tx = Float(x) + (step[xc] - 0.5) * distance.x
            let ty = Float(y) + (step[yc] - 0.5) * distance.y
            guard let u = Int(exactly: tx.rounded()), let v = Int(exactly: ty.rounded()) else { return .zero }
            return input.read(u, v, linear: linear)
        }
    }

    func morphology(input: Filter.Input, output: SVGImageLayer, extent: Region, scale: SIMD2<Float>) {
        let values = SVGIconRenderer.parseNumbers(fields["radius"] ?? "1")
        let dilate = fields["operator"] == "dilate"
        let width = extent.z - extent.x, height = extent.w - extent.y
        func radius(_ value: Float?, _ scale: Float, _ edge: Int) -> Int {
            let radius = value.flatMap { $0 > 0 ? $0 : nil } ?? 1
            return Int(min(Float(edge - 1), (radius * scale).rounded()))
        }
        let rx = radius(values.first, scale.x, width)
        let ry = radius(values.last, scale.y, height)
        output.generate(extent, linear: false) { x, y in Filter.premultiply(input.read(x, y, linear: linear)) }
        output.extrema(extent, horizontal: true, radius: rx, dilate: dilate)
        output.extrema(extent, horizontal: false, radius: ry, dilate: dilate)
        for y in extent.y..<extent.w {
            for x in extent.x..<extent.z {
                let i = 4 * (y * output.width + x)
                output.write(i, Filter.straight(output.read(i, linear: false)), linear: linear)
            }
        }
    }
}

private extension SVGImageLayer {
    /// A monotone deque gives the sliding min/max of each premultiplied
    /// channel in linear time even when the radius spans the entire image.
    func extrema(_ extent: SVGImageFilter.Region, horizontal: Bool, radius: Int, dilate: Bool) {
        guard radius > 0 else { return }
        let length = horizontal ? extent.z - extent.x : extent.w - extent.y
        let lines = horizontal ? extent.w - extent.y : extent.z - extent.x
        let step = horizontal ? 4 : 4 * width
        let origin = 4 * (extent.y * width + extent.x)
        var deque = [(index: Int, value: UInt8)](repeating: (0, 0), count: length)
        for line in 0..<lines {
            let first = origin + (horizontal ? 4 * width : 4) * line
            for channel in 0..<4 {
                let start = first + channel
                var head = 0, tail = 0, next = 0
                for i in 0..<length {
                    while head < tail && deque[head].index < i - radius { head += 1 }
                    while next <= i + radius && next < length {
                        let value = rgba[start + step * next]
                        while head < tail {
                            let end = deque[tail - 1].value
                            if dilate ? end > value : end < value { break }
                            tail -= 1
                        }
                        deque[tail] = (next, value)
                        tail += 1
                        next += 1
                    }
                    rgba[start + step * i] = deque[head].value
                }
            }
        }
    }
}
