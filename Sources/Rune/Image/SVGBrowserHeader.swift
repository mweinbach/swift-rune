import Foundation

/// Resolve only the root viewport before asking a browser to allocate a bitmap.
/// This scan is bounded independently of the full SVG resource-graph preflight.
/// It never expands XML entities, loads references, or approves a document for display.
internal struct SVGBrowserHeader {
    let source: Data
    let intrinsic: SIMD2<Float>
    private let root: Root

    private struct Attribute {
        let value: String
        let span: Range<Int>
    }

    private struct Root {
        var width: Attribute?
        var height: Attribute?
        var box: SIMD2<Float>?
        var namespace = false
        var prefixed = false
        var end = 0
        var absolute = false
    }

    private enum Length {
        case absolute(Float), percent(Float), relative

        func resolve(_ reference: Float) -> Float? {
            switch self {
            case .absolute(let n): n
            case .percent(let n): n * reference
            case .relative: nil
            }
        }

        init(_ attribute: Attribute?) throws {
            guard let attribute else { self = .relative; return }
            let raw = attribute.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.lowercased() == "auto" { self = .relative; return }
            var end = raw.endIndex
            while end > raw.startIndex {
                let prev = raw.index(before: end)
                let char = raw[prev]
                if !char.isASCII || (!char.isLetter && char != "%") { break }
                end = prev
            }
            let value = try number(raw[..<end])
            guard value > 0 else { throw invalid }
            let multiplier: Float
            switch raw[end...].lowercased() {
            case "%": self = .percent(value / 100); return
            case "", "px": multiplier = 1
            case "pt": multiplier = 96 / 72
            case "pc": multiplier = 16
            case "in": multiplier = 96
            case "cm": multiplier = 96 / 2.54
            case "mm": multiplier = 96 / 25.4
            case "q": multiplier = 96 / 101.6
            case "em", "ex", "ch", "rem", "vw", "vh", "vmin", "vmax": self = .relative; return
            default: throw invalid
            }
            let result = multiplier * value
            guard result.isFinite, result > 0 else { throw invalid }
            self = .absolute(result)
        }
    }

    private static var invalid: ImageLoadError { ImageLoadError("malformed SVG header") }

    private static func number(_ text: Substring) throws -> Float {
        guard text.utf8.allSatisfy({ (48...57).contains($0) || [43, 45, 46, 69, 101].contains($0) }),
              let result = Float(text), result.isFinite else { throw invalid }
        return result
    }

    private static func viewBox(_ text: String) throws -> SIMD2<Float> {
        var rest = text[...]
        var values = SIMD4<Float>.zero
        func space(_ char: Character) -> Bool { char.isASCII && char.isWhitespace }
        for slot in 0..<4 {
            rest = rest.drop(while: space)
            if slot > 0 && rest.first == "," { rest = rest.dropFirst().drop(while: space) }
            let raw = rest.prefix { $0 != "," && !space($0) }
            values[slot] = try number(raw)
            rest = rest[raw.endIndex...]
        }
        guard rest.allSatisfy(space), values.z > 0, values.w > 0 else { throw invalid }
        return SIMD2(values.z, values.w)
    }

    init(_ encoded: Data) throws {
        try self.init(encoded, sanitized: false)
    }

    private init(_ encoded: Data, sanitized: Bool) throws {
        let limit = ImageSVGSecurity.maxSVGBytes
        guard encoded.count <= limit else { throw ImageLoadError("SVG is too large") }
        source = encoded.starts(with: [31, 139]) ? try ImageGzip.decompress(encoded, maxBytes: limit) : encoded
        guard String(data: source, encoding: .utf8) != nil else { throw ImageLoadError("SVG is not UTF-8") }
        // Rewriting a validated root can add viewBox and both namespace attributes.
        let allowance = sanitized ? 3 : 0
        var scanner = Scanner(bytes: Array(source.prefix(64 * 1024 + allowance * 128)), maxAttributes: 128 + allowance)
        var root = try scanner.parse()
        let width = try Length(root.width)
        let height = try Length(root.height)
        let w = width.resolve(root.box?.x ?? 300)
        let h = height.resolve(root.box?.y ?? 150)
        switch (w, h) {
        case let (w?, h?): intrinsic = SIMD2(w, h)
        case let (w?, nil): intrinsic = SIMD2(w, root.box.map { w * ($0.y / $0.x) } ?? 150)
        case let (nil, h?): intrinsic = SIMD2(root.box.map { h * ($0.x / $0.y) } ?? 300, h)
        case (nil, nil): intrinsic = root.box ?? SIMD2(300, 150)
        }
        guard intrinsic.x > 0, intrinsic.y > 0, intrinsic.x.isFinite, intrinsic.y.isFinite else { throw Self.invalid }
        if case .absolute = width, case .absolute = height { root.absolute = true }
        self.root = root
    }

    func target(_ px: UInt32, limits: ImageLimits = .new()) throws -> SIMD2<UInt32> {
        let plan = try ImageCache.svgRasterPlan(intrinsic, targetMaxSide: px, limits: limits)
        return SIMD2(UInt32(plan.width), UInt32(plan.height))
    }

    /// Leave the body and all unrelated attributes byte-for-byte intact. Reuse
    /// the input backing for exact-size SVGs that already declare a namespace.
    func sized(to target: SIMD2<UInt32>) -> Data {
        let exact = root.absolute && abs(intrinsic.x - Float(target.x)) < 1e-3
            && abs(intrinsic.y - Float(target.y)) < 1e-3
        return rewrite(exact ? nil : target)
    }

