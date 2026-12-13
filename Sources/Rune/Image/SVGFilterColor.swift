import Foundation
#if os(Android)
import Android
#endif

extension SVGImageFilter.Primitive {
    private enum Transfer {
        case identity
        case linear(Float, Float)
        case gamma(Float, Float, Float)
        case lookup([Float], discrete: Bool)

        init(_ values: SVGAttributes) {
            func parameter(_ name: String, _ fallback: Float) -> Float {
                SVGImageRenderer.numeric(values[name], default: fallback)
            }
            switch values["type"] {
            case "linear": self = .linear(parameter("slope", 1), parameter("intercept", 0))
            case "gamma": self = .gamma(parameter("amplitude", 1), parameter("exponent", 1), parameter("offset", 0))
            case "table", "discrete":
                let samples = SVGIconRenderer.parseNumbers(values["tableValues"] ?? "")
                self = samples.isEmpty ? .identity : .lookup(samples, discrete: values["type"] == "discrete")
            default: self = .identity
            }
        }

        func evaluate(_ x: Float) -> Float {
            switch self {
            case .identity: return x
            case .linear(let a, let b): return a * x + b
            case .gamma(let a, let p, let b): return a * pow(x, p) + b
            case .lookup(let table, let discrete):
                let last = table.count - 1
                let scaled = SVGImageFilter.unit(x) * Float(discrete ? table.count : last)
                let i = min(last, Int(scaled))
                if discrete || i == last { return table[i] }
                return table[i] + (scaled - Float(i)) * (table[i + 1] - table[i])
            }
        }
    }

    func colorTransform() -> (Pixel) -> Pixel {
        if tag == "feComponentTransfer" {
            var functions = [Transfer](repeating: .identity, count: 4)
            for child in children {
                guard let channel = ["feFuncR", "feFuncG", "feFuncB", "feFuncA"].firstIndex(of: child.tag) else { continue }
                functions[channel] = Transfer(child.fields)
            }
            return { source in
                var value = source
                for i in 0..<4 { value[i] = functions[i].evaluate(source[i]) }
                return value
            }
        }
        let coefficients = SVGIconRenderer.parseNumbers(fields["values"] ?? "")
        switch fields["type"] {
        case "luminanceToAlpha":
            return { c in Pixel(0, 0, 0, 0.2125 * c.x + 0.7154 * c.y + 0.0721 * c.z) }
        case "grayscale":
            let amount = Filter.unit(coefficients.first ?? 1)
            return { source in
                let gray = 0.2126 * source.x + 0.7152 * source.y + 0.0722 * source.z
                return source + (Pixel(gray, gray, gray, source.w) - source) * amount
            }
        case "sepia":
            let amount = Filter.unit(coefficients.first ?? 1)
            return { c in
                let red = 0.393 * c.x + 0.769 * c.y + 0.189 * c.z
                let green = 0.349 * c.x + 0.686 * c.y + 0.168 * c.z
                let blue = 0.272 * c.x + 0.534 * c.y + 0.131 * c.z
                return c + (Pixel(red, green, blue, c.w) - c) * amount
            }
        case "saturate":
            let saturation = max(0, coefficients.first ?? 1)
            return { c in
                let gray = 0.213 * c.x + 0.715 * c.y + 0.072 * c.z
                let base = Pixel(gray, gray, gray, c.w)
                return base + (c - base) * saturation
            }
        case "hueRotate":
            let angle = (coefficients.first ?? 0) * (.pi / 180)
            let cosine = cos(angle), sine = sin(angle)
            return { c in
                let gray = 0.213 * c.x + 0.715 * c.y + 0.072 * c.z
                let base = Pixel(gray, gray, gray, c.w)
                let turn = Pixel(c.z - gray, 0.143 * c.x + 0.140 * c.y - 0.283 * c.z, gray - c.x, 0)
                return base + cosine * (c - base) + sine * turn
            }
        default:
            guard coefficients.count == 20 else { return { $0 } }
            return { c in
                var output = Pixel.zero
                for row in 0..<4 {
                    var value = coefficients[row * 5 + 4]
                    for col in 0..<4 { value += c[col] * coefficients[row * 5 + col] }
                    output[row] = value
                }
                return output
            }
        }
    }

