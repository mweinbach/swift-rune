import Foundation

private let stripContainers: Set<String> = [
    "script", "style", "iframe", "object", "applet", "template", "foreignobject", "noscript",
    "handler", "listener", "animate", "animatemotion", "animatetransform", "set",
]
private let stripVoid: Set<String> = ["embed", "meta", "base", "link", "use"]
private let urlAttributes: Set<String> = ["href", "src", "xlink:href", "action", "poster", "background", "data", "cite"]

/// Removing one tag can join two fragments of another tag. Repeat until
/// stable, then fail closed on adversarial input that exceeds the pass bound.
private func fixedPoint(_ raw: String, scriptsOnly: Bool) -> String {
    var current = raw.utf8.filter { $0 != 0 }
    for _ in 0..<16 {
        let next = MarkupScanner(bytes: current).sanitized(scriptsOnly: scriptsOnly)
        if current == next { return String(decoding: next, as: UTF8.self) }
        current = next
    }
    return String(decoding: current, as: UTF8.self).replacingOccurrences(of: "<", with: "&lt;")
}

public func stripScriptTags(_ html: String) -> String { fixedPoint(html, scriptsOnly: true) }

public func sanitizeHTMLFragment(_ raw: String) -> String { fixedPoint(raw, scriptsOnly: false) }

public func escapeStyleText(_ css: String) -> String {
    let scan = MarkupScanner(bytes: css.utf8.filter { $0 != 0 })
    var out: [UInt8] = []
    out.reserveCapacity(scan.count)
    for index in scan.bytes.indices {
        out.append(scan.bytes[index])
        if scan.bytes[index] == 60 && scan.matches("/style", at: index + 1) { out.append(92) }
    }
    return String(decoding: out, as: UTF8.self)
}

/// Reject active SVG at ingestion, before it becomes a standalone browser
/// resource. XML namespace prefixes cannot hide script or foreignObject.
public func validateSVGStill(_ bytes: [UInt8]) throws {
    guard String(validating: bytes, as: UTF8.self) != nil else { throw PreviewError("SVG still must be valid UTF-8") }
    try requirePreview(!bytes.contains(0), "SVG still must not contain NUL bytes")
    let scan = MarkupScanner(bytes: bytes)
    for i in bytes.indices where bytes[i] == 60 {
        if scan.matches("!doctype", at: i + 1) || scan.matches("!entity", at: i + 1) {
            throw PreviewError("SVG still must not contain DOCTYPE or ENTITY declarations")
        }
    }
    var cursor = 0
    while let i = bytes[cursor...].firstIndex(of: 60) {
        if scan.matches("!--", at: i + 1) {
            guard let end = scan.find("-->", from: i + 4) else { throw PreviewError("SVG still contains an unclosed comment") }
            cursor = end + 3
        } else if scan.matches("?", at: i + 1) {
            let leading = scan.text(0..<i).drop(while: { $0 == "\u{feff}" }).allSatisfy(\.isWhitespace)
            try requirePreview(leading && scan.matches("xml", at: i + 2) && i + 5 < bytes.count &&
                               bytes[i + 5].asciiSpace, "SVG still contains a disallowed XML processing instruction")
            guard let end = scan.find("?>", from: i + 2) else { throw PreviewError("SVG still contains an unclosed XML declaration") }
            cursor = end + 2
        } else if scan.matches("!", at: i + 1) {
            guard let end = scan.tagEnd(i + 1) else { throw PreviewError("SVG still contains an unclosed XML declaration") }
            cursor = end + 1
        } else if let tag = scan.tag(at: i) {
            try requirePreview(!stripContainers.contains(tag.local) && !stripVoid.contains(tag.local),
                               "SVG still contains disallowed element <\(scan.text(tag.name))>")
            guard let end = scan.tagEnd(tag.end, closing: tag.closing, stopAtLessThan: true), bytes[end] == 62 else {
                throw PreviewError("SVG still contains a malformed or unclosed tag")
            }
            if !tag.closing {
                _ = try scan.attributes(tag.end..<end) { name, value in
                    let key = name.lowercased()
                    if unsafeAttribute(key, value) || (key == "style" && dangerousCSS(value ?? "")) {
                        throw PreviewError.diagnostic("SVG still rejected: disallowed attribute '\(name)'")
                    }
                }
            }
            cursor = end + 1
        } else {
            cursor = i + 1
        }
    }
}

