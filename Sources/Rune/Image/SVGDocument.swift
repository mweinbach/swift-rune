import Foundation

/// A validated raster SVG, distinct from the restricted icon format. Element
/// indices remain stable so references and costs can be resolved iteratively.
internal struct SVGDocument {
    static let namespace = "http://www.w3.org/2000/svg"
    static let xlink = "http://www.w3.org/1999/xlink"

    struct Element {
        let tag: String
        let parent: Int?
        let depth: Int
        let attributes: [String: String]
        let inlineStyles: [String]
        var children: [Int] = []
        var text = ""

        var id: String? { attributes["id"] }
        var href: String? { attributes["href"] ?? attributes["xlink:href"] }
        var reference: String? {
            guard let value = href, value.hasPrefix("#"), value.utf8.count > 1 else { return nil }
            return String(value.dropFirst())
        }

        var isStyle: Bool {
            tag == "style" && (attributes["type"]?.isEmpty != false || attributes["type"]?.lowercased() == "text/css")
        }

        var definition: Bool {
            switch tag {
            case "defs", "mask", "clipPath", "pattern", "filter", "marker", "symbol",
                 "linearGradient", "radialGradient", "style": true
            default: false
            }
        }

        var shape: Bool {
            switch tag {
            case "rect", "circle", "ellipse", "line", "polyline", "polygon", "path": true
            default: false
            }
        }

        var feImageTarget: Bool {
            shape || ["image", "text", "g", "switch", "svg", "use", "a"].contains(tag)
        }
    }

    private struct Open {
        let index: Int
        let name: String
        let emitted: Bool
        let namespaceChanges: [(String, String?)]
    }

    let nodes: [Element]
    let markup: String
    let documentNodes: Int
    let stylesheet: SVGStylesheet
    let index: Indexes

    private static func splitName(_ name: String) -> (String, String) {
        guard let separator = name.firstIndex(of: ":") else { return ("", name) }
        return (String(name[..<separator]), String(name[name.index(after: separator)...]))
    }

