import Foundation
#if os(Android)
import Android
#endif
import RuneRef

extension SVGImageFilter {
    typealias Pixel = SIMD4<Float>
    typealias Region = SIMD4<Int>

    struct Input {
        var image: SVGImageLayer
        var area: Region
        var alphaOnly = false
        var workingLinear = false
        var tile: Region?

        @inline(__always) func read(_ x: Int, _ y: Int, linear: Bool) -> Pixel {
            guard x >= area.x && x < area.z && y >= area.y && y < area.w else { return .zero }
            let index = 4 * (y * image.width + x)
            let alpha = Float(image.rgba[index + 3]) / 255
            if alphaOnly || alpha == 0 { return Pixel(0, 0, 0, alpha) }
            return image.read(index, linear: linear, fromLinear: workingLinear)
        }

        /// Color transforms and displacement maps operate on unassociated bytes.
        @inline(__always) func straight8(_ x: Int, _ y: Int, linear: Bool) -> Pixel {
            (read(x, y, linear: linear) * 255).rounded(.toNearestOrAwayFromZero) / 255
        }
    }

    static let linearComponents = (0...255).map { Int((RefShader.srgbToLinear(Float($0) / 255) * 255).rounded()) }
    static let srgbComponents = (0...255).map { Int((RefShader.linearToSRGB(Float($0) / 255) * 255).rounded()) }

    @inline(__always) static func unit(_ value: Float) -> Float {
        if value.isNaN || value <= 0 { return 0 }
        return min(value, 1)
    }

    @inline(__always) static func premultiply(_ value: Pixel) -> Pixel {
        Pixel(value.x * value.w, value.y * value.w, value.z * value.w, value.w)
    }

    @inline(__always) static func straight(_ value: Pixel) -> Pixel {
        guard value.w > 0 else { return .zero }
        return Pixel(value.x / value.w, value.y / value.w, value.z / value.w, value.w)
    }

    private func pixels(_ rect: GRect, transform: GTransform, within outer: Region) throws -> Region {
        guard let box = Renderer.mapped(rect, with: transform) else { throw ImageLoadError("invalid SVG filter bounds") }
        func clip(_ value: Float, _ lower: Int, _ upper: Int) -> Int {
            Int(max(Float(lower), min(Float(upper), value)))
        }
        let left = floor(box.left), top = floor(box.top)
        return Region(clip(left, outer.x, outer.z), clip(top, outer.y, outer.w),
                      clip(left + ceil(box.width), outer.x, outer.z), clip(top + ceil(box.height), outer.y, outer.w))
    }

