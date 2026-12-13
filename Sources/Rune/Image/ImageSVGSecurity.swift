import Foundation
#if os(Android)
import Android
#endif

// MARK: - CSS Color 4 `color(display-p3 ...)` Preprocessor (`crates/rune-image/src/svg/color.rs`)

/// Rewrites CSS Color 4 `color(display-p3 r g b [/ a])` expressions in SVG text into sRGB
/// `rgb(r,g,b)` / `rgba(r,g,b,a)` before XML parsing (`crates/rune-image/src/svg/color.rs`).
public enum ImageSVGColor: Sendable {
    private static let needle: [UInt8] = Array("display-p3".utf8)
    private static let prefix: [UInt8] = Array("color(".utf8)

    /// Rewrites every valid CSS Color 4 `color(display-p3 ...)` call in `text` to `rgb(...)` / `rgba(...)`.
    /// Fast path returns `text` unmodified when `display-p3` is absent.
    public static func rewriteDisplayP3(_ text: String) -> String {
        let bytes = Array(text.utf8)
        guard findAsciiICase(bytes, from: 0, needle: needle) != nil else {
            return text
        }

        var out: [UInt8]?
        var copied = 0
        var i = 0

        while i + prefix.count <= bytes.count {
            guard let start = findAsciiICase(bytes, from: i, needle: prefix) else {
                break
            }
            if start > 0 && isIdentByte(bytes[start - 1]) {
                i = start + prefix.count
                continue
            }
            if let (end, r, g, b, alpha) = parseDisplayP3Call(bytes, start: start + prefix.count) {
                if out == nil {
                    var buf: [UInt8] = []
                    buf.reserveCapacity(bytes.count)
                    out = buf
                }
                out!.append(contentsOf: bytes[copied..<start])
                let (sr, sg, sb) = displayP3ToSRGB(r: r, g: g, b: b)
                out!.append(contentsOf: formatSRGBCSS(r: sr, g: sg, b: sb, alpha: alpha).utf8)
                copied = end
                i = end
            } else {
                i = start + prefix.count
            }
        }

        guard var result = out else { return text }
        result.append(contentsOf: bytes[copied..<bytes.count])
        return String(decoding: result, as: UTF8.self)
    }

    /// Converts gamma-encoded Display-P3 channels to 8-bit sRGB using the W3C CSS Color 4 transfer
    /// functions and linear Display-P3 -> linear sRGB matrix in difference form (zero gray-axis drift).
    public static func displayP3ToSRGB(r: Double, g: Double, b: Double) -> (UInt8, UInt8, UInt8) {
        let pr = srgbToLinear(r)
        let pg = srgbToLinear(g)
        let pb = srgbToLinear(b)

        let sr = pr + 0.2249401762805596 * (pr - pg)
        let sg = pg + 0.0420569547096881 * (pg - pr)
        let sb = pb + 0.0196375545903344 * (pb - pr) + 0.0786360455506318 * (pb - pg)

        return (encodeSRGBU8(sr), encodeSRGBU8(sg), encodeSRGBU8(sb))
    }

    private static func srgbToLinear(_ c: Double) -> Double {
        let sign = c < 0.0 ? -1.0 : 1.0
        let absVal = abs(c)
        let lin = absVal <= 0.04045 ? (absVal / 12.92) : pow((absVal + 0.055) / 1.055, 2.4)
        return sign * lin
    }

    private static func encodeSRGBU8(_ lin: Double) -> UInt8 {
        let c = min(max(lin, 0.0), 1.0)
        let gamma = c <= 0.0031308 ? (12.92 * c) : (1.055 * pow(c, 1.0 / 2.4) - 0.055)
        return UInt8((min(max(gamma, 0.0), 1.0) * 255.0).rounded())
    }

    private static func formatSRGBCSS(r: UInt8, g: UInt8, b: UInt8, alpha: Double?) -> String {
        if let rawAlpha = alpha {
            let a = min(max(rawAlpha, 0.0), 1.0)
            if UInt8((a * 255.0).rounded()) < 255 {
                var s = String(format: "%.4f", a)
                while s.last == "0" { s.removeLast() }
                if s.last == "." { s.removeLast() }
                return "rgba(\(r),\(g),\(b),\(s))"
            }
        }
        return "rgb(\(r),\(g),\(b))"
    }

