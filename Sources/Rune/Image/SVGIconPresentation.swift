import Foundation

extension SVGIconAdmission {
    private static let forbiddenAttributes: Set<String> = [
        "href", "src", "action", "formaction", "data", "poster", "background", "dynsrc", "lowsrc", "filter",
        "clip-path", "clippath", "mask", "marker", "marker-start", "marker-mid", "marker-end",
    ]

    private static let forbiddenReferences = [
        "url(", "javascript:", "vbscript:", "data:", "http:", "https:", "file:", "ftp:", "blob:",
        "filesystem:", "about:", "ws:", "wss:", "expression(", "@import",
    ]

    func checkAttribute(_ tag: String, _ name: String, _ value: String) throws {
        let lower = name.lowercased()
        let local = lower.lastIndex(of: ":").map { String(lower[lower.index(after: $0)...]) } ?? lower
        if lower.hasPrefix("on") || local.hasPrefix("on") ||
            Self.forbiddenAttributes.contains(lower) || Self.forbiddenAttributes.contains(local) {
            throw disallowed(tag, name)
        }
        let compact = String(decoding: value.utf8.filter { $0 > 32 && $0 != 127 }, as: UTF8.self).lowercased()
        if let bad = Self.forbiddenReferences.first(where: { compact.contains($0) }) {
            throw SVGDiagnostic(.disallowedReference,
                                "disallowed reference \(bad.debugDescription) in attribute \(name.debugDescription) on <\(tag)>",
                                element: tag, attribute: name)
        }
    }

    func disallowed(_ tag: String, _ name: String) -> SVGDiagnostic {
        SVGDiagnostic(.disallowedAttribute, "disallowed attribute \(name.debugDescription) on <\(tag)>", element: tag, attribute: name)
    }

    @discardableResult
    func allowed(_ tag: String, _ key: String, _ raw: String, _ choices: [String], exact: Bool = false) throws -> String {
        let value = exact ? raw : trim(raw)
        guard choices.contains(value) else {
            let kind = key == "type" ? "disallowed" : "invalid"
            throw invalid(tag, key, "\(kind) \(key) \(raw.debugDescription) on <\(tag)>")
        }
        return value
    }

    func applyPresentation(
        _ tag: String, _ key: String, _ raw: String, to attributes: inout Attributes, css: Bool = false
    ) throws {
        guard Self.presentation.contains(key) else {
            if css {
                throw SVGDiagnostic(.disallowedCSSProperty, "disallowed CSS property \(key.debugDescription) in style on <\(tag)>", element: tag, attribute: key)
            }
            throw disallowed(tag, key)
        }
        let value: String
        switch key {
        case "fill", "stroke", "color": value = try paint(tag, key, raw)
        case "stroke-width": value = format(try length(tag, key, raw, 0, limits.maxStrokeWidth))
        case "stroke-miterlimit": value = format(try length(tag, key, raw, 1, 100))
        case "stroke-linecap": value = try allowed(tag, key, raw, ["butt", "round", "square"])
        case "stroke-linejoin": value = try allowed(tag, key, raw, ["miter", "round", "bevel"])
        case "stroke-dasharray": value = try dashArray(tag, raw)
        case "stroke-dashoffset": value = format(try length(tag, key, raw, -1024, 1024))
        case "fill-rule", "clip-rule": value = try allowed(tag, key, raw, ["nonzero", "evenodd"])
        case "opacity", "fill-opacity", "stroke-opacity": value = format(try opacity(tag, key, raw))
        case "paint-order": value = try paintOrder(tag, raw)
        case "shape-rendering":
            value = try allowed(tag, key, raw, ["auto", "optimizeSpeed", "crispEdges", "geometricPrecision"])
        case "vector-effect": value = try allowed(tag, key, raw, ["none", "non-scaling-stroke"])
        case "visibility": value = try allowed(tag, key, raw, ["visible", "hidden", "collapse"])
        case "display":
            value = try allowed(tag, key, raw, ["none", "inline", "block", "initial"])
            if value != "none" {
                if css { attributes.removeAll(where: { $0.name == key }) }
                return
            }
        default: throw disallowed(tag, key)
        }
        // Styles override presentation attributes without emitting duplicates.
        if let index = attributes.firstIndex(where: { $0.name == key }) {
            attributes[index].value = value
        } else {
            attributes.append((key, value))
        }
    }

