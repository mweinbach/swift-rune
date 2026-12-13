import Foundation
#if os(Android)
import Android
#endif
import RuneRef

extension SVGImageFilter.Primitive {
    /// Evaluate a Sobel normal from SourceAlpha. At a boundary the derivative
    /// uses a one-sided difference and the weights of the remaining rows.
    func lighting(input: Filter.Input, output: SVGImageLayer, area: Region, extent: Region, transform: GTransform) {
        typealias Vector = SIMD3<Float>
        guard extent.z - extent.x > 1 && extent.w - extent.y > 1,
              let source = children.first(where: { ["feDistantLight", "fePointLight", "feSpotLight"].contains($0.tag) })
        else { return }
        let specular = tag == "feSpecularLighting"
        let exponent = Renderer.numeric(fields["specularExponent"], default: 1)
        guard !specular || (1...128).contains(exponent) else { return }
        let surface = Renderer.numeric(fields["surfaceScale"], default: 1)
        let constant = Renderer.numeric(fields[specular ? "specularConstant" : "diffuseConstant"], default: 1)
        let name = fields["lighting-color"] == "currentColor" ? fields["color"] : fields["lighting-color"]
        let color = name.flatMap(Renderer.color) ?? .white
        let tint = Vector(RefShader.linearToSRGB(color.r), RefShader.linearToSRGB(color.g), RefShader.linearToSRGB(color.b))
        func attr(_ key: String) -> Float { Renderer.numeric(source.fields[key]) }
        func dot(_ a: Vector, _ b: Vector) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }
        func normalize(_ v: Vector) -> Vector {
            let length = sqrt(dot(v, v))
            return length.isFinite && length > 0 ? v / length : .zero
        }
        func position(_ x: String, _ y: String, _ z: String) -> Vector {
            let point = transform.transformPoint(.init(x: attr(x), y: attr(y)))
            return Vector(point.x, point.y, attr(z) * hypot(transform.xx, transform.yy) / sqrt(2))
        }
        let azimuth = attr("azimuth") * (.pi / 180), elevation = attr("elevation") * (.pi / 180)
        let distant = Vector(cos(azimuth) * cos(elevation), sin(azimuth) * cos(elevation), sin(elevation))
        let origin = position("x", "y", "z")
        let direction = normalize(position("pointsAtX", "pointsAtY", "pointsAtZ") - origin)
        let cutoff = source.fields["limitingConeAngle"] == nil ? 0 : cos(attr("limitingConeAngle") * (.pi / 180))
        let coneExponent = max(0, Renderer.numeric(source.fields["specularExponent"], default: 1))
        func alpha(_ x: Int, _ y: Int) -> Float {
            guard x >= input.area.x && x < input.area.z && y >= input.area.y && y < input.area.w else { return 0 }
            return Float(input.image.rgba[4 * (y * input.image.width + x) + 3]) / 255
        }
        func normal(_ x: Int, _ y: Int) -> Vector {
            let left = max(extent.x, x - 1), right = min(extent.z - 1, x + 1)
            let top = max(extent.y, y - 1), bottom = min(extent.w - 1, y + 1)
            var dx: Float = 0, dy: Float = 0
            for row in top...bottom {
                dx += (row == y ? 2 : 1) * (alpha(right, row) - alpha(left, row))
            }
            for col in left...right {
                dy += (col == x ? 2 : 1) * (alpha(col, bottom) - alpha(col, top))
            }
            let scaleX = 2 / Float((right - left) * (bottom - top + 2))
            let scaleY = 2 / Float((bottom - top) * (right - left + 2))
            return normalize(Vector(-surface * dx * scaleX, -surface * dy * scaleY, 1))
        }
        output.generate(area, linear: linear) { x, y in
            let light: Vector
            if source.tag == "feDistantLight" {
                light = distant
            } else {
                light = normalize(origin - Vector(Float(x), Float(y), surface * alpha(x, y)))
            }
            var power = constant
            if source.tag == "feSpotLight" {
                let alignment = -dot(direction, light)
                power *= alignment > 0 && alignment >= cutoff ? pow(alignment, coneExponent) : 0
            }
            let point = normal(x, y)
            if specular {
                let half = normalize(light + Vector(0, 0, 1))
                power *= pow(max(0, dot(point, half)), exponent)
            } else {
                power *= max(0, dot(point, light))
            }
            let c = tint * power
            let r = Filter.unit(c.x), g = Filter.unit(c.y), b = Filter.unit(c.z)
            return specular ? Filter.straight(Pixel(r, g, b, max(r, g, b))) : Pixel(r, g, b, 1)
        }
    }
}