    private func rewrite(_ target: SIMD2<UInt32>?) -> Data {
        if target == nil && root.namespace { return source }
        var extra = ""
        if !root.namespace {
            let name = root.prefixed ? "xmlns:svg" : "xmlns"
            extra += " \(name)=\"\(SVGDocument.namespace)\""
        }
        var edits: [(Range<Int>, String)] = []
        if let target {
            func attribute(_ input: Attribute?, _ value: String) {
                if let input { edits.append((input.span, value)) }
                else { extra += " " + value }
            }
            attribute(root.width, "width=\"\(target.x)\"")
            attribute(root.height, "height=\"\(target.y)\"")
            if root.box == nil {
                func dim(_ v: Float) -> String {
                    if let integer = Int(exactly: v) { return String(integer) }
                    return String(v)
                }
                extra += " viewBox=\"0 0 \(dim(intrinsic.x)) \(dim(intrinsic.y))\""
            }
        }
        var out = Data()
        out.reserveCapacity(source.count + extra.utf8.count + 32)
        var cursor = source.startIndex
        for (span, value) in edits.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            out.append(source[cursor..<(source.startIndex + span.lowerBound)])
            out.append(contentsOf: value.utf8)
            cursor = source.startIndex + span.upperBound
        }
        let end = source.startIndex + root.end
        out.append(source[cursor..<end])
        out.append(contentsOf: extra.utf8)
        out.append(source[end...])
        return out
    }

    private struct Scanner {
        let bytes: [UInt8]
        let maxAttributes: Int
        var position = 0

        var current: UInt8? { position < bytes.count ? bytes[position] : nil }

        mutating func eat(_ literal: String) -> Bool {
            guard bytes[position...].starts(with: literal.utf8) else { return false }
            position += literal.utf8.count
            return true
        }

        mutating func skip(until end: String) throws {
            while current != nil {
                if eat(end) { return }
                position += 1
            }
            throw invalid
        }

        mutating func spaces() {
            while let c = current, c == 32 || (9...13).contains(c) { position += 1 }
        }

        @discardableResult
        mutating func quoted() throws -> String {
            guard let quote = current, quote == 39 || quote == 34 else { throw invalid }
            position += 1
            let start = position
            while let c = current, c != quote { position += 1 }
            guard current == quote else { throw invalid }
            position += 1
            return String(decoding: bytes[start..<(position - 1)], as: UTF8.self)
        }

        mutating func declaration(subsetAllowed: Bool) throws {
            while let byte = current {
                switch byte {
                case 34, 39: try quoted()
                case 62: position += 1; return
                case 60: throw invalid
                case 91 where subsetAllowed:
                    position += 1
                    while let next = current {
                        switch next {
                        case 93:
                            position += 1
                            spaces()
                            guard eat(">") else { throw invalid }
                            return
                        case 60:
                            if eat("<!--") { try skip(until: "-->") }
                            else if eat("<?") { try skip(until: "?>") }
                            else if eat("<!") { try declaration(subsetAllowed: false) }
                            else { throw invalid }
                        case 34, 39: try quoted()
                        default: position += 1
                        }
                    }
                default: position += 1
                }
            }
            throw invalid
        }

        mutating func parse() throws -> Root {
            _ = eat("\u{feff}")
            var doctype = false
            while true {
                spaces()
                if eat("<!--") { try skip(until: "-->") }
                else if eat("<?") { try skip(until: "?>") }
                else if !doctype && eat("<!DOCTYPE") {
                    let start = position
                    spaces()
                    guard position > start, let c = current,
                          ![62, 91, 93, 60, 34, 39].contains(c) else { throw invalid }
                    try declaration(subsetAllowed: true)
                    doctype = true
                } else { break }
            }
            var root = Root()
            guard eat("<svg") else { throw invalid }
            root.prefixed = eat(":svg")
            var count = 0
            while true {
                let end = position
                spaces()
                root.end = position
                if eat(">") || eat("/>") { return root }
                guard position > end, count < maxAttributes else { throw invalid }
                count += 1
                let start = position
                while let c = current, ![32, 47, 61, 62].contains(c), !(9...13).contains(c) { position += 1 }
                guard position > start else { throw invalid }
                let name = String(decoding: bytes[start..<position], as: UTF8.self)
                spaces()
                guard eat("=") else { throw invalid }
                spaces()
                let value = try quoted()
                let attribute = Attribute(value: value, span: start..<position)
                switch name {
                case "width" where root.width == nil: root.width = attribute
                case "height" where root.height == nil: root.height = attribute
                case "viewBox" where root.box == nil: root.box = try viewBox(value)
                case "width", "height", "viewBox": throw invalid
                case "xmlns" where !root.prefixed, "xmlns:svg" where root.prefixed: root.namespace = true
                default: break
                }
            }
        }
    }
}

extension SVGBrowserHeader {
    /// Swift also supports content-sized SVGs without a viewBox. Let the full
    /// renderer resolve those sizes, then set the sanitized document's root
    /// explicitly so the browser paints vectors directly at the chosen size.
    static func prepare(
        _ encoded: Data, px: UInt32, limits: ImageLimits
    ) throws -> (intrinsic: SIMD2<Float>, target: SIMD2<UInt32>, markup: Data) {
        let input = try Self(encoded)
        // The namespace-aware XML scanner accepts a prefixed root after binding.
        let source = input.root.prefixed ? input.rewrite(nil) : input.source
        let layout = try ImageCache.svgLayout(source, targetMaxSide: px, limits: limits)
        try SVGImageRenderer.preflight(
            layout.root.document, width: layout.width, height: layout.height,
            transform: layout.transform, limits: limits
        )
        let dimensions = SIMD2(UInt32(layout.width), UInt32(layout.height))
        let markup = Data(layout.root.browserMarkup.utf8)
        let header = markup == input.source ? input : try Self(markup, sanitized: true)
        return (layout.root.intrinsic, dimensions, header.sized(to: dimensions))
    }
}
