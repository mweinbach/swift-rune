import Foundation

/// One SVG filter or CSS filter function. Bounds are in the object's local
/// coordinate system until the renderer allocates its isolated layer.
internal struct SVGImageFilter {
    typealias Renderer = SVGImageRenderer
    struct Primitive {
        let tag: String
        let fields: SVGAttributes
        let region: GRect
        let linear: Bool
        var children: [(tag: String, fields: SVGAttributes)] = []
        var imageNode: Int?
    }

    let region: GRect
    let units: SIMD2<Float>
    let primitives: [Primitive]

    private static let supported: Set<String> = [
        "feBlend", "feColorMatrix", "feComponentTransfer", "feComposite", "feConvolveMatrix",
        "feDiffuseLighting", "feDisplacementMap", "feDropShadow", "feFlood", "feGaussianBlur",
        "feImage", "feMerge", "feMorphology", "feOffset", "feSpecularLighting", "feTile", "feTurbulence",
    ]

    static func resolve(
        _ fields: SVGAttributes, object: GRect?, document: SVGDocument, attributes: [SVGAttributes],
        budget: Renderer.Budget
    ) throws -> [Self] {
        guard let raw = fields["filter"], raw != "none" else { return [] }
        try budget.sample(1, raw.utf8.count, count: 1)
        let viewport = document.viewport(attributes[0])
        let view = GRect(left: 0, top: 0, right: viewport.width, bottom: viewport.height)
        let box = object ?? view
        let interpolation = fields["color-interpolation-filters"] ?? attributes[0]["color-interpolation-filters"]
        var filters: [Self] = []
        var expanded = 0
        for (function, args) in try SVGStylesheet.filterFunctions(raw) {
            if function != "url" {
                if let filter = css(function, args, box: box, color: fields["color"]) {
                    filters.append(filter)
                }
                continue
            }
            var target = args
            if let quote = target.first, quote == "\"" || quote == "'", target.last == quote, target.count > 1 {
                target = String(target.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard target.first == "#", let id = document.index.links[String(target.dropFirst())],
                  document.nodes[id].tag == "filter" else { continue }
            let template = document.index.templates[id] ?? id
            var options = attributes[id]
            if template != id { options.merge(attributes[template]) { old, _ in old } }
            try budget.filterAttributes(options)
            let relative = options["filterUnits"] != "userSpaceOnUse"
            let basis = relative ? box : view
            guard basis.width > 0 && basis.height > 0 else { continue }
            guard let region = try rect(options, relative: relative, box: box, view: view) else { continue }
            let normalized = options["primitiveUnits"] == "objectBoundingBox"
            let units = normalized ? SIMD2(box.width, box.height) : SIMD2(repeating: Float(1))
            var primitives: [Primitive] = []
            for child in document.nodes[template].children {
                let node = document.nodes[child]
                expanded += 1 + node.children.count
                guard expanded <= ImageSVGSecurity.maxSVGNodes else {
                    throw ImageLoadError("SVG exceeds maximum filter node count")
                }
                guard supported.contains(node.tag) else { continue }
                var attrs = attributes[child]
                try budget.filterAttributes(attrs)
                guard let clip = try rect(attrs, relative: normalized, box: box, view: view, defaults: region) else { break }
                let space = attrs["color-interpolation-filters"] ?? options["color-interpolation-filters"] ?? interpolation
                if attrs["color"] == nil { attrs["color"] = options["color"] ?? fields["color"] }
                var primitive = Primitive(tag: node.tag, fields: attrs, region: clip, linear: space != "sRGB")
                if node.tag == "feImage" { primitive.imageNode = child }
                if ["feMerge", "feComponentTransfer", "feDiffuseLighting", "feSpecularLighting"].contains(node.tag) {
                    for child in node.children {
                        try budget.filterAttributes(attributes[child])
                        primitive.children.append((document.nodes[child].tag, attributes[child]))
                    }
                }
                primitives.append(primitive)
            }
            if !primitives.isEmpty { filters.append(Self(region: region, units: units, primitives: primitives)) }
        }
        return filters
    }

    /// Both SVG filters and masks default to -10% origins and 120% extents.
    static func rect(
        _ fields: SVGAttributes, relative: Bool, box: GRect, view: GRect, defaults supplied: GRect? = nil
    ) throws -> GRect? {
        let basis = relative ? box : view
        let defaults = supplied ?? GRect(left: basis.left - basis.width * 0.1, top: basis.top - basis.height * 0.1,
                                         right: basis.right + basis.width * 0.1, bottom: basis.bottom + basis.height * 0.1)
        func length(_ key: String, _ fallback: Float, _ size: Float, _ viewport: Float, _ origin: Float = 0) -> Float {
            guard let raw = fields[key] else { return fallback }
            if relative { return origin + Renderer.numeric(raw) * size }
            return Renderer.numeric(raw, relative: viewport)
        }
        let x = length("x", defaults.left, box.width, view.width, box.left)
        let y = length("y", defaults.top, box.height, view.height, box.top)
        let w = length("width", defaults.width, box.width, view.width)
        let h = length("height", defaults.height, box.height, view.height)
        guard w > 0 && h > 0 else { return nil }
        guard let result = GRect.fromLTRB(x, y, x + w, y + h) else {
            throw ImageLoadError("invalid SVG filter or mask region")
        }
        return result
    }

    private static func css(_ name: String, _ value: String, box: GRect, color: String?) -> Self? {
        let pad: Float = name == "blur" || name == "drop-shadow" ? 0.5 : 0.1
        guard let region = GRect.fromLTRB(box.left - pad * box.width, box.top - pad * box.height,
                                          box.right + pad * box.width, box.bottom + pad * box.height) else { return nil }
        let amount = max(0, Renderer.numeric(value, default: 1))
        let fraction = min(amount, 1)
        var attrs: SVGAttributes = [:]
        var children: [(String, SVGAttributes)] = []
        let tag: String
        switch name {
        case "blur":
            tag = "feGaussianBlur"
            attrs["stdDeviation"] = String(Renderer.numeric(value))
        case "drop-shadow":
            tag = "feDropShadow"
            var arguments = value
            var paint: String?
            if let left = value.firstIndex(of: "("), let right = value.lastIndex(of: ")"), left < right {
                let start = value[..<left].lastIndex(where: { $0.isWhitespace }).map { value.index(after: $0) } ?? value.startIndex
                paint = String(value[start...right])
                arguments.removeSubrange(start...right)
            }
            var numbers: [Float] = []
            for token in arguments.split(whereSeparator: { $0.isWhitespace }) {
                let text = String(token)
                let number = Renderer.numeric(text, default: .nan)
                if number.isFinite { numbers.append(number) } else { paint = text }
            }
            guard numbers.count == 2 || numbers.count == 3 else { return nil }
            attrs["dx"] = String(numbers[0])
            attrs["dy"] = String(numbers[1])
            attrs["stdDeviation"] = String(numbers.count == 3 ? numbers[2] : 0)
            attrs["flood-color"] = paint ?? color ?? "black"
        case "saturate", "grayscale", "sepia", "hue-rotate":
            tag = "feColorMatrix"
            switch name {
            case "saturate": attrs = ["type": "saturate", "values": String(amount)]
            case "grayscale": attrs = ["type": "grayscale", "values": String(fraction)]
            case "sepia": attrs = ["type": "sepia", "values": String(fraction)]
            default:
                let suffixes: [(String, Float)] = [("grad", 0.9), ("rad", 180 / .pi), ("turn", 360), ("deg", 1)]
                let suffix = suffixes.first { value.hasSuffix($0.0) }
                let angle = Renderer.numeric(String(value.dropLast(suffix?.0.count ?? 0))) * (suffix?.1 ?? 1)
                attrs = ["type": "hueRotate", "values": String(angle)]
            }
        case "brightness", "contrast", "invert", "opacity":
            tag = "feComponentTransfer"
            let slope = name == "invert" ? 1 - 2 * fraction : name == "opacity" ? fraction : amount
            let offset = name == "contrast" ? (1 - amount) * 0.5 : name == "invert" ? fraction : 0
            let transfer = ["type": "linear", "slope": String(slope), "intercept": String(offset)]
            for channel in name == "opacity" ? ["A"] : ["R", "G", "B"] { children.append(("feFunc" + channel, transfer)) }
        default: return nil
        }
        let primitive = Primitive(tag: tag, fields: attrs, region: region, linear: false, children: children)
        return Self(region: region, units: .init(repeating: 1), primitives: [primitive])
    }
}
