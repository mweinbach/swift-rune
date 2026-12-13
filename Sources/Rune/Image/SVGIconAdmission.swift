import Foundation

/// Admit a restricted icon using the default geometry and animation limits.
public func admitIconSVG(_ raw: String) throws -> SanitizedSVG {
    try sanitizeSVG(raw, limits: .defaultIcon)
}

/// Validate bounded plain geometry and SMIL and return normalized inner SVG.
/// The returned body is intended for Rune's icon compiler.
public func sanitizeSVG(_ raw: String, limits: SVGLimits = .defaultIcon) throws -> SanitizedSVG {
    try SVGIconAdmission(limits: limits).parse(raw)
}

public func admitIconSvg(_ raw: String) throws -> SanitizedSvg { try admitIconSVG(raw) }

public func sanitizeSvg(_ raw: String, limits: SvgLimits = .defaultIcon) throws -> SanitizedSvg {
    try sanitizeSVG(raw, limits: limits)
}

internal struct SVGIconAdmission {
    typealias Attributes = SVGIconScanner.Attributes
    let limits: SVGLimits

    private enum Tag {
        case svg, group, shape, animation, metadata

        init(_ name: String) throws {
            switch name {
            case "svg": self = .svg
            case "g": self = .group
            case "path", "circle", "ellipse", "rect", "line", "polyline", "polygon": self = .shape
            case "animate", "animateTransform", "set": self = .animation
            case "title", "desc": self = .metadata
            default: throw SVGDiagnostic(.disallowedElement, "disallowed element <\(name)>", element: name)
            }
        }
    }

    private struct Open {
        let name: String
        let tag: Tag
        let transform: Affine
    }

    static let presentation: Set<String> = [
        "fill", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin", "stroke-miterlimit",
        "stroke-dasharray", "stroke-dashoffset", "fill-rule", "clip-rule", "opacity", "fill-opacity",
        "stroke-opacity", "paint-order", "shape-rendering", "vector-effect", "visibility", "display", "color",
    ]

    func invalid(_ tag: String, _ key: String, _ reason: String) -> SVGDiagnostic {
        SVGDiagnostic(.invalidValue, reason, element: tag, attribute: key)
    }

    func limit(_ tag: String, _ key: String, _ reason: String) -> SVGDiagnostic {
        SVGDiagnostic(.limitExceeded, reason, element: tag, attribute: key)
    }

    private func check(_ value: Int, maximum: Int, kind: String, tag: String) throws {
        guard value <= maximum else {
            throw SVGDiagnostic(.limitExceeded, "SVG exceeds \(kind) limit (\(maximum))", element: tag)
        }
    }