    func compositor() -> (Pixel, Pixel) -> Pixel {
        if tag == "feBlend" {
            let mode = fields["mode"] ?? "normal"
            return { source, backdrop in Self.blendOver(source, backdrop, mode: mode) }
        }
        let operation = fields["operator"] ?? "over"
        let k = (1...4).map { Renderer.numeric(fields["k\($0)"]) }
        return { source, backdrop in
            let a = Filter.premultiply(source), b = Filter.premultiply(backdrop)
            let v: Pixel
            switch operation {
            case "in": v = a * b.w
            case "out": v = a * (1 - b.w)
            case "atop": v = a * b.w + b * (1 - a.w)
            case "xor": v = a * (1 - b.w) + b * (1 - a.w)
            case "arithmetic":
                let product = (k[0] * a) * b
                var result = product + a * k[1] + b * k[2] + Pixel(repeating: k[3])
                result.w = Filter.unit(result.w)
                for i in 0..<3 { result[i] = min(Filter.unit(result[i]), result.w) }
                v = (result * 255).rounded(.towardZero) / 255
            default: v = a + b * (1 - a.w)
            }
            return Filter.straight(v)
        }
    }

    static func blendOver(_ source: Pixel, _ backdrop: Pixel, mode: String) -> Pixel {
        let color = blend(source: source, backdrop: backdrop, mode: mode)
        let foreground = Filter.premultiply(source) * (1 - backdrop.w)
        let background = Filter.premultiply(backdrop) * (1 - source.w)
        let intersection = source.w * backdrop.w
        return Filter.straight(foreground + background + color * intersection)
    }

    /// W3C Compositing and Blending, evaluated before source-over coverage.
    private static func blend(source: Pixel, backdrop: Pixel, mode: String) -> Pixel {
        func lum(_ c: Pixel) -> Float { 0.3 * c.x + 0.59 * c.y + 0.11 * c.z }
        func minimum(_ c: Pixel) -> Float { min(c.x, c.y, c.z) }
        func maximum(_ c: Pixel) -> Float { max(c.x, c.y, c.z) }
        func saturation(_ c: Pixel) -> Float { maximum(c) - minimum(c) }
        func setSaturation(_ c: Pixel, _ amount: Float) -> Pixel {
            let d = saturation(c)
            return d > 0 ? (c - minimum(c)) * (amount / d) : .zero
        }
        func setLuminance(_ c: Pixel, _ light: Float) -> Pixel {
            var value = c + (light - lum(c))
            let lo = minimum(value), hi = maximum(value)
            if hi < 0, lo < light { value = (value - light) * (light / (light - lo)) + light }
            if hi > 1, hi > light { value = (value - light) * ((1 - light) / (hi - light)) + light }
            for i in 0..<3 { value[i] = max(0, value[i]) }
            value.w = 1
            return value
        }
        switch mode {
        case "hue": return setLuminance(setSaturation(source, saturation(backdrop)), lum(backdrop))
        case "saturation": return setLuminance(setSaturation(backdrop, saturation(source)), lum(backdrop))
        case "color": return setLuminance(source, lum(backdrop))
        case "luminosity": return setLuminance(backdrop, lum(source))
        default: break
        }
        var result = Pixel(repeating: 1)
        for c in 0..<3 {
            let a = source[c], b = backdrop[c]
            switch mode {
            case "multiply": result[c] = a * b
            case "screen": result[c] = a + b - a * b
            case "darken": result[c] = min(a, b)
            case "lighten": result[c] = max(a, b)
            case "overlay": result[c] = b <= 0.5 ? 2 * a * b : 1 - 2 * (1 - a) * (1 - b)
            case "hard-light": result[c] = a <= 0.5 ? 2 * a * b : 1 - 2 * (1 - a) * (1 - b)
            case "soft-light":
                let d = b <= 0.25 ? ((16 * b - 12) * b + 4) * b : sqrt(b)
                result[c] = b + (2 * a - 1) * (a <= 0.5 ? b * (1 - b) : d - b)
            case "color-dodge": result[c] = b <= 0 ? 0 : a >= 1 ? 1 : min(1, b / (1 - a))
            case "color-burn": result[c] = b >= 1 ? 1 : a <= 0 ? 0 : 1 - min(1, (1 - b) / a)
            case "difference": result[c] = abs(a - b)
            case "exclusion": result[c] = a + b - 2 * a * b
            default: result[c] = a
            }
        }
        return result
    }
}