    init(
        _ text: String, maxDepth: Int, maxBytes: Int, subDepth: Int, subCount: inout Int
    ) throws {
        var elements: [Element] = []
        var output = ""
        var count = 1
        var stack: [Open] = []
        var namespaces = ["xlink": Self.xlink]
        let malformed = ImageLoadError("malformed SVG document")
        let outputLimit = min(Int.max / 4, maxBytes) * 4
        var scanner = try SVGIconScanner(text, maxAttrs: 65_535, raster: true)
        while let token = try scanner.next() {
            switch token {
            case .text(let text):
                guard let parent = stack.last else {
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw malformed }
                    continue
                }
                count += 1
                elements[parent.index].text += text
                if parent.emitted {
                    output += text.replacingOccurrences(of: "&", with: "&amp;")
                        .replacingOccurrences(of: "<", with: "&lt;")
                        .replacingOccurrences(of: ">", with: "&gt;")
                }
            case .close(let name):
                guard let open = stack.popLast(), open.name == name else { throw malformed }
                if open.emitted { output += "</\(elements[open.index].tag)>" }
                for (key, value) in open.namespaceChanges { namespaces[key] = value }
            case .open(let name, let raw, let closed):
                guard !stack.isEmpty || elements.isEmpty else { throw malformed }
                guard stack.count <= maxDepth else { throw ImageLoadError("SVG exceeds maximum nesting depth of \(maxDepth)") }
                count += 1
                guard elements.count < ImageSVGSecurity.maxSVGNodes else {
                    throw ImageLoadError("SVG exceeds maximum node count of \(ImageSVGSecurity.maxSVGNodes)")
                }
                var changes: [(String, String?)] = []
                for (key, value) in raw where key == "xmlns" || key.hasPrefix("xmlns:") {
                    let key = key == "xmlns" ? "" : String(key.dropFirst(6))
                    changes.append((key, namespaces[key]))
                    namespaces[key] = value
                }
                let (prefix, local) = Self.splitName(name)
                let ns = namespaces[prefix]
                let svg = ns == Self.namespace || (prefix.isEmpty && (ns == nil || ns == ""))
                let tag = svg ? local : ""
                if elements.isEmpty && tag != "svg" { throw malformed }
                let emitted = (stack.last?.emitted ?? true) && svg && !["script", "foreignObject"].contains(local)
                var attrs: [String: String] = [:]
                var styles: [String] = []
                for (key, value) in raw {
                    let (scope, local) = Self.splitName(key)
                    if local == "style" { styles.append(value) }
                    if local.lowercased().hasPrefix("on") || key == "xmlns" || scope == "xmlns" { continue }
                    if scope.isEmpty {
                        attrs[local] = value
                    } else if namespaces[scope] == Self.namespace {
                        if attrs[local] == nil { attrs[local] = value }
                    } else if namespaces[scope] == Self.xlink {
                        attrs["xlink:" + local] = value
                    } else if key == "xml:space" || key == "xml:lang" {
                        attrs[key] = value
                    }
                }
                for key in ["href", "xlink:href"] {
                    guard let raw = attrs[key] else { continue }
                    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if value.hasPrefix("#") {
                        attrs[key] = value
                    } else if tag == "image" || tag == "feImage" {
                        attrs[key] = try Self.checkedImageURL(value, depth: subDepth, count: &subCount)
                    } else {
                        attrs[key] = nil
                    }
                }
                let index = elements.count
                let parent = stack.last?.index
                if let parent { elements[parent].children.append(index) }
                elements.append(Element(tag: tag, parent: parent, depth: stack.count, attributes: attrs, inlineStyles: styles))
                if emitted {
                    output += "<\(tag)"
                    if index == 0 { output += " xmlns=\"\(Self.namespace)\" xmlns:xlink=\"\(Self.xlink)\"" }
                    let ordered = attrs.sorted { $0.key < $1.key }.map { (name: $0.key, value: $0.value) }
                    SVGIconScanner.appendAttributes(ordered, to: &output)
                    output += closed ? "/>" : ">"
                }
                if closed {
                    for (key, value) in changes { namespaces[key] = value }
                } else {
                    stack.append(Open(index: index, name: name, emitted: emitted, namespaceChanges: changes))
                }
            }
            guard output.utf8.count <= outputLimit else { throw ImageLoadError("SVG text expansion exceeds maximum byte budget") }
        }
        guard !elements.isEmpty, stack.isEmpty else { throw malformed }
        nodes = elements
        markup = output
        documentNodes = count
        stylesheet = try SVGStylesheet(elements)
        index = try Indexes(elements)
    }

    /// Resolve only bounded inline images. Local and network references, and
    /// nested SVGs beyond the recursion cap, remain transparent.
    private static func checkedImageURL(_ value: String, depth: Int, count: inout Int) throws -> String? {
        guard value.prefix(5).lowercased() == "data:", let comma = value.firstIndex(of: ",") else { return nil }
        let header = value[value.index(value.startIndex, offsetBy: 5)..<comma]
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let format = header.first ?? ""
        let nested = format == "image/svg+xml"
        if nested && depth >= ImageSVGSecurity.maxSubSVGDepth { return nil }
        let payload = value[value.index(after: comma)...]
        let bytes: Data
        if header.contains("base64") {
            guard let data = Data(base64Encoded: String(payload.filter { !$0.isWhitespace })) else { return nil }
            bytes = data
        } else {
            var result = Data()
            var iterator = payload.utf8.makeIterator()
            while let byte = iterator.next() {
                if byte == 37 {
                    guard let hi = iterator.next(), let lo = iterator.next(),
                          let digit = UInt8(String(decoding: [hi, lo], as: UTF8.self), radix: 16) else { return nil }
                    result.append(digit)
                } else {
                    result.append(byte)
                }
            }
            bytes = result
        }
        if nested {
            guard count < ImageSVGSecurity.maxSubSVGCount else {
                throw ImageLoadError("SVG exceeds maximum embedded SVG count of \(ImageSVGSecurity.maxSubSVGCount)")
            }
            count += 1
            let child = try ImageSVGSecurity.prepareDocument(
                bytes, maxBytes: ImageSVGSecurity.maxSubSVGBytes, subDepth: depth + 1, subCount: &count
            )
            return "data:image/svg+xml;base64," + Data(child.markup.utf8).base64EncodedString()
        }
        let detected: String?
        if bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { detected = "image/png" }
        else if bytes.starts(with: [255, 216, 255]) { detected = "image/jpeg" }
        else if bytes.starts(with: "GIF87a".utf8) || bytes.starts(with: "GIF89a".utf8) { detected = "image/gif" }
        else if bytes.starts(with: "RIFF".utf8) && bytes.dropFirst(8).starts(with: "WEBP".utf8) { detected = "image/webp" }
        else { detected = nil }
        if ["image/png", "image/jpeg", "image/jpg", "image/gif", "image/webp"].contains(format) {
            try ImageHeaderValidator.check(bytes)
        } else if format.isEmpty || format == "text/plain" {
            guard detected != nil else { return nil }
            try ImageHeaderValidator.check(bytes)
        } else {
            return nil
        }
        guard let detected else { return nil }
        return "data:\(detected);base64," + bytes.base64EncodedString()
    }
}
