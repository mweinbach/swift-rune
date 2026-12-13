import Foundation

extension SVGIconAdmission {
    private func checked(_ tag: String, _ name: String, _ value: String) throws -> Bool {
        if name == "xmlns" {
            guard value == "http://www.w3.org/2000/svg" else { throw invalid(tag, name, "invalid xmlns \(value.debugDescription) on <\(tag)>") }
            return false
        }
        if tag == "svg", name == "xmlns:xlink" {
            guard value == "http://www.w3.org/1999/xlink" else { throw invalid(tag, name, "invalid xmlns:xlink \(value.debugDescription) on <svg>") }
            return false
        }
        try checkAttribute(tag, name, value)
        return !["id", "class", "role", "aria-hidden", "aria-label"].contains(name) && !name.hasPrefix("data-")
    }

    func validateRoot(_ attrs: Attributes) throws -> (side: Float, tx: Float, ty: Float, attributes: Attributes) {
        var viewBox: [Float]?
        var width: Float?, height: Float?
        var presentation: Attributes = []
        var style: String?
        for (name, value) in attrs {
            guard try checked("svg", name, value) else { continue }
            switch name {
            case "viewBox":
                let n = try numbers("svg", name, value, maximum: 8)
                guard n.count == 4 else { throw invalid("svg", name, "invalid viewBox \(value.debugDescription) on <svg>") }
                guard abs(n[0]) <= limits.maxViewDim, abs(n[1]) <= limits.maxViewDim,
                      n[2] >= limits.minViewDim, n[2] <= limits.maxViewDim,
                      n[3] >= limits.minViewDim, n[3] <= limits.maxViewDim else {
                    throw limit("svg", name, "viewBox \(value.debugDescription) out of bounds on <svg>")
                }
                viewBox = n
            case "width": width = try rootDimension(name, value)
            case "height": height = try rootDimension(name, value)
            case "x", "y": _ = try length("svg", name, value, -limits.maxViewDim, limits.maxViewDim)
            case "version": try allowed("svg", name, value, ["1.0", "1.1", "2.0"])
            case "xml:space": try allowed("svg", name, value, ["default", "preserve"])
            case "overflow": try allowed("svg", name, value, ["visible", "hidden", "auto", "scroll"])
            case "preserveAspectRatio": try validateAspectRatio(value)
            case "image-rendering": try allowed("svg", name, value, ["auto", "optimizeSpeed", "optimizeQuality"])
            case "text-rendering": try allowed("svg", name, value, ["auto", "optimizeSpeed", "optimizeLegibility", "geometricPrecision"])
            case "style": style = value
            case "focusable", "tabindex": break
            default: try applyPresentation("svg", name, value, to: &presentation)
            }
        }
        try applyStyle("svg", style, to: &presentation)
        let x, y, w, h: Float
        if let viewBox {
            (x, y, w, h) = (viewBox[0], viewBox[1], viewBox[2], viewBox[3])
        } else if let width, let height {
            (x, y, w, h) = (0, 0, width, height)
        } else {
            throw SVGDiagnostic(.invalidValue, "SVG needs viewBox or numeric width and height", element: "svg")
        }
        let side = max(w, h)
        let tx = -x + (side - w) * 0.5
        let ty = -y + (side - h) * 0.5
        guard side.isFinite, tx.isFinite, ty.isFinite, abs(tx) <= limits.maxCoord, abs(ty) <= limits.maxCoord else {
            throw limit("svg", "viewBox", "viewBox centering translation exceeds coordinate bounds on <svg>")
        }
        return (side, tx, ty, presentation)
    }

    func validateMetadata(_ tag: String, _ attrs: Attributes) throws {
        for (name, value) in attrs {
            guard try checked(tag, name, value) else { continue }
            switch name {
            case "lang", "xml:lang": break
            case "xml:space": try allowed(tag, name, value, ["default", "preserve"])
            default: throw disallowed(tag, name)
            }
        }
    }

    private static let dimensions: [String: Set<String>] = [
        "circle": ["cx", "cy", "r"],
        "ellipse": ["cx", "cy", "rx", "ry"],
        "rect": ["x", "y", "width", "height", "rx", "ry"],
        "line": ["x1", "x2", "y1", "y2"],
    ]

    func validateGroup(_ attrs: Attributes, parent: Affine) throws -> (Attributes, Affine) {
        try validateShape("g", attrs, parent: parent)
    }

    func validateShape(_ tag: String, _ attrs: Attributes, parent: Affine) throws -> (Attributes, Affine) {
        var kept: Attributes = []
        var matrix = parent
        var style: String?
        let requiresPoints = tag == "polyline" || tag == "polygon"
        for (name, value) in attrs {
            guard try checked(tag, name, value) else { continue }
            if Self.dimensions[tag]?.contains(name) == true {
                let unsigned = ["r", "rx", "ry", "width", "height"].contains(name)
                kept.append((name, format(try coordinate(tag, name, value, nonnegative: unsigned))))
                continue
            }
            switch name {
            case "d" where tag == "path":
                kept.append((name, try validatePath(value)))
            case "points" where requiresPoints:
                kept.append((name, try points(tag, value)))
            case "transform":
                let (normalized, combined) = try transform(tag, value, parent: parent)
                matrix = combined
                kept.append((name, normalized))
            case "pathLength" where tag != "g":
                let number = try finite(tag, name, value)
                guard number > 0, number <= 1e6 else { throw invalid(tag, name, "pathLength \(value.debugDescription) out of bounds on <\(tag)>") }
            case "style": style = value
            default: try applyPresentation(tag, name, value, to: &kept)
            }
        }
        try applyStyle(tag, style, to: &kept)
        if tag == "path", !kept.contains(where: { $0.name == "d" }) {
            throw SVGDiagnostic(.invalidValue, "<path> missing d attribute", element: tag)
        }
        if requiresPoints, !kept.contains(where: { $0.name == "points" }) {
            throw SVGDiagnostic(.invalidValue, "<\(tag)> missing points attribute", element: tag)
        }
        return (kept, matrix)
    }