    fileprivate func parse(_ raw: String) throws -> SanitizedSVG {
        guard !raw.isEmpty else { throw SVGDiagnostic(.empty, "empty SVG") }
        guard raw.utf8.count <= limits.maxSVGBytes else {
            throw SVGDiagnostic(.limitExceeded, "SVG size \(raw.utf8.count) bytes exceeds \(limits.maxSVGBytes) byte limit")
        }
        var scanner = try SVGIconScanner(raw, maxAttrs: limits.maxAttrsPerTag)
        var stack: [Open] = []
        var elements = 0
        var shapes = 0
        var layers = 0
        var animations = 0
        var view: Float?
        var wrapper = false
        var body = ""
        body.reserveCapacity(min(raw.utf8.count, 4096, max(0, limits.maxOutputBytes)))

        func accountOpacity(_ attributes: Attributes, tag: String) throws {
            if attributes.contains(where: { $0.name == "opacity" && (Float($0.value) ?? 1) < 1 }) {
                layers += 1
                try check(layers, maximum: limits.maxLayers, kind: "opacity layer", tag: tag)
            }
        }

        while let token = try scanner.next() {
            switch token {
            case .text(let text):
                if stack.last?.tag == .metadata {
                    _ = try SVGIconScanner.decodeEntities(text)
                } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw SVGDiagnostic(.invalidValue, "unexpected text content in SVG")
                }
            case .close(let name):
                guard let open = stack.popLast() else {
                    throw SVGDiagnostic(.malformedXML, "unmatched closing tag </\(name)>", element: name)
                }
                guard open.name == name else {
                    throw SVGDiagnostic(.malformedXML,
                                        "mismatched closing tag </\(name)> (expected </\(open.name)>)", element: name)
                }
                switch open.tag {
                case .svg:
                    if wrapper { body += "</g>"; wrapper = false }
                case .metadata: break
                default: body += "</\(name)>"
                }
            case .open(let name, let attrs, let selfClosing):
                let parent = stack.last
                if parent?.tag == .metadata {
                    throw SVGDiagnostic(.disallowedElement, "nested element <\(name)> inside metadata tag", element: name)
                }
                let tag = try Tag(name)
                if view == nil {
                    guard tag == .svg else {
                        throw SVGDiagnostic(.disallowedElement, "root element must be <svg>, got <\(name)>", element: name)
                    }
                } else if parent == nil {
                    throw SVGDiagnostic(.malformedXML, "trailing element <\(name)> after </svg>", element: name)
                } else if tag == .svg {
                    throw SVGDiagnostic(.disallowedElement, "nested <svg> is not allowed", element: name)
                }
                elements += 1
                try check(elements, maximum: limits.maxElements, kind: "element", tag: name)
                if parent?.tag == .animation {
                    throw SVGDiagnostic(.disallowedElement, "nested element <\(name)> inside animation tag", element: name)
                }
                if parent?.tag == .shape && tag != .animation && tag != .metadata {
                    throw SVGDiagnostic(.disallowedElement, "nested element <\(name)> inside shape tag", element: name)
                }
                let depth = stack.count + (wrapper ? 1 : 0) + (selfClosing ? 0 : 1)
                try check(depth, maximum: limits.maxDepth, kind: "nesting depth", tag: name)
                var transform = parent?.transform ?? .identity
                var kept: Attributes = []
                switch tag {
                case .svg:
                    let root = try validateRoot(attrs)
                    view = root.side
                    if !selfClosing {
                        let translate = abs(root.tx) > 1e-4 || abs(root.ty) > 1e-4
                        wrapper = translate || !root.attributes.isEmpty
                        if wrapper {
                            try check(2, maximum: limits.maxDepth, kind: "nesting depth", tag: name)
                            try accountOpacity(root.attributes, tag: name)
                            body += "<g"
                            if translate {
                                transform = .translation(Double(root.tx), Double(root.ty))
                                body += " transform=\"translate(\(format(root.tx)) \(format(root.ty)))\""
                            }
                            SVGIconScanner.appendAttributes(root.attributes, to: &body)
                            body += ">"
                        }
                    }
                case .metadata:
                    try validateMetadata(name, attrs)
                case .group:
                    (kept, transform) = try validateGroup(attrs, parent: transform)
                    try accountOpacity(kept, tag: name)
                case .shape:
                    shapes += 1
                    try check(shapes, maximum: limits.maxShapes, kind: "shape", tag: name)
                    (kept, transform) = try validateShape(name, attrs, parent: transform)
                case .animation:
                    guard parent?.tag == .group || parent?.tag == .shape else {
                        throw SVGDiagnostic(.invalidValue, "animation <\(name)> must sit inside a shape or group", element: name)
                    }
                    animations += 1
                    try check(animations, maximum: limits.maxAnimations, kind: "animation", tag: name)
                    kept = try validateAnimation(name, attrs)
                }
                if tag != .svg && tag != .metadata {
                    body += "<\(name)"
                    SVGIconScanner.appendAttributes(kept, to: &body)
                    body += selfClosing ? "/>" : ">"
                }
                if !selfClosing { stack.append(Open(name: name, tag: tag, transform: transform)) }
            }
            guard body.utf8.count <= limits.maxOutputBytes else {
                throw SVGDiagnostic(.limitExceeded, "sanitized SVG body exceeds \(limits.maxOutputBytes) byte limit")
            }
        }
        guard let view, stack.isEmpty else { throw SVGDiagnostic(.malformedXML, "incomplete SVG document") }
        guard shapes > 0 else { throw SVGDiagnostic(.invalidValue, "SVG draws no geometry") }
        let color = ["fill=\"#", "stroke=\"#", "stop-color=\"#"].contains(where: { body.contains($0) })
        return SanitizedSVG(view: view, body: body, animated: animations > 0, isColor: color)
    }
}