private extension MarkupScanner {
    func sanitized(scriptsOnly: Bool) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        var cursor = 0
        var i = 0
        while let lt = bytes[i...].firstIndex(of: 60) {
            i = lt + 1
            if !scriptsOnly && matches("!--", at: i) {
                out.append(contentsOf: bytes[cursor..<lt])
                cursor = find("-->", from: lt + 4).map { $0 + 3 } ?? count
                i = cursor
                continue
            }
            guard let tag = tag(at: lt) else { continue }
            if scriptsOnly && tag.local != "script" { continue }
            out.append(contentsOf: bytes[cursor..<lt])
            if stripContainers.contains(tag.local) || stripVoid.contains(tag.local) {
                cursor = skipTag(tag)
                if !tag.closing && stripContainers.contains(tag.local) {
                    cursor = closingTag(tag.local, from: cursor)?.upperBound ?? count
                }
            } else if let end = tagEnd(tag.end, closing: tag.closing, stopAtLessThan: true), bytes[end] == 62 {
                out.append(60)
                if tag.closing { out.append(47) }
                out.append(contentsOf: bytes[tag.name])
                if !tag.closing {
                    let selfClosing = attributes(tag.end..<end) { name, value in
                        let key = name.lowercased()
                        guard !unsafeAttribute(key, value) else { return }
                        var safe = value
                        if key == "style" {
                            let style = cleanInlineStyle(value ?? "")
                            guard !style.isEmpty else { return }
                            safe = style
                        }
                        out.append(32)
                        out.append(contentsOf: name.utf8)
                        if let safe {
                            out.append(contentsOf: [61, 34])
                            for b in safe.utf8 {
                                switch b {
                                case 34: out.append(contentsOf: "&quot;".utf8)
                                case 60: out.append(contentsOf: "&lt;".utf8)
                                case 62: out.append(contentsOf: "&gt;".utf8)
                                case 0: break
                                default: out.append(b)
                                }
                            }
                            out.append(34)
                        }
                    }
                    if selfClosing { out.append(contentsOf: [32, 47]) }
                }
                out.append(62)
                cursor = end + 1
            } else {
                out.append(contentsOf: "&lt;".utf8)
                cursor = lt + 1
            }
            i = cursor
        }
        out.append(contentsOf: bytes[cursor...])
        return out
    }
}

private func unsafeAttribute(_ key: String, _ value: String?) -> Bool {
    if key.hasPrefix("on") || key == "srcdoc" || key == "formaction" { return true }
    guard urlAttributes.contains(key), let value else { return false }
    var prefix: [UInt8] = []
    for c in decodedScheme(value).unicodeScalars {
        if c.properties.generalCategory == .control || c.value == 32 { continue }
        if !c.isASCII { break }
        prefix.append(UInt8(c.value).asciiLower)
        if prefix.count == 11 { break }
    }
    return prefix.starts(with: "javascript:".utf8) || prefix.starts(with: "vbscript:".utf8) || prefix.starts(with: "data:".utf8)
}

private func cleanInlineStyle(_ raw: String) -> String {
    raw.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty && !dangerousCSS($0) }.joined(separator: ";")
}

private func dangerousCSS(_ raw: String) -> Bool {
    var compact = ""
    compact.reserveCapacity(raw.utf8.count)
    for c in decodedScheme(raw).unicodeScalars {
        if c.properties.generalCategory != .control && c.value != 32 && c.value != 92 {
            compact.unicodeScalars.append(c.isASCII ? Unicode.Scalar(UInt8(c.value).asciiLower) : c)
        }
    }
    return ["expression(", "url(", "@import", "javascript:", "vbscript:", "-moz-binding", "behavior:", "/*"]
        .contains { compact.contains($0) }
}

private let entities: [String: Unicode.Scalar] = [
    "colon": ":", "tab": "\t", "newline": "\n", "amp": "&", "quot": "\"", "apos": "'",
]

private func decodedScheme(_ raw: String) -> String {
    guard raw.utf8.contains(38) else { return raw }
    let bytes = Array(raw.utf8)
    var result: [UInt8] = []
    result.reserveCapacity(bytes.count)
    var i = 0
    while i < bytes.count {
        if bytes[i] == 38, let (scalar, next) = entity(bytes, at: i + 1) {
            result.append(contentsOf: scalar.utf8)
            i = next
        } else {
            result.append(bytes[i])
            i += 1
        }
    }
    return String(decoding: result, as: UTF8.self)
}

private func entity(_ bytes: [UInt8], at start: Int) -> (Unicode.Scalar, Int)? {
    guard start < bytes.count else { return nil }
    let scan = bytes[start...].prefix(13)
    if bytes[start] != 35 {
        guard let end = scan.firstIndex(of: 59),
              let scalar = entities[String(decoding: bytes[start..<end], as: UTF8.self).lowercased()] else { return nil }
        return (scalar, end + 1)
    }
    let hex = start + 1 < bytes.count && bytes[start + 1].asciiLower == 120
    let first = start + (hex ? 2 : 1)
    let digits = bytes[first...].prefix(while: { hex ? $0.asciiHex : $0.asciiDigit })
    let count = digits.count
    guard count > 0 else { return nil }
    let terminated = first + count < bytes.count && bytes[first + count] == 59
    let end = first + (terminated ? count : min(count, 8))
    guard let n = UInt32(String(decoding: bytes[first..<end], as: UTF8.self), radix: hex ? 16 : 10),
          let scalar = Unicode.Scalar(n) else { return nil }
    return (scalar, terminated ? end + 1 : end)
}
