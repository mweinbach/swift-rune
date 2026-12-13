import Foundation
#if os(Android)
import Android
#endif

/// A nested SVG or symbol establishes a new coordinate system. The clip is
/// expressed in parent coordinates and percentages use the inner viewBox.
internal struct SVGViewport {
    typealias Renderer = SVGImageRenderer

    let size: SIMD2<Float>
    let transform: GTransform
    let clip: GRect?

    static func box(_ fields: SVGAttributes) -> GRect? {
        guard let value = fields["viewBox"] else { return nil }
        let parts = SVGIconRenderer.parseNumbers(value)
        guard parts.count == 4, parts[2] > 0, parts[3] > 0 else { return nil }
        return .fromLTRB(parts[0], parts[1], parts[0] + parts[2], parts[1] + parts[3])
    }

    static func fit(_ box: GRect, into target: SIMD2<Float>, aspect: String?) -> GTransform {
        let align = aspect ?? "xMidYMid meet"
        let sx = target.x / box.width, sy = target.y / box.height
        if align == "none" {
            return .init(xx: sx, yy: sy, tx: -box.left * sx, ty: -box.top * sy)
        }
        let scale = align.contains("slice") ? max(sx, sy) : min(sx, sy)
        let dx = target.x - box.width * scale, dy = target.y - box.height * scale
        let x: Float = align.contains("xMin") ? 0 : align.contains("xMax") ? dx : dx / 2
        let y: Float = align.contains("YMin") ? 0 : align.contains("YMax") ? dy : dy / 2
        return .init(xx: scale, yy: scale, tx: x - box.left * scale, ty: y - box.top * scale)
    }

    static func resolve(
        tag: String, fields: SVGAttributes, instance: SVGAttributes?, parent: SIMD2<Float>
    ) -> Self? {
        guard tag == "svg" || tag == "symbol" || tag == "marker" else { return nil }
        let marker = tag == "marker"
        let x = length(fields["x"], relative: parent.x)
        let y = length(fields["y"], relative: parent.y)
        let w = marker ? fields["markerWidth"] : instance?["width"] ?? fields["width"]
        let h = marker ? fields["markerHeight"] : instance?["height"] ?? fields["height"]
        let width = length(w, default: marker ? 3 : parent.x, relative: parent.x)
        let height = length(h, default: marker ? 3 : parent.y, relative: parent.y)
        let size = SIMD2(width, height)
        let box = Self.box(fields)
        let valid = width > 0 && height > 0
        let local = box.map { SIMD2($0.width, $0.height) } ?? (valid ? size : parent)
        var mapping = GTransform.identity
        if let box, valid { mapping = fit(box, into: size, aspect: fields["preserveAspectRatio"]) }
        let hidden = !["visible", "auto"].contains(fields["overflow"] ?? "hidden")
        if marker {
            let refX = length(fields["refX"], relative: parent.x)
            let refY = length(fields["refY"], relative: parent.y)
            let tx = -refX * mapping.xx, ty = -refY * mapping.yy
            let left = tx - mapping.tx, top = ty - mapping.ty
            let clip = hidden ? GRect.fromLTRB(left, top, left + width, top + height) : nil
            let shift = GTransform(xx: mapping.xx, yy: mapping.yy, tx: tx, ty: ty)
            return Self(size: local, transform: shift, clip: clip)
        }
        let explicit = tag == "symbol" || (w != nil && h != nil) || instance?["width"] != nil || instance?["height"] != nil
        let clip = hidden && explicit && valid ? GRect.fromLTRB(x, y, x + width, y + height) : nil
        return Self(size: local, transform: mapping.postTranslate(x, y), clip: clip)
    }

    /// SVG lengths use the standard 96 dpi and the parent font size.
    static func length(_ raw: String?, default fallback: Float = 0, relative: Float = 1, font: Float = 12) -> Float {
        guard let raw else { return fallback }
        if raw.last?.isLetter == true, !raw.hasSuffix("px") {
            let scale: Float
            switch raw.suffix(2) {
            case "in": scale = 96
            case "pt": scale = 96 / 72
            case "pc": scale = 16
            case "cm": scale = 96 / 2.54
            case "mm": scale = 96 / 25.4
            case "em": scale = font
            case "ex": scale = font / 2
            default: return fallback
            }
            guard let value = Float(raw.dropLast(2)), (value * scale).isFinite else { return fallback }
            return value * scale
        }
        return Renderer.numeric(raw, default: fallback, relative: relative)
    }