    private static func parseDisplayP3Call(_ bytes: [UInt8], start: Int) -> (Int, Double, Double, Double, Double?)? {
        var pos = skipWS(bytes, start)
        guard pos + needle.count <= bytes.count, equalsAsciiICase(bytes, at: pos, needle: needle) else {
            return nil
        }
        pos += needle.count
        let afterSpace = skipWS(bytes, pos)
        guard afterSpace > pos else { return nil }
        pos = afterSpace

        guard let (r, next1) = parseComponent(bytes, pos: pos) else { return nil }
        pos = skipWS(bytes, next1)
        guard pos > next1 else { return nil }
        guard let (g, next2) = parseComponent(bytes, pos: pos) else { return nil }
        pos = skipWS(bytes, next2)
        guard pos > next2 else { return nil }
        guard let (b, next3) = parseComponent(bytes, pos: pos) else { return nil }
        pos = skipWS(bytes, next3)

        var alpha: Double?
        if pos < bytes.count && bytes[pos] == UInt8(ascii: "/") {
            pos = skipWS(bytes, pos + 1)
            guard let (a, nextA) = parseComponent(bytes, pos: pos) else { return nil }
            pos = skipWS(bytes, nextA)
            alpha = min(max(a, 0.0), 1.0)
        }
        guard pos < bytes.count && bytes[pos] == UInt8(ascii: ")") else { return nil }
        return (pos + 1, r, g, b, alpha)
    }

    private static func parseComponent(_ bytes: [UInt8], pos: Int) -> (Double, Int)? {
        let noneBytes: [UInt8] = [0x6e, 0x6f, 0x6e, 0x65] // "none"
        if pos + 4 <= bytes.count && equalsAsciiICase(bytes, at: pos, needle: noneBytes) {
            let end = pos + 4
            if isComponentTerminator(end < bytes.count ? bytes[end] : nil) {
                return (0.0, end)
            }
            return nil
        }
        guard var (val, end) = parseCSSNumber(bytes, start: pos) else { return nil }
        if end < bytes.count && bytes[end] == UInt8(ascii: "%") {
            val /= 100.0
            end += 1
        }
        guard isComponentTerminator(end < bytes.count ? bytes[end] : nil) else { return nil }
        return (val, end)
    }

    private static func parseCSSNumber(_ bytes: [UInt8], start: Int) -> (Double, Int)? {
        var i = start
        if i < bytes.count && (bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-")) {
            i += 1
        }
        let intStart = i
        while i < bytes.count && bytes[i] >= 0x30 && bytes[i] <= 0x39 { i += 1 }
        let hasInt = i > intStart
        var hasFrac = false
        if i < bytes.count && bytes[i] == UInt8(ascii: ".") {
            let fracStart = i + 1
            var j = fracStart
            while j < bytes.count && bytes[j] >= 0x30 && bytes[j] <= 0x39 { j += 1 }
            if j > fracStart {
                hasFrac = true
                i = j
            }
        }
        guard hasInt || hasFrac else { return nil }
        if i < bytes.count && (bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E")) {
            var j = i + 1
            if j < bytes.count && (bytes[j] == UInt8(ascii: "+") || bytes[j] == UInt8(ascii: "-")) {
                j += 1
            }
            let expStart = j
            while j < bytes.count && bytes[j] >= 0x30 && bytes[j] <= 0x39 { j += 1 }
            if j > expStart { i = j }
        }
        let s = String(decoding: bytes[start..<i], as: UTF8.self)
        guard let val = Double(s), val.isFinite else { return nil }
        return (val, i)
    }

    private static func skipWS(_ bytes: [UInt8], _ start: Int) -> Int {
        var i = start
        while i < bytes.count && isAsciiWhitespace(bytes[i]) { i += 1 }
        return i
    }

