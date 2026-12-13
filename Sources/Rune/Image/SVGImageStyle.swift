import Foundation
#if os(Android)
import Android
#endif

internal typealias SVGAttributes = [String: String]

extension SVGStylesheet.Selector {
    var specificity: Int {
        components.reduce(0) { value, part in
            value + (part.id == nil ? 0 : 1_000_000) + part.classes.count * 1000 + (part.tag == nil ? 0 : 1)
        }
    }

    /// Match right to left using an explicit stack. The XML budget has already
    /// charged the possible combinations of matching ancestors.
    func matches(_ id: Int, nodes: [SVGDocument.Element], previous: [Int?]) -> Bool {
        guard !components.isEmpty else { return false }
        var stack = [(id, components.count - 1)]
        while let (node, part) = stack.popLast() {
            let component = components[part]
            guard component.matches(nodes[node]) else { continue }
            if part == 0 { return true }
            switch component.relation {
            case 62:
                if let parent = nodes[node].parent { stack.append((parent, part - 1)) }
            case 43:
                if let sibling = previous[node] { stack.append((sibling, part - 1)) }
            default:
                var ancestor = nodes[node].parent
                while let current = ancestor {
                    stack.append((current, part - 1))
                    ancestor = nodes[current].parent
                }
            }
        }
        return false
    }
}

extension SVGDocument {
    func viewport(_ styledRoot: SVGAttributes) -> (width: Float, height: Float, diagonal: Float) {
        let root = nodes[0].attributes
        let size = SVGViewport.box(root).map { SIMD2($0.width, $0.height) }
            ?? SVGRootViewport.initial(root, box: nil, fontSize: styledRoot["font-size"])
        return (size.x, size.y, hypot(size.x, size.y) / sqrt(Float(2)))
    }

    func styledAttributes() -> [SVGAttributes] {
        let rules = stylesheet.rules.enumerated().sorted {
            let a = $0.element.selector.specificity, b = $1.element.selector.specificity
            return a == b ? $0.offset < $1.offset : a < b
        }
        var previous = [Int?](repeating: nil, count: nodes.count)
        for node in nodes {
            for (a, b) in zip(node.children, node.children.dropFirst()) { previous[b] = a }
        }
        return nodes.indices.map { id in
            let node = nodes[id]
            var fields = node.attributes
            if node.tag == "style" || node.tag.isEmpty { return fields }
            // These compositing properties are CSS-only.
            fields.removeValue(forKey: "mix-blend-mode")
            fields.removeValue(forKey: "isolation")
            for rule in rules where rule.element.selector.matches(id, nodes: nodes, previous: previous) {
                for (key, value) in rule.element.declarations.entries {
                    fields[key.lowercased()] = value
                }
            }
            if fields["style"] != nil, let inline = stylesheet.inline[id] {
                for (key, value) in inline.entries { fields[key.lowercased()] = value }
            }
            if let marker = fields["marker"] {
                for name in ["marker-start", "marker-mid", "marker-end"] where fields[name] == nil {
                    fields[name] = marker
                }
            }
            return fields
        }
    }
}

extension SVGImageRenderer {
    static let inheritedKeys: Set<String> = [
        "color", "fill", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin",
        "fill-rule", "fill-opacity", "stroke-opacity", "visibility", "clip-rule",
        "stroke-dasharray", "stroke-dashoffset", "stroke-miterlimit",
        "marker-start", "marker-mid", "marker-end", "shape-rendering", "paint-order",
    ]

    static func numeric(_ source: String?, default fallback: Float = 0, relative: Float = 1) -> Float {
        guard let text = source?.trimmingCharacters(in: .whitespacesAndNewlines) else { return fallback }
        let percent = text.hasSuffix("%")
        let number = text.dropLast(percent ? 1 : text.hasSuffix("px") ? 2 : 0)
        guard let value = Float(number), value.isFinite else { return fallback }
        return percent ? relative * (value / 100) : value
    }