    func apply(
        to source: SVGImageLayer, transform: GTransform, images: [Int: SVGImageLayer], budget: Renderer.Budget
    ) throws {
        let size = Region(0, 0, source.width, source.height)
        let extent = try pixels(region, transform: transform, within: size)
        let sx = hypot(transform.xx, transform.xy), sy = hypot(transform.yx, transform.yy)
        let scale = units * SIMD2(sx, sy)
        guard scale.x.isFinite, scale.y.isFinite else { throw ImageLoadError("invalid SVG filter transform") }
        let original = Input(image: source, area: extent)
        var last = original
        var saved: [String: Input] = [:]
        var nextName = 1
        func resolve(_ name: String?) -> Input {
            guard let name else { return last }
            switch name {
            case "SourceGraphic", "BackgroundImage", "BackgroundAlpha", "FillPaint", "StrokePaint": return original
            case "SourceAlpha": return Input(image: source, area: extent, alphaOnly: true)
            default: return saved[name] ?? last
            }
        }
        for primitive in primitives {
            let fields = primitive.fields
            let subregion = try pixels(primitive.region, transform: transform, within: extent)
            // feOffset translates all available pixels. Its named result
            // inherits a referenced input's tile rectangle for feTile.
            let offset = primitive.tag == "feOffset"
            let area = offset ? extent : subregion
            let input = resolve(fields["in"])
            let second = resolve(fields["in2"])
            let linear = primitive.linear
            let output: SVGImageLayer
            if let id = primitive.imageNode, let image = images[id] {
                output = image
            } else {
                output = try budget.layer(width: source.width, height: source.height)
            }
            var result = Input(image: output, area: area)
            // Keep a linear filter chain in its working space. Repeated
            // encoding through sRGB discards precision in faint colors.
            switch primitive.tag {
            case "feFlood", "feImage", "feTile": break
            case "feOffset": result.workingLinear = input.workingLinear
            default: result.workingLinear = linear
            }
            if offset {
                result.tile = input.image === source ? subregion : (input.tile ?? input.area)
            }
            let width = area.z - area.x, height = area.w - area.y
            if width > 0 && height > 0 {
                let kernel = primitive.tag == "feConvolveMatrix" ? Primitive.Kernel(fields) : nil
                let count: Int
                switch primitive.tag {
                case "feMerge": count = max(1, primitive.children.count)
                case "feTurbulence": count = max(1, primitive.octaveCount)
                case "feDiffuseLighting", "feSpecularLighting": count = 9
                default: count = kernel?.sampleCount ?? 1
                }
                try budget.sample(width, height, count: count)
                if primitive.tag == "feGaussianBlur" || primitive.tag == "feDropShadow" {
                    let sigma = primitive.deviation(scale: scale)
                    if SVGImageLayer.recursive(sigma.x, sigma.y) {
                        let scratch = UInt64(source.width) * UInt64(source.height) * 4
                        guard scratch <= budget.remaining else {
                            throw ImageLoadError("SVG exceeds decoded pixel budget")
                        }
                    }
                }
                if budget.render {
                    switch primitive.tag {
                    case "feImage": break
                    case "feFlood":
                        var value = primitive.paint()
                        for i in 0..<3 { value[i] = RefShader.linearToSRGB(value[i]) }
                        output.generate(area, linear: false) { _, _ in value }
                    case "feOffset":
                        let offset = primitive.offset(scale: scale, size: size)
                        output.generate(area, linear: false) { x, y in
                            input.read(x - offset.x, y - offset.y, linear: input.workingLinear)
                        }
                    case "feColorMatrix", "feComponentTransfer":
                        let transform = primitive.colorTransform()
                        output.generate(area, linear: linear) { x, y in
                            let value = transform(input.straight8(x, y, linear: linear))
                            return (value * 255).rounded(.towardZero) / 255
                        }
                    case "feComposite", "feBlend":
                        let combine = primitive.compositor()
                        output.generate(area, linear: linear) { x, y in
                            combine(input.read(x, y, linear: linear), second.read(x, y, linear: linear))
                        }
                    case "feMerge":
                        let inputs = primitive.children.filter { $0.tag == "feMergeNode" }.map { resolve($0.fields["in"]) }
                        output.generate(area, linear: linear) { x, y in
                            var pixel = Pixel.zero
                            for item in inputs {
                                let src = Self.premultiply(item.read(x, y, linear: linear))
                                pixel = src + (1 - src.w) * pixel
                            }
                            return Self.straight(pixel)
                        }
                    case "feTile":
                        let tile = input.tile ?? input.area
                        let w = tile.z - tile.x, h = tile.w - tile.y
                        if w > 0 && h > 0 {
                            output.generate(area, linear: false) { x, y in
                                let u = (x - tile.x) % w, v = (y - tile.y) % h
                                return input.read(tile.x + (u < 0 ? u + w : u), tile.y + (v < 0 ? v + h : v),
                                                  linear: input.workingLinear)
                            }
                        }
                    case "feDiffuseLighting", "feSpecularLighting":
                        primitive.lighting(input: input, output: output, area: area, extent: extent, transform: transform)
                    case "feTurbulence":
                        primitive.turbulence(output: output, area: area, extent: extent, transform: transform)
                    case "feConvolveMatrix":
                        kernel?.process(input, output: output, area: area, extent: extent, linear: linear)
                    case "feDisplacementMap":
                        let multiplier = units.x / 2 + units.y / 2
                        primitive.displace(input: input, map: second, output: output, area: area,
                                           scale: SIMD2(sx, sy) * multiplier)
                    case "feMorphology":
                        primitive.morphology(input: input, output: output, extent: extent, scale: scale)
                    case "feGaussianBlur", "feDropShadow":
                        primitive.blur(input: input, output: output, extent: extent, size: size, scale: scale)
                    default: break
                    }
                }
            }
            last = result
            if let name = fields["result"] {
                saved[name] = result
            } else {
                while saved["result\(nextName)"] != nil { nextName += 1 }
                saved["result\(nextName)"] = result
            }
            nextName += 1
        }
        last.image.clearOutside(last.area)
        if last.workingLinear { last.image.convertToSRGB() }
        source.rgba = last.image.rgba
    }
}

extension SVGImageFilter.Primitive {
    typealias Pixel = SVGImageFilter.Pixel
    typealias Region = SVGImageFilter.Region
    typealias Filter = SVGImageFilter
    typealias Renderer = SVGImageRenderer

    func paint() -> Pixel {
        var paint = fields["flood-color"] ?? "black"
        if paint.lowercased() == "currentcolor" { paint = fields["color"] ?? "black" }
        let c = Renderer.color(paint) ?? .black
        return Pixel(c.r, c.g, c.b, c.a * Renderer.opacity(fields["flood-opacity"]))
    }

    func offset(scale: SIMD2<Float>, size: Region) -> SIMD2<Int> {
        let fallback: Float = tag == "feDropShadow" ? 2 : 0
        func distance(_ key: String, _ scale: Float, _ limit: Int) -> Int {
            let value = Renderer.numeric(fields[key], default: fallback) * scale
            if value.isNaN { return 0 }
            return Int(min(Float(limit), max(-Float(limit), value)))
        }
        return SIMD2(distance("dx", scale.x, size.z), distance("dy", scale.y, size.w))
    }