    private static func isAsciiWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0a || b == 0x0c || b == 0x0d
    }

    private static func isIdentByte(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39)
            || (b >= 0x41 && b <= 0x5a)
            || (b >= 0x61 && b <= 0x7a)
            || b == UInt8(ascii: "_") || b == UInt8(ascii: "-")
    }

    private static func isComponentTerminator(_ b: UInt8?) -> Bool {
        guard let b else { return false }
        return isAsciiWhitespace(b) || b == UInt8(ascii: "/") || b == UInt8(ascii: ")")
    }

    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5a) ? (b + 32) : b
    }

    private static func equalsAsciiICase(_ bytes: [UInt8], at pos: Int, needle: [UInt8]) -> Bool {
        guard pos + needle.count <= bytes.count else { return false }
        for k in 0..<needle.count {
            if asciiLower(bytes[pos + k]) != needle[k] { return false }
        }
        return true
    }

    private static func findAsciiICase(_ bytes: [UInt8], from start: Int, needle: [UInt8]) -> Int? {
        guard needle.count > 0 && start + needle.count <= bytes.count else { return nil }
        let last = bytes.count - needle.count
        var i = start
        while i <= last {
            if equalsAsciiICase(bytes, at: i, needle: needle) { return i }
            i += 1
        }
        return nil
    }
}

// MARK: - Sandboxed SVG Depth, Entity & Nested Data-URL Validation (`crates/rune-image/src/svg.rs`)

/// SVG security bounds matching `crates/rune-image/src/svg.rs`.
public enum ImageSVGSecurity: Sendable {
    /// Maximum raw or decompressed SVG byte length: 32 MiB.
    public static let maxSVGBytes: Int = 32 << 20
    /// Maximum raw or decompressed byte length for an embedded `data:image/svg+xml` `<image>`: 256 KiB.
    public static let maxSubSVGBytes: Int = 256 << 10
    /// Maximum recursion depth for embedded `data:image/svg+xml` `<image>` elements (root is 0).
    public static let maxSubSVGDepth: Int = 2
    /// Maximum embedded `data:image/svg+xml` `<image>` trees resolved within one root SVG.
    public static let maxSubSVGCount: Int = 32
    /// Maximum nested XML container elements inside an SVG's root element (512, matching Blink).
    public static let maxSVGDepth: Int = 512
    /// Tighter XML container depth bound for embedded `data:image/svg+xml` trees.
    public static let maxSubSVGXMLDepth: Int = 128
    /// Maximum renderable or expanded SVG nodes accepted before rasterization.
    public static let maxSVGNodes: Int = 100_000
    /// Maximum output raster side for `svg_rgba` and `svg_rgba_cover`.
    public static let maxSVGSide: UInt32 = 4096