    static func color(_ raw: String) -> Color? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { return .hex(value) }
        if value.lowercased() == "transparent" { return .transparent }
        if let paint = HTMLColor.parseFunctionalRGBA(value) {
            return Color.hex(paint.hex)?.alpha(paint.alpha)
        }
        return HTMLColor.parseCSSColor(value).flatMap(Color.hex)
    }

    func paintStyle(_ raw: String, currentColor: Color) throws -> SVGIconRenderer.FillStyle {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.prefix(4).lowercased() == "url(" {
            for ref in try SVGStylesheet.references("fill", value, concrete: false) {
                if case .url(let name) = ref.target, let id = document.index.links[name] {
                    switch document.nodes[id].tag {
                    case "linearGradient", "radialGradient", "pattern": return .gradient(name)
                    default: break
                    }
                }
            }
            // A missing paint server can be followed by a fallback color or the keyword none.
            guard let close = value.firstIndex(of: ")") else { return .none }
            value = value[value.index(after: close)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty { return .none }
        }
        switch value.lowercased() {
        case "none": return .none
        case "currentcolor": return .solid(currentColor)
        default: return .solid(Self.color(value) ?? currentColor)
        }
    }

    static func opacity(_ text: String?) -> Float {
        min(1, max(0, numeric(text, default: 1)))
    }

    static func localTransform(
        _ fields: SVGAttributes, key: String = "transform", viewport: SIMD2<Float>, root: Bool = false
    ) -> GTransform {
        guard let text = fields[key] else { return .identity }
        var combined = GTransform.identity
        var input = text[...]
        while let open = input.firstIndex(of: "("), let close = input[open...].firstIndex(of: ")") {
            let name = input[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
            let matrix: GTransform
            if name == "skewX" || name == "skewY" {
                let value = String(input[input.index(after: open)..<close])
                let tangent = tan(numeric(value) * (.pi / 180))
                matrix = name == "skewX" ? GTransform(yx: tangent) : GTransform(xy: tangent)
            } else {
                let m = SVGIconRenderer.parseTransform(String(input[...close]))
                matrix = GTransform(xx: m[0], xy: m[1], yx: m[2], yy: m[3], tx: m[4], ty: m[5])
            }
            combined = .then(matrix, combined)
            input = input[input.index(after: close)...].drop { $0 == "," || $0.isWhitespace }
        }
        guard !combined.isIdentity else { return .identity }
        // CSS gives the outer SVG an initial origin at its center. Inner
        // elements default to the upper-left of the current viewport.
        var anchor: SIMD2<Float> = root ? viewport / 2 : .zero
        if let raw = fields["transform-origin"] {
            var values = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if (1...3).contains(values.count) {
                if values.count == 1 { values.append("center") }
                if ["top", "bottom"].contains(values[0]) || ["left", "right"].contains(values[1]) {
                    values.swapAt(0, 1)
                }
                func coordinate(_ value: String, axis: Float) -> Float {
                    switch value {
                    case "left", "top": return 0
                    case "center": return axis / 2
                    case "right", "bottom": return axis
                    default: return SVGViewport.length(value, default: .nan, relative: axis)
                    }
                }
                let x = coordinate(values[0], axis: viewport.x), y = coordinate(values[1], axis: viewport.y)
                if x.isFinite && y.isFinite { anchor = SIMD2(x, y) }
            }
        }
        guard anchor != .zero else { return combined }
        return GTransform.then(.translation(-anchor.x, -anchor.y), combined).postTranslate(anchor.x, anchor.y)
    }

    static func mapped(_ bounds: GRect, with transform: GTransform) -> GRect? {
        let corners = [
            GPoint(x: bounds.left, y: bounds.top), GPoint(x: bounds.right, y: bounds.top),
            GPoint(x: bounds.left, y: bounds.bottom), GPoint(x: bounds.right, y: bounds.bottom),
        ]
        return GRect.fromPoints(corners.map(transform.transformPoint))
    }

    /// Resolve gradient templates without recursing through malformed chains.
    static func gradients(
        _ document: SVGDocument, attributes: [SVGAttributes]
    ) -> [String: SVGIconRenderer.LinearGradient] {
        var gradients: [String: SVGIconRenderer.LinearGradient] = [:]
        let viewport = document.viewport(attributes[0])
        for (index, node) in document.nodes.enumerated()
            where node.tag == "linearGradient" || node.tag == "radialGradient" {
            guard let name = node.id else { continue }
            var fields = attributes[index]
            var stops = node.children.filter { document.nodes[$0].tag == "stop" }
            var seen: Set<Int> = [index]
            var ref = node.reference
            while let id = ref, let next = document.index.links[id], seen.insert(next).inserted {
                let base = document.nodes[next]
                guard base.tag == "linearGradient" || base.tag == "radialGradient" else { break }
                fields.merge(attributes[next]) { existing, _ in existing }
                if stops.isEmpty { stops = base.children.filter { document.nodes[$0].tag == "stop" } }
                ref = base.reference
            }
            var values: [SVGIconRenderer.PaintStop] = []
            for stop in stops {
                let attrs = attributes[stop]
                let offset = min(1, max(values.last?.offset ?? 0, numeric(attrs["offset"])))
                let paint = attrs["stop-color"] ?? "black"
                let current = paint.lowercased() == "currentcolor"
                let resolved = current ? attrs["color"] ?? fields["color"] : paint
                let color = resolved.flatMap(Self.color) ?? .black
                values.append(.init(
                    offset: offset, color: color.alpha(color.a * opacity(attrs["stop-opacity"])),
                    usesCurrentColor: current && resolved == nil
                ))
            }
            let userSpace = fields["gradientUnits"] == "userSpaceOnUse"
            let width: Float = userSpace ? viewport.width : 1
            let height: Float = userSpace ? viewport.height : 1
            let diagonal: Float = userSpace ? viewport.diagonal : 1
            let transform = localTransform(fields, key: "gradientTransform", viewport: SIMD2(viewport.width, viewport.height))
            var gradient = SVGIconRenderer.LinearGradient(
                id: name,
                x1: numeric(fields["x1"], relative: width),
                y1: numeric(fields["y1"], relative: height),
                x2: numeric(fields["x2"], default: width, relative: width),
                y2: numeric(fields["y2"], relative: height),
                stops: values, usesUserSpace: userSpace,
                transform: [transform.xx, transform.xy, transform.yx, transform.yy, transform.tx, transform.ty]
            )
            if node.tag == "radialGradient" {
                let center = GPoint(
                    x: numeric(fields["cx"], default: width / 2, relative: width),
                    y: numeric(fields["cy"], default: height / 2, relative: height)
                )
                let focus = GPoint(
                    x: numeric(fields["fx"], default: center.x, relative: width),
                    y: numeric(fields["fy"], default: center.y, relative: height)
                )
                gradient.radial = .init(
                    center: center, radius: numeric(fields["r"], default: diagonal / 2, relative: diagonal),
                    focus: focus, innerRadius: numeric(fields["fr"], relative: diagonal)
                )
            }
            gradient.spread = SVGGradientSampler.Spread(rawValue: fields["spreadMethod"] ?? "pad") ?? .pad
            gradients[name] = gradient
        }
        return gradients
    }

    /// Resolve geometry dependencies before their consumers. A use target
    /// can appear on either side of the element, and references can cycle.
    private static func boundsOrder(_ document: SVGDocument) -> [Int] {
        var visited = [Bool](repeating: false, count: document.nodes.count)
        var steps: [(id: Int, finish: Bool)] = [(0, false)]
        var order: [Int] = []
        while let step = steps.popLast() {
            if step.finish {
                order.append(step.id)
                continue
            }
            guard !visited[step.id] else { continue }
            visited[step.id] = true
            let node = document.nodes[step.id]
            steps.append((step.id, true))
            for child in node.children { steps.append((child, false)) }
            if node.tag == "use", let name = node.reference, let target = document.index.first[name] {
                steps.append((target, false))
            }
        }
        return order
    }

    /// Conditional processing selects one switch branch before display
    /// suppression. Drawing and geometry must select the same branch.
    static func visibleChildren(
        of node: SVGDocument.Element, document: SVGDocument, attributes: [SVGAttributes]
    ) -> [Int] {
        if node.tag == "switch" {
            guard let child = node.children.first(where: {
                !document.nodes[$0].definition && !document.nodes[$0].tag.isEmpty && SVGViewport.matches(attributes[$0])
            }) else { return [] }
            return [child]
        }
        return node.children.filter { !document.nodes[$0].definition }
    }

    /// Geometry bounds in each element's local coordinate system. Coordinates
    /// stay floating point until checked against the rasterizer's integer range.
    static func localBounds(_ document: SVGDocument, attributes: [SVGAttributes]) -> [GRect?] {
        let viewport = document.viewport(attributes[0])
        let canvas = SIMD2(viewport.width, viewport.height)
        var sizes = [SIMD2<Float>](repeating: canvas, count: document.nodes.count)
        var frames: [Int: SVGViewport] = [:]
        var fonts = [Float](repeating: 12, count: document.nodes.count)
        for id in document.nodes.indices {
            let node = document.nodes[id]
            let font = node.parent.map { fonts[$0] } ?? 12
            fonts[id] = SVGViewport.length(attributes[id]["font-size"], default: font, relative: font, font: font)
            guard id != 0 else { continue }
            let parent = node.parent.map { sizes[$0] } ?? canvas
            let viewport = SVGViewport.resolve(tag: node.tag, fields: attributes[id], instance: nil, parent: parent)
            frames[id] = viewport
            sizes[id] = viewport?.size ?? parent
        }
        var result = [GRect?](repeating: nil, count: document.nodes.count)
        for id in boundsOrder(document) {
            let node = document.nodes[id]
            let fields = node.shape || node.tag == "image" || node.tag == "use"
                ? SVGViewport.geometry(attributes[id], size: sizes[id], font: fonts[id]) : attributes[id]
            guard fields["display"] != "none", SVGViewport.matches(fields) else { continue }
            if node.shape, let data = SVGViewport.path(tag: node.tag, fields: fields) {
                result[id] = pathBounds(GSVGPathParser.parse(data))
            } else if node.tag == "image" {
                let x = numeric(fields["x"]), y = numeric(fields["y"])
                result[id] = GRect.fromLTRB(x, y, x + numeric(fields["width"]), y + numeric(fields["height"]))
            } else if node.tag == "use", let name = node.reference, let target = document.index.first[name] {
                let frame = SVGViewport.resolve(tag: document.nodes[target].tag, fields: attributes[target],
                                                instance: fields, parent: sizes[id])
                let position = GTransform.translation(numeric(fields["x"]), numeric(fields["y"]))
                let targetTransform = localTransform(attributes[target], viewport: sizes[id])
                let matrix = GTransform.then(targetTransform, position)
                result[id] = (frame?.clip ?? result[target]).flatMap { mapped($0, with: matrix) }
            } else {
                for child in visibleChildren(of: node, document: document, attributes: attributes) {
                    let transform = localTransform(attributes[child], viewport: sizes[id])
                    guard let rect = result[child], let transformed = mapped(rect, with: transform) else { continue }
                    if let previous = result[id] {
                        result[id] = GRect.fromLTRB(
                            min(previous.left, transformed.left), min(previous.top, transformed.top),
                            max(previous.right, transformed.right), max(previous.bottom, transformed.bottom)
                        )
                    } else {
                        result[id] = transformed
                    }
                }
            }
            if let frame = frames[id] {
                result[id] = frame.clip ?? result[id].flatMap { mapped($0, with: frame.transform) }
            }
        }
        return result
    }

    func target(_ key: String, fields: SVGAttributes, tag: String) throws -> Int? {
        guard let value = fields[key] else { return nil }
        for ref in try SVGStylesheet.references(key, value, concrete: false) {
            if case .url(let name) = ref.target, let index = document.index.links[name],
               document.nodes[index].tag == tag { return index }
        }
        return nil
    }
}