    func applyStyle(_ tag: String, _ raw: String?, to attributes: inout Attributes) throws {
        guard let raw else { return }
        if raw.contains("\\") || raw.contains("/*") {
            throw SVGDiagnostic(.disallowedCSSProperty, "disallowed CSS escape or comment in style on <\(tag)>", element: tag, attribute: "style")
        }
        var count = 0
        for text in raw.split(separator: ";") {
            let item = trim(String(text))
            if item.isEmpty { continue }
            count += 1
            guard count <= 32 else { throw limit(tag, "style", "style exceeds 32 declarations on <\(tag)>") }
            guard let separator = item.firstIndex(of: ":") else {
                throw invalid(tag, "style", "malformed style declaration \(item.debugDescription) on <\(tag)>")
            }
            let key = trim(String(item[..<separator]))
            let value = trim(String(item[item.index(after: separator)...]))
            if key == "color", safeVariable(value) { continue }
            if tag == "svg", key == "overflow", ["visible", "hidden", "auto", "scroll"].contains(value) { continue }
            try applyPresentation(tag, key, value, to: &attributes, css: true)
        }
    }

    private func safeVariable(_ raw: String) -> Bool {
        guard raw.hasPrefix("var(--"), raw.hasSuffix(")") else { return false }
        let name = raw.utf8.dropFirst(6).dropLast()
        return !name.isEmpty && name.count <= 64 && name.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private func paint(_ tag: String, _ key: String, _ raw: String) throws -> String {
        let text = trim(raw)
        switch text {
        case "none", "currentColor", "inherit": return text
        case "transparent": return "none"
        case "black": return "#000000"
        case "white": return "#ffffff"
        default: break
        }
        if text.hasPrefix("#") {
            let hex = text.utf8.dropFirst()
            guard [3, 4, 6, 8].contains(hex.count),
                  hex.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
                throw invalid(tag, key, "invalid hex color \(text.debugDescription) in \(key) on <\(tag)>")
            }
            return text
        }
        let rgba = text.hasPrefix("rgba(")
        guard text.hasSuffix(")"), rgba || text.hasPrefix("rgb(") else {
            throw invalid(tag, key, "disallowed paint value \(text.debugDescription) in \(key) on <\(tag)>")
        }
        let channels = try numbers(tag, key, String(text.dropFirst(rgba ? 5 : 4).dropLast()), maximum: 4)
        guard channels.count == (rgba ? 4 : 3) else {
            throw invalid(tag, key, "invalid rgb/rgba color in \(key) on <\(tag)>")
        }
        var result = "#"
        for (index, value) in channels.enumerated() {
            guard value >= 0, value <= (index == 3 ? 1 : 255) else {
                let reason = index == 3 ? "rgba alpha out of [0, 1]" : "rgb channel \(format(value)) out of [0, 255]"
                throw invalid(tag, key, "\(reason) in \(key) on <\(tag)>")
            }
            let byte = UInt8((index == 3 ? value * 255 : value).rounded())
            if byte < 16 { result += "0" }
            result += String(byte, radix: 16)
        }
        return result
    }

    func dashArray(_ tag: String, _ raw: String) throws -> String {
        let text = trim(raw)
        if text == "none" { return text }
        var entries: [Float] = []
        for part in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            guard entries.count < limits.maxDashEntries else {
                throw limit(tag, "stroke-dasharray", "stroke-dasharray exceeds \(limits.maxDashEntries) entries on <\(tag)>")
            }
            entries.append(try length(tag, "stroke-dasharray", String(part), 0, 1024))
        }
        guard !entries.isEmpty, entries.reduce(0, +) >= limits.minDashSum else {
            throw invalid(tag, "stroke-dasharray", "stroke-dasharray \(raw.debugDescription) invalid or too fine on <\(tag)>")
        }
        return formatList(entries)
    }

    private func paintOrder(_ tag: String, _ raw: String) throws -> String {
        let text = trim(raw)
        if text == "normal" { return text }
        let order = text.split(whereSeparator: { $0.isWhitespace })
        guard !order.isEmpty else { throw invalid(tag, "paint-order", "empty paint-order on <\(tag)>") }
        guard Set(order).count == order.count,
              order.allSatisfy({ ["fill", "stroke", "markers"].contains($0) }) else {
            throw invalid(tag, "paint-order", "invalid paint-order \(raw.debugDescription) on <\(tag)>")
        }
        return order.joined(separator: " ")
    }
}
