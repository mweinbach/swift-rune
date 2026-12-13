import Foundation
import Rune

/// The icon-pack wire format accepts a fragment without an outer SVG tag.
/// Validate the complete fragment before publishing it to the icon cache.
struct IconPackSVG {
    private let bytes: [UInt8]
    private var cursor = 0
    private static let shapes: Set<String> = [
        "path", "rect", "circle", "ellipse", "line", "polygon", "polyline", "use",
    ]
    private static let containers: Set<String> = [
        "g", "defs", "clipPath", "mask", "linearGradient", "radialGradient", "stop",
    ]

    init(_ body: String) { bytes = Array(body.utf8) }

    private var current: UInt8 { cursor < bytes.count ? bytes[cursor] : 0 }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard current == byte else { return false }
        cursor += 1
        return true
    }

    private mutating func whitespace() {
        while current == 32 || current == 9 || current == 10 || current == 13 { cursor += 1 }
    }

    private var letter: Bool { (97...122).contains(current | 32) }

    private mutating func identifier() -> String? {
        guard letter else { return nil }
        let start = cursor
        repeat { cursor += 1 } while letter || (48...57).contains(current)
            || current == 58 || current == 95 || current == 45
        return String(decoding: bytes[start..<cursor], as: UTF8.self)
    }

    private mutating func attributeValue() -> String? {
        whitespace()
        guard consume(61) else { return nil }  // =
        whitespace()
        let quote = current
        guard quote == 34 || quote == 39 else { return nil }
        cursor += 1
        let start = cursor
        while current != 0, current != quote { cursor += 1 }
        guard consume(quote) else { return nil }
        return String(decoding: bytes[start..<(cursor - 1)], as: UTF8.self)
    }

    mutating func validate(_ label: String) throws -> [String] {
        func error(_ reason: String) -> IconPackError {
            IconPackError("Invalid SVG for \(label). \(reason)")
        }

        var stack: [String] = []
        var paths: [String] = []
        var hasShape = false
        while true {
            whitespace()
            guard cursor < bytes.count else { break }
            guard consume(60) else { throw error("Unexpected text outside SVG tags") }
            let closing = consume(47)
            guard let tag = identifier(), Self.shapes.contains(tag) || Self.containers.contains(tag) else {
                throw error("Unsupported SVG tag")
            }
            if closing {
                whitespace()
                guard consume(62), stack.popLast() == tag else { throw error("Unbalanced </\(tag)>") }
                continue
            }
            let initialPaths = paths.count
            while true {
                whitespace()
                if consume(62) {  // >
                    guard stack.count < 32 else { throw error("Maximum nesting depth exceeded") }
                    stack.append(tag)
                    break
                }
                if consume(47) {  // />
                    guard consume(62) else { throw error("Malformed <\(tag)>") }
                    break
                }
                guard let name = identifier(), let value = attributeValue() else {
                    throw error("Malformed attribute of <\(tag)>")
                }
                let lower = name.lowercased()
                guard !lower.hasPrefix("on") else { throw error("Event attribute \(name)") }
                if lower == "href" || lower == "xlink:href" {
                    guard value.drop(while: \.isWhitespace).first == "#" else {
                        throw error("External reference in \(name)")
                    }
                }
                if tag == "path", name == "d" {
                    var sink = IconPathValidator()
                    guard parseSvgPath(value, into: &sink), !sink.isEmpty else { throw error("Invalid SVG path") }
                    paths.append(value)
                }
            }
            guard tag != "path" || initialPaths != paths.count else { throw error("Missing path data") }
            if Self.shapes.contains(tag) { hasShape = true }
        }
        guard stack.isEmpty && hasShape else { throw error("Unclosed or empty SVG fragment") }
        return paths
    }
}

/// Reuse the public SVG 2 grammar, avoiding temporary curve buffers and tessellation.
private struct IconPathValidator: SvgPathSink {
    var isEmpty = true
    mutating func moveTo(_ p: Vec2) { isEmpty = false }
    func lineTo(_ p: Vec2) {}
    func quadTo(_ c: Vec2, _ p: Vec2) {}
    func curveTo(_ c1: Vec2, _ c2: Vec2, _ p: Vec2) {}
    func arcTo(from: Vec2, rx: Float, ry: Float, angle: Float, large: Bool, sweep: Bool, to: Vec2) {}
    func close() {}
}