    func deviation(scale: SIMD2<Float>) -> SIMD2<Float> {
        let sigma = SVGIconRenderer.parseNumbers(fields["stdDeviation"] ?? (tag == "feDropShadow" ? "2" : "0"))
        return SIMD2(max(0, sigma.first ?? 0), max(0, sigma.last ?? 0)) * scale
    }

    func blur(input: Filter.Input, output: SVGImageLayer, extent: Region, size: Region, scale: SIMD2<Float>) {
        let shadow = tag == "feDropShadow"
        let sigma = deviation(scale: scale)
        let offset = shadow ? self.offset(scale: scale, size: size) : SIMD2.zero
        output.generate(extent, linear: false) { x, y in
            let source = input.read(x, y, linear: linear)
            return shadow ? Pixel(0, 0, 0, source.w) : source
        }
        output.blur(sigma.x, sigma.y)
        if shadow {
            var color = paint()
            if !linear {
                for i in 0..<3 { color[i] = RefShader.linearToSRGB(color[i]) }
            }
            // Read shifted alpha before covering its slot with the result.
            for row in extent.y..<extent.w {
                let y = offset.y > 0 ? extent.w - 1 - (row - extent.y) : row
                for column in extent.x..<extent.z {
                    let x = offset.x > 0 ? extent.z - 1 - (column - extent.x) : column
                    let tx = x - offset.x, ty = y - offset.y
                    var shade = color
                    if tx >= extent.x && tx < extent.z && ty >= extent.y && ty < extent.w {
                        shade.w *= Float(output.rgba[4 * (ty * output.width + tx) + 3]) / 255
                    } else { shade.w = 0 }
                    let src = Filter.premultiply(input.read(x, y, linear: linear))
                    let result = src + (1 - src.w) * Filter.premultiply(shade)
                    output.write(4 * (y * output.width + x), Filter.straight(result), linear: linear)
                }
            }
        }
    }
}

extension SVGImageLayer {
    typealias Pixel = SVGImageFilter.Pixel

    @inline(__always) func read(_ index: Int, linear: Bool, fromLinear: Bool = false) -> Pixel {
        if linear || fromLinear {
            let lut = linear ? SVGImageFilter.linearComponents : SVGImageFilter.srgbComponents
            let alpha = Int(rgba[index + 3])
            if alpha == 0 { return .zero }
            func convert(_ byte: UInt8) -> Float {
                // Raster SVG filter inputs are premultiplied eight-bit colors.
                // Quantize before and after the change of working space.
                let stored = (Int(byte) * alpha + 127) / 255
                if linear == fromLinear { return Float(stored) / Float(alpha) }
                let straight = (stored * 255 + alpha / 2) / alpha
                let value = (lut[straight] * alpha + 127) / 255
                return Float(value) / Float(alpha)
            }
            return Pixel(convert(rgba[index]), convert(rgba[index + 1]), convert(rgba[index + 2]), Float(alpha) / 255)
        }
        return Pixel(Float(rgba[index]), Float(rgba[index + 1]), Float(rgba[index + 2]), Float(rgba[index + 3])) / 255
    }

    @inline(__always) func write(_ index: Int, _ value: Pixel, linear: Bool) {
        let alpha = SVGImageFilter.unit(value.w)
        let a = UInt8((255 * alpha).rounded())
        rgba[index + 3] = a
        for c in 0..<3 {
            let v = a == 0 ? 0 : SVGImageFilter.unit(value[c])
            if linear && a > 0 {
                let coverage = Int(a)
                let stored = Int((v * Float(a)).rounded())
                rgba[index + c] = UInt8((stored * 255 + coverage / 2) / coverage)
            } else {
                rgba[index + c] = UInt8((v * 255).rounded())
            }
        }
    }

    func convertToSRGB() {
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = Int(rgba[i + 3])
            if alpha == 0 { continue }
            for channel in i..<(i + 3) {
                let encoded = (SVGImageFilter.srgbComponents[Int(rgba[channel])] * alpha + 127) / 255
                rgba[channel] = UInt8((encoded * 255 + alpha / 2) / alpha)
            }
        }
    }

    func generate(_ area: SVGImageFilter.Region, linear: Bool, _ operation: (Int, Int) -> Pixel) {
        for y in area.y..<area.w {
            for x in area.x..<area.z { write(4 * (y * width + x), operation(x, y), linear: linear) }
        }
    }

    func clearOutside(_ area: SVGImageFilter.Region) {
        guard !rgba.isEmpty, area != SIMD4(0, 0, width, height) else { return }
        for y in 0..<height {
            for x in 0..<width where x < area.x || x >= area.z || y < area.y || y >= area.w {
                let i = 4 * (y * width + x)
                for c in 0..<4 { rgba[i + c] = 0 }
            }
        }
    }
}