    static func geometry(_ fields: SVGAttributes, size: SIMD2<Float>, font: Float = 12) -> SVGAttributes {
        var output = fields
        for key in ["x", "cx", "x1", "x2", "rx", "width", "y", "cy", "y1", "y2", "ry", "height", "r"]
            where fields[key]?.last == "%" || fields[key]?.last?.isLetter == true {
            let scale: Float
            switch key {
            case "r": scale = hypot(size.x, size.y) / sqrt(2)
            case "x", "cx", "x1", "x2", "rx", "width": scale = size.x
            default: scale = size.y
            }
            output[key] = String(length(fields[key], relative: scale, font: font))
        }
        return output
    }

    /// A rounded rectangle can specify its two radii independently. When
    /// just one is present it also supplies the other before clamping.
    static func path(tag: String, fields: SVGAttributes) -> String? {
        let k = (4 / Float(3)) * (sqrt(Float(2)) - 1)
        guard tag == "circle" || tag == "ellipse" || (tag == "rect" && (fields["rx"] != nil || fields["ry"] != nil)) else {
            return SVGIconRenderer.elementPathData(tag: tag, attributes: fields)
        }
        let horizontal = fields["rx"].flatMap { Renderer.numeric($0, default: -1) >= 0 ? $0 : nil }
        let vertical = fields["ry"].flatMap { Renderer.numeric($0, default: -1) >= 0 ? $0 : nil }
        if tag != "rect" {
            let cx = Renderer.numeric(fields["cx"]), cy = Renderer.numeric(fields["cy"])
            let rx = Renderer.numeric(tag == "circle" ? fields["r"] : horizontal ?? vertical)
            let ry = Renderer.numeric(tag == "circle" ? fields["r"] : vertical ?? horizontal)
            guard rx > 0 && ry > 0 else { return nil }
            // SVG ellipses start at the positive x-axis. Tangents and
            // marker positions follow all four quadrants clockwise.
            let hx = rx * k, hy = ry * k
            return "M\(cx + rx) \(cy)c0 \(hy) \(hx - rx) \(ry) \(-rx) \(ry)"
                + "c\(-hx) 0 \(-rx) \(hy - ry) \(-rx) \(-ry)"
                + "c0 \(-hy) \(rx - hx) \(-ry) \(rx) \(-ry)"
                + "c\(hx) 0 \(rx) \(ry - hy) \(rx) \(ry)Z"
        }
        let x = Renderer.numeric(fields["x"]), y = Renderer.numeric(fields["y"])
        let width = Renderer.numeric(fields["width"]), height = Renderer.numeric(fields["height"])
        guard width > 0, height > 0 else { return nil }
        let rx = min(width / 2, Renderer.numeric(horizontal ?? vertical))
        let ry = min(height / 2, Renderer.numeric(vertical ?? horizontal))
        guard rx > 0, ry > 0 else { return "M\(x) \(y)h\(width)v\(height)h\(-width)Z" }
        let dx = width - 2 * rx, dy = height - 2 * ry
        // A cubic quadrant keeps independent corner radii through the
        // path renderer's coverage and crisp-edge passes.
        let hx = rx * k, hy = ry * k
        return "M\(x + rx) \(y)h\(dx)c\(hx) 0 \(rx) \(ry - hy) \(rx) \(ry)"
            + "v\(dy)c0 \(hy) \(hx - rx) \(ry) \(-rx) \(ry)"
            + "h\(-dx)c\(-hx) 0 \(-rx) \(hy - ry) \(-rx) \(-ry)"
            + "v\(-dy)c0 \(-hy) \(rx - hx) \(-ry) \(rx) \(-ry)Z"
    }

    private static let features: Set<String> = [
        "SVGDOM-static", "SVG-static", "CoreAttribute", "Structure", "BasicStructure",
        "ContainerAttribute", "ConditionalProcessing", "Image", "Style", "Shape",
        "Text", "BasicText", "PaintAttribute", "BasicPaintAttribute", "OpacityAttribute",
        "GraphicsAttribute", "BasicGraphicsAttribute", "Marker", "Gradient", "Pattern",
        "Clip", "BasicClip", "Mask", "Filter", "BasicFilter", "XlinkAttribute",
    ]

    /// The raster decoder uses the same fixed language list as the upstream
    /// image engine, keeping results independent of the host's current locale.
    static func matches(_ fields: SVGAttributes) -> Bool {
        if fields["requiredExtensions"] != nil { return false }
        if let raw = fields["requiredFeatures"] {
            let prefix = "http://www.w3.org/TR/SVG11/feature#"
            for feature in raw.split(separator: " ", omittingEmptySubsequences: false) {
                if !feature.hasPrefix(prefix) || !features.contains(String(feature.dropFirst(prefix.count))) { return false }
            }
        }
        if let raw = fields["systemLanguage"] {
            return raw.split(separator: ",").contains {
                let language = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return language == "en" || language.hasPrefix("en-")
            }
        }
        return true
    }
}