    private static let animationKeys: Set<String> = [
        "r", "cx", "cy", "rx", "ry", "x", "y", "width", "height", "x1", "y1", "x2", "y2",
        "opacity", "fill-opacity", "stroke-opacity", "stroke-width", "stroke-dashoffset", "stroke-dasharray",
    ]

    func validateAnimation(_ tag: String, _ attrs: Attributes) throws -> Attributes {
        let transform = tag == "animateTransform"
        let dashes = !transform && attrs.contains(where: { $0.name == "attributeName" && $0.value == "stroke-dasharray" })
        var result: Attributes = []
        var hasAttribute = false, hasDuration = false, hasTarget = false
        for (name, value) in attrs {
            try checkAttribute(tag, name, value)
            let clean: String
            switch name {
            case "attributeName":
                guard transform ? value == "transform" : Self.animationKeys.contains(value) else {
                    throw SVGDiagnostic(.disallowedAttribute, "disallowed attributeName \(value.debugDescription) on <\(tag)>",
                                        element: tag, attribute: name)
                }
                hasAttribute = true
                clean = value
            case "type" where transform:
                clean = try allowed(tag, name, value, ["translate", "scale", "rotate", "skewX", "skewY"], exact: true)
            case "dur", "begin":
                if name == "dur" { hasDuration = true }
                if tag == "set", name == "dur", trim(value) == "indefinite" {
                    clean = "indefinite"
                } else {
                    let seconds = try clock(tag, name, value)
                    let minimum = name == "dur" ? limits.minDurSecs : -limits.maxClockSecs
                    guard seconds >= minimum, seconds <= limits.maxClockSecs else {
                        throw limit(tag, name, "\(name) \(value.debugDescription) out of bounds on <\(tag)>")
                    }
                    clean = format(seconds) + "s"
                }
            case "repeatCount":
                if trim(value) == "indefinite" {
                    clean = "indefinite"
                } else {
                    let count = try finite(tag, name, value)
                    guard count >= 0.001, count <= limits.maxRepeatCount else {
                        throw limit(tag, name, "invalid repeatCount \(value.debugDescription) on <\(tag)>")
                    }
                    clean = format(count)
                }
            case "calcMode": clean = try allowed(tag, name, value, ["linear", "discrete", "spline", "paced"], exact: true)
            case "fill": clean = try allowed(tag, name, value, ["freeze", "remove"], exact: true)
            case "additive": clean = try allowed(tag, name, value, ["replace", "sum"], exact: true)
            case "values", "keyTimes", "keySplines":
                clean = try keyframes(tag, name, value, dashes: dashes)
                if name == "values" { hasTarget = true }
            case "from", "to", "by":
                if dashes && name == "by" { throw invalid(tag, name, "stroke-dasharray does not support by") }
                clean = try keyframe(tag, name, value, dashes: dashes)
                if name != "from" { hasTarget = true }
            case "id", "attributeType": continue
            default: throw disallowed(tag, name)
            }
            result.append((name, clean))
        }
        guard hasAttribute, hasTarget, hasDuration || tag == "set" else {
            throw SVGDiagnostic(.invalidValue, "incomplete <\(tag)> element", element: tag)
        }
        return result
    }

    private func keyframes(_ tag: String, _ key: String, _ raw: String, dashes: Bool) throws -> String {
        var clean: [String] = []
        for (index, part) in raw.split(separator: ";", omittingEmptySubsequences: false).enumerated() {
            guard index <= limits.maxKeyframes else { throw limit(tag, key, "\(key) count out of bounds on <\(tag)>") }
            let item = trim(String(part))
            if item.isEmpty { continue }
            guard clean.count < limits.maxKeyframes else { throw limit(tag, key, "\(key) count out of bounds on <\(tag)>") }
            clean.append(try keyframe(tag, key, item, dashes: dashes))
        }
        guard !clean.isEmpty else {
            let reason = key == "values" ? "empty values" : "\(key) count out of bounds"
            throw invalid(tag, key, "\(reason) on <\(tag)>")
        }
        return clean.joined(separator: ";")
    }

    private func keyframe(_ tag: String, _ key: String, _ item: String, dashes: Bool) throws -> String {
        if key == "keyTimes" {
            let n = try finite(tag, key, item)
            guard (0...1).contains(n) else { throw invalid(tag, key, "keyTimes value \(item.debugDescription) out of [0, 1] on <\(tag)>") }
            return format(n)
        }
        if key == "keySplines" {
            let n = try numbers(tag, key, item, maximum: 4)
            guard n.count == 4, (0...1).contains(n[0]), (0...1).contains(n[2]),
                  n[1] >= limits.minSplineY, n[1] <= limits.maxSplineY,
                  n[3] >= limits.minSplineY, n[3] <= limits.maxSplineY else {
                throw invalid(tag, key, "invalid keySplines segment \(item.debugDescription) on <\(tag)>")
            }
            return formatList(n)
        }
        if dashes { return try dashArray(tag, item) }
        let values = try numbers(tag, key, item, maximum: 3)
        guard !values.isEmpty, values.allSatisfy({ abs($0) <= 36_000 }) else {
            let label = key == "values" ? "keyframe value" : key
            throw invalid(tag, key, "invalid \(label) \(item.debugDescription) on <\(tag)>")
        }
        return formatList(values)
    }
}