    /// Validates and computes an SVG layer's padded integer bounding box (`svg.rs::layer_int_rect`, `5a228fe80`).
    /// Returns `nil` when any coordinate is non-finite or the padded bounds overflow `Int32` / `UInt32`.
    public static func checkedLayerBounds(
        x: Float,
        y: Float,
        width: Float,
        height: Float,
        pad: Int32
    ) -> (x: Int32, y: Int32, width: UInt32, height: UInt32)? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else {
            return nil
        }
        let (growSigned, growOF) = pad.multipliedReportingOverflow(by: 2)
        guard !growOF, let grow = UInt32(exactly: growSigned) else { return nil }
        let fx = Double(floor(x))
        let fy = Double(floor(y))
        let cw = Double(ceil(width))
        let ch = Double(ceil(height))
        guard fx >= Double(Int32.min), fx <= Double(Int32.max),
              fy >= Double(Int32.min), fy <= Double(Int32.max),
              cw >= 0, cw <= Double(UInt32.max),
              ch >= 0, ch <= Double(UInt32.max) else {
            return nil
        }
        let (ix, xOF) = Int32(fx).subtractingReportingOverflow(pad)
        let (iy, yOF) = Int32(fy).subtractingReportingOverflow(pad)
        let (iw, wOF) = max(UInt32(1), UInt32(cw)).addingReportingOverflow(grow)
        let (ih, hOF) = max(UInt32(1), UInt32(ch)).addingReportingOverflow(grow)
        guard !xOF, !yOF, !wOF, !hOF else { return nil }
        // Confirm right/bottom edges also fit in Int32 (matching `tiny_skia::IntRect::from_xywh`).
        guard Int64(ix) + Int64(iw) <= Int64(Int32.max),
              Int64(iy) + Int64(ih) <= Int64(Int32.max) else {
            return nil
        }
        return (ix, iy, iw, ih)
    }

    /// Iterative byte scan for open XML element depth and expanded entity bytes, run before
    /// parsing so deeply nested or amplified DTD entities (including `%` parameter entities and
    /// quoted start-tag attribute references) cannot overflow the stack or heap
    /// (`crates/rune-image/src/svg.rs` `svg_exceeds_depth`).
    public static func svgExceedsDepth(
        _ text: String,
        maxNested: Int = maxSVGDepth,
        maxBytes: Int = maxSVGBytes
    ) -> Bool {
        let limit = maxNested + 1
        var entities: [[UInt8]: [UInt8]] = [:]
        var frames: [([UInt8], Int)] = [(Array(text.utf8), 0)]
        var depth = 0
        var entityRefs = 0
        var expandedBytes = 0

        while let (b, startIndex) = frames.popLast() {
            var i = startIndex
            if frames.isEmpty {
                entityRefs = 0
            }
            while i < b.count {
                var found: Int?
                let checkEntity = !entities.isEmpty
                var scan = i
                while scan < b.count {
                    let c = b[scan]
                    if c == UInt8(ascii: "<") || (checkEntity && c == UInt8(ascii: "&")) {
                        found = scan
                        break
                    }
                    scan += 1
                }
                guard let pos = found else { break }
                i = pos

                if b[i] == UInt8(ascii: "&") {
                    if let (name, after) = parseEntityRef(b, start: i) {
                        if let val = entities[name] {
                            i = after
                            if frames.count >= 10 || entityRefs >= 255 { return true }
                            let (sum, ov) = expandedBytes.addingReportingOverflow(val.count)
                            expandedBytes = ov ? Int.max : sum
                            if expandedBytes > maxBytes { return true }
                            entityRefs += 1
                            frames.append((b, i))
                            frames.append((val, 0))
                            break
                        }
                    } else if isLongEntityRef(b, start: i) {
                        return true
                    }
                    i += 1
                    continue
                }

                if startsWith(b, at: i, pattern: [0x3c, 0x21, 0x2d, 0x2d]) { // "<!--"
                    i += 4
                    guard let end = findBytes(b, from: i, pattern: [0x2d, 0x2d, 0x3e]) else { return false }
                    i = end + 3
                } else if startsWith(b, at: i, pattern: Array("<![CDATA[".utf8)) {
                    i += 9
                    guard let end = findBytes(b, from: i, pattern: Array("]]>".utf8)) else { return false }
                    i = end + 3
                } else if startsWith(b, at: i, pattern: [0x3c, 0x3f]) { // "<?"
                    i += 2
                    guard let end = findBytes(b, from: i, pattern: [0x3f, 0x3e]) else { return false }
                    i = end + 2
                } else if startsWith(b, at: i, pattern: Array("<!DOCTYPE".utf8)) && frames.isEmpty {
                    i = scanDoctype(b, start: i + 9, entities: &entities)
                } else if startsWith(b, at: i, pattern: [0x3c, 0x21]) { // "<!"
                    i = skipDecl(b, start: i + 2)
                } else if startsWith(b, at: i, pattern: [0x3c, 0x2f]) { // "</"
                    i += 2
                    depth = max(0, depth - 1)
                    var quote: UInt8 = 0
                    while i < b.count {
                        let c = b[i]
                        i += 1
                        if quote != 0 {
                            if c == quote { quote = 0 }
                        } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                            quote = c
                        } else if c == UInt8(ascii: ">") {
                            break
                        }
                    }
                } else {
                    i += 1
                    var quote: UInt8 = 0
                    var lastNonWS: UInt8 = 0
                    var closed = false
                    while i < b.count {
                        let c = b[i]
                        i += 1
                        if quote != 0 {
                            if c == quote {
                                quote = 0
                            } else if c == UInt8(ascii: "&") && !entities.isEmpty {
                                guard let next = expandAttrEntity(
                                    b,
                                    amp: i - 1,
                                    entities: entities,
                                    baseDepth: frames.count,
                                    entityRefs: &entityRefs,
                                    expandedBytes: &expandedBytes,
                                    maxBytes: maxBytes
                                ) else {
                                    return true
                                }
                                i = next
                            }
                        } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                            quote = c
                            lastNonWS = c
                        } else if c == UInt8(ascii: ">") {
                            closed = true
                            break
                        } else if !isAsciiWS(c) {
                            lastNonWS = c
                        }
                    }
                    if !closed { return false }
                    if lastNonWS != UInt8(ascii: "/") {
                        depth += 1
                        if depth > limit { return true }
                    }
                }
            }
        }
        return false
    }

    /// Preflight the complete XML and resource graph before exposing a
    /// document to either the native rasterizer or the browser.
    public static func prepareSVGText(
        _ bytes: Data, maxBytes: Int = maxSVGBytes, subDepth: Int = 0, subCount: inout Int
    ) throws -> String {
        try prepareDocument(bytes, maxBytes: maxBytes, subDepth: subDepth, subCount: &subCount).markup
    }

    internal static func prepareDocument(
        _ bytes: Data, maxBytes: Int = maxSVGBytes, subDepth: Int = 0, subCount: inout Int
    ) throws -> SVGDocument {
        guard bytes.count <= maxBytes else { throw ImageLoadError("SVG is too large") }
        let raw = bytes.starts(with: [0x1f, 0x8b]) ? try ImageGzip.decompress(bytes, maxBytes: maxBytes) : bytes
        guard let text = String(data: raw, encoding: .utf8) else { throw ImageLoadError("SVG is not UTF-8") }
        let depth = subDepth == 0 ? maxSVGDepth : maxSubSVGXMLDepth
        if svgExceedsDepth(text, maxNested: depth, maxBytes: maxBytes) {
            throw ImageLoadError("SVG exceeds maximum nesting depth of \(depth)")
        }
        let expanded = try expandDeclarations(text, maxBytes: maxBytes)
        let normalized = ImageSVGColor.rewriteDisplayP3(expanded)
        do {
            let document = try SVGDocument(
                normalized, maxDepth: depth, maxBytes: maxBytes, subDepth: subDepth, subCount: &subCount
            )
            try document.checkBudget(maxDepth: depth, maxBytes: maxBytes)
            return document
        } catch let error as SVGDiagnostic {
            throw ImageLoadError(error.message)
        }
    }

    /// Validates all image and filter image references with the same XML,
    /// expansion and nested document limits as rasterization.
    public static func validateDataURLs(in text: String, subDepth: Int, subCount: inout Int) throws {
        _ = try prepareDocument(
            Data(text.utf8), maxBytes: subDepth == 0 ? maxSVGBytes : maxSubSVGBytes,
            subDepth: subDepth, subCount: &subCount
        )
    }

    /// Strip a leading DTD and expand only literal, local definitions. The
    /// depth scanner has already checked nested expansion and attribute costs.
    private static func expandDeclarations(_ text: String, maxBytes: Int) throws -> String {
        guard text.contains("<!DOCTYPE") else { return text }
        let input = Array(text.utf8)
        var start = 0
        var entities: [[UInt8]: [UInt8]] = [:]
        while start < input.count {
            if isAsciiWS(input[start]) { start += 1; continue }
            if start == 0, input.starts(with: [0xef, 0xbb, 0xbf]) { start += 3; continue }
            if startsWith(input, at: start, pattern: [60, 63]),
               let end = findBytes(input, from: start + 2, pattern: [63, 62]) {
                start = end + 2
                continue
            }
            if startsWith(input, at: start, pattern: [60, 33, 45, 45]),
               let end = findBytes(input, from: start + 4, pattern: [45, 45, 62]) {
                start = end + 3
                continue
            }
            guard startsWith(input, at: start, pattern: Array("<!DOCTYPE".utf8)) else { return text }
            start = scanDoctype(input, start: start + 9, entities: &entities)
            break
        }
        guard !entities.isEmpty else { return String(decoding: input.dropFirst(start), as: UTF8.self) }
        var frames: [([UInt8], Int)] = [(input, start)]
        var out: [UInt8] = []
        var available = maxBytes
        let builtin = Set(["amp", "lt", "gt", "quot", "apos"].map { Array($0.utf8) })
        while let (source, offset) = frames.popLast() {
            var index = offset
            while index < source.count {
                if source[index] == 38, let (name, next) = parseEntityRef(source, start: index),
                   !builtin.contains(name), let value = entities[name] {
                    guard frames.count < 10, value.count <= available else {
                        throw ImageLoadError("SVG entity expansion exceeds maximum byte budget")
                    }
                    available -= value.count
                    frames.append((source, next))
                    frames.append((value, 0))
                    break
                }
                out.append(source[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func isAsciiWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0a || b == 0x0c || b == 0x0d
    }

    private static func startsWith(_ b: [UInt8], at i: Int, pattern: [UInt8]) -> Bool {
        guard i + pattern.count <= b.count else { return false }
        for k in 0..<pattern.count where b[i + k] != pattern[k] { return false }
        return true
    }

    private static func findBytes(_ b: [UInt8], from start: Int, pattern: [UInt8]) -> Int? {
        guard !pattern.isEmpty && start + pattern.count <= b.count else { return nil }
        let last = b.count - pattern.count
        var i = start
        while i <= last {
            if startsWith(b, at: i, pattern: pattern) { return i }
            i += 1
        }
        return nil
    }

    private static func isEntityDelim(_ c: UInt8) -> Bool {
        c == UInt8(ascii: ";")
            || c == UInt8(ascii: "<")
            || c == UInt8(ascii: ">")
            || c == UInt8(ascii: "&")
            || c == UInt8(ascii: "\"")
            || c == UInt8(ascii: "'")
            || isAsciiWS(c)
    }

    /// A non-numeric `&` whose name runs past 256 bytes without a delimiter could expand uncounted
    /// inside an XML parser, so the pre-scan refuses it (`svg.rs::is_long_entity_ref`).
    private static func isLongEntityRef(_ b: [UInt8], start: Int) -> Bool {
        let restStart = start + 1
        guard restStart < b.count, b[restStart] != UInt8(ascii: "#") else { return false }
        let boundEnd = min(b.count, restStart + 256)
        for k in restStart..<boundEnd {
            if isEntityDelim(b[k]) { return false }
        }
        return true
    }

    private static func parseEntityRef(_ b: [UInt8], start: Int) -> ([UInt8], Int)? {
        let restStart = start + 1
        guard restStart < b.count else { return nil }
        let cap = min(b.count, restStart + 256)
        var semi: Int?
        var j = restStart
        while j < cap {
            if b[j] == UInt8(ascii: ";") { semi = j; break }
            j += 1
        }
        guard let s = semi, s > restStart, b[restStart] != UInt8(ascii: "#") else { return nil }
        for k in restStart..<s {
            if isEntityDelim(b[k]) { return nil }
        }
        return (Array(b[restStart..<s]), s + 1)
    }

    private static func expandAttrEntity(
        _ b: [UInt8],
        amp: Int,
        entities: [[UInt8]: [UInt8]],
        baseDepth: Int,
        entityRefs: inout Int,
        expandedBytes: inout Int,
        maxBytes: Int
    ) -> Int? {
        guard let (name, after) = parseEntityRef(b, start: amp) else {
            return isLongEntityRef(b, start: amp) ? nil : (amp + 1)
        }
        guard let rootVal = entities[name] else { return after }
        if baseDepth >= 10 || (baseDepth > 0 && entityRefs >= 255) { return nil }
        let (sum0, ov0) = expandedBytes.addingReportingOverflow(rootVal.count)
        expandedBytes = ov0 ? Int.max : sum0
        if expandedBytes > maxBytes { return nil }
        var refs: Int
        if baseDepth == 0 {
            refs = 0
        } else {
            entityRefs += 1
            refs = entityRefs
        }
        var stack: [([UInt8], Int)] = [(rootVal, 0)]
        while let (eb, startIdx) = stack.popLast() {
            var ei = startIdx
            while ei < eb.count {
                var found: Int?
                var scan = ei
                while scan < eb.count {
                    if eb[scan] == UInt8(ascii: "&") { found = scan; break }
                    scan += 1
                }
                guard let pos = found else { break }
                ei = pos
                guard let (ename, eafter) = parseEntityRef(eb, start: ei) else {
                    if isLongEntityRef(eb, start: ei) { return nil }
                    ei += 1
                    continue
                }
                if let eval = entities[ename] {
                    if baseDepth + 1 + stack.count >= 10 || refs >= 255 { return nil }
                    refs += 1
                    let (sum1, ov1) = expandedBytes.addingReportingOverflow(eval.count)
                    expandedBytes = ov1 ? Int.max : sum1
                    if expandedBytes > maxBytes { return nil }
                    stack.append((eb, eafter))
                    stack.append((eval, 0))
                    break
                }
                ei = eafter
            }
        }
        if baseDepth > 0 { entityRefs = refs }
        return after
    }

    private static func skipDecl(_ b: [UInt8], start: Int) -> Int {
        var i = start
        var decl = 1
        var quote: UInt8 = 0
        while i < b.count && decl > 0 {
            let c = b[i]
            if quote != 0 {
                if c == quote { quote = 0 }
            } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                quote = c
            } else if c == UInt8(ascii: "<") {
                decl += 1
            } else if c == UInt8(ascii: ">") {
                decl -= 1
            }
            i += 1
        }
        return i
    }

    private static func scanDoctype(_ b: [UInt8], start: Int, entities: inout [[UInt8]: [UInt8]]) -> Int {
        var i = start
        var quote: UInt8 = 0
        var inSubset = false
        while i < b.count {
            if !inSubset {
                let c = b[i]
                i += 1
                if quote != 0 {
                    if c == quote { quote = 0 }
                } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                    quote = c
                } else if c == UInt8(ascii: "[") {
                    inSubset = true
                } else if c == UInt8(ascii: ">") {
                    return i
                }
                continue
            }
            while i < b.count && isAsciiWS(b[i]) { i += 1 }
            if i >= b.count { return i }
            if b[i] == UInt8(ascii: "]") {
                i += 1
                while i < b.count && b[i] != UInt8(ascii: ">") { i += 1 }
                return min(i + 1, b.count)
            }
            if startsWith(b, at: i, pattern: [0x3c, 0x21, 0x2d, 0x2d]) {
                i += 4
                guard let end = findBytes(b, from: i, pattern: [0x2d, 0x2d, 0x3e]) else { return b.count }
                i = end + 3
            } else if startsWith(b, at: i, pattern: [0x3c, 0x3f]) {
                i += 2
                guard let end = findBytes(b, from: i, pattern: [0x3f, 0x3e]) else { return b.count }
                i = end + 2
            } else if startsWith(b, at: i, pattern: Array("<!ENTITY".utf8)),
                      i + 8 < b.count && isAsciiWS(b[i + 8]) {
                i = scanEntityDecl(b, start: i + 8, entities: &entities)
            } else if startsWith(b, at: i, pattern: [0x3c, 0x21]) {
                i = skipDecl(b, start: i + 2)
            } else {
                i += 1
            }
        }
        return i
    }

    private static func scanEntityDecl(_ b: [UInt8], start: Int, entities: inout [[UInt8]: [UInt8]]) -> Int {
        var i = start
        while i < b.count && isAsciiWS(b[i]) { i += 1 }
        if i < b.count && b[i] == UInt8(ascii: "%") {
            i += 1
            while i < b.count && isAsciiWS(b[i]) { i += 1 }
        }
        if i >= b.count {
            return skipDecl(b, start: i)
        }
        let nameStart = i
        while i < b.count && !isAsciiWS(b[i]) && b[i] != UInt8(ascii: ">") { i += 1 }
        let name = Array(b[nameStart..<i])
        while i < b.count && isAsciiWS(b[i]) { i += 1 }
        if i < b.count && (b[i] == UInt8(ascii: "\"") || b[i] == UInt8(ascii: "'")) {
            let q = b[i]
            i += 1
            let valStart = i
            while i < b.count && b[i] != q { i += 1 }
            if i < b.count {
                let val = Array(b[valStart..<i])
                if !name.isEmpty && entities[name] == nil {
                    entities[name] = val
                }
                i += 1
            }
        }
        return skipDecl(b, start: i)
    }
}
