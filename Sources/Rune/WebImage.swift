import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

// MARK: - Web URL Validation (`open_url::check_link` / `open_url::check_image_url`)

/// URL & CSS safety checks shared by `El.webImage`, web accessibility links, and HTML export.
public enum WebURLSecurity {
    public static let maxLength: Int = 8192

    /// Validates an image URL for `El.webImage` / `El.webImageFit` (`open_url::check_image_url`).
    /// Accepts `http:`, `https:`, and relative paths; rejects `mailto:`, `javascript:`, `data:`,
    /// `file:`, scheme-relative `//...`, whitespace, control characters, and malformed percent escapes.
    public static func checkImageURL(_ raw: String) -> String? {
        guard let checked = checkHref(raw) else { return nil }
        if checked.hasPrefix("mailto:") { return nil }
        return checked
    }

    /// Validates an outbound or relative link URL (`open_url::check_href`).
    /// Accepts `http:`, `https:`, `mailto:`, and relative paths (excluding scheme-relative `//...`).
    public static func checkHref(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxLength else { return nil }
        for scalar in trimmed.unicodeScalars {
            if scalar.properties.isWhitespace || scalar.value < 0x20 || scalar.value == 0x7F {
                return nil
            }
            switch scalar {
            case "\\", "\"", "<", ">", "`", "^", "{", "|", "}":
                return nil
            default:
                break
            }
        }
        let bytes = Array(trimmed.utf8)
        if hasBadPercent(bytes) { return nil }
        // Relative URL (must not be scheme-relative `//...`, and must have no `:` before `/`, `?`, `#`).
        if !trimmed.hasPrefix("//") {
            let firstDelim = trimmed.firstIndex(where: { $0 == ":" || $0 == "/" || $0 == "?" || $0 == "#" })
            if firstDelim == nil || trimmed[firstDelim!] != ":" {
                return trimmed
            }
        }
        guard let colonIdx = trimmed.firstIndex(of: ":") else { return nil }
        let scheme = trimmed[..<colonIdx].lowercased()
        let rest = String(trimmed[trimmed.index(after: colonIdx)...])
        guard let first = scheme.first, first.isASCII, first.isLetter,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") })
        else {
            return nil
        }
        switch scheme {
        case "http", "https":
            guard rest.hasPrefix("//") else { return nil }
            let after = rest.dropFirst(2)
            let tailStart = after.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? after.endIndex
            let authority = String(after[..<tailStart])
            let tail = after[tailStart...]
            guard !authority.isEmpty, !tail.contains("["), !tail.contains("]"), validAuthority(authority) else {
                return nil
            }
            return "\(scheme):\(rest)"
        case "mailto":
            guard !rest.isEmpty, !rest.hasPrefix("//"), !rest.contains("["), !rest.contains("]") else {
                return nil
            }
            return "\(scheme):\(rest)"
        default:
            return nil
        }
    }

    /// Escapes a CSS font-family name so authored names cannot break out of a quoted CSS string (`#1548`).
    public static func escapeCSSFontFamily(_ family: String) -> String {
        var out = ""
        out.reserveCapacity(family.count + 2)
        out.append("\"")
        for scalar in family.unicodeScalars {
            switch scalar {
            case "\\": out.append("\\\\")
            case "\"": out.append("\\\"")
            case "\n", "\r", "\u{000C}", "\0":
                continue
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
        return out
    }

    private static func hasBadPercent(_ bytes: [UInt8]) -> Bool {
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x25 {
                guard i + 2 < bytes.count else { return true }
                let a = bytes[i + 1]
                let b = bytes[i + 2]
                if !isHex(a) || !isHex(b) || (a == 0x30 && b == 0x30) { return true }
                i += 3
            } else {
                i += 1
            }
        }
        return false
    }

    private static func isHex(_ b: UInt8) -> Bool {
        (0x30...0x39).contains(b) || (0x41...0x46).contains(b) || (0x61...0x66).contains(b)
    }

    private static func validAuthority(_ authority: String) -> Bool {
        guard !authority.contains("@") else { return false }
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return false }
            let host = authority[authority.index(after: authority.startIndex)..<close]
            guard !host.isEmpty else { return false }
            let after = authority[authority.index(after: close)...]
            if after.isEmpty { return true }
            guard after.hasPrefix(":"), !after.dropFirst().isEmpty,
                  after.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return false
            }
            return true
        }
        let parts = authority.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let host = parts[0]
        guard !host.isEmpty, !host.contains("["), !host.contains("]") else { return false }
        if parts.count == 2 {
            let port = parts[1]
            guard !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        }
        return true
    }
}

// MARK: - Display-Only Web Images (`crates/rune/src/web_image.rs`)

/// Helpers & serialization for display-only `El.webImage` / `El.webImageFit` (`rune::web_image`).
public enum WebImage {
    /// Validates `url` for `El.webImage` (`http:`, `https:`, or relative path; rejects `//...` & unsafe schemes).
    public static func checkImageURL(_ raw: String) -> String? {
        WebURLSecurity.checkImageURL(raw)
    }

    /// Maps `(fit, unscaled)` to CSS `object-fit` (`web_image::css_fit`).
    public static func cssFit(fit: SurfaceFit?, unscaled: Bool) -> String {
        if unscaled { return "none" }
        switch fit {
        case nil, .stretch?: return "fill"
        case .fit?: return "contain"
        case .fill?: return "cover"
        }
    }

    /// Maps `surfaceAnchor` to CSS `object-position` (`web_image::css_position`).
    public static func cssPosition(anchor: (Align, Align)) -> String {
        let h: String = switch anchor.0 {
        case .start: "0%"
        case .center: "50%"
        case .end: "100%"
        }
        let v: String = switch anchor.1 {
        case .start: "0%"
        case .center: "50%"
        case .end: "100%"
        }
        return "\(h) \(v)"
    }

    @inline(__always)
    private static func round2(_ v: Float) -> Double {
        (Double(v) * 100.0).rounded() / 100.0
    }

    @inline(__always)
    private static func round4(_ v: Float) -> Double {
        (Double(v) * 10_000.0).rounded() / 10_000.0
    }

    @inline(__always)
    private static func round3(_ v: Float) -> Double {
        (Double(v) * 1000.0).rounded() / 1000.0
    }

    /// Serializes `draws` into the compact JSON format consumed by `rune-web.mjs` / `syncWebImages`.
    public static func toJSON(_ draws: [WebImageDraw]) -> String {
        guard !draws.isEmpty else { return "[]" }
        var items: [[String: Any]] = []
        items.reserveCapacity(draws.count)
        for d in draws {
            var obj: [String: Any] = [
                "id": String(d.id),
                "u": d.url,
                "r": d.rect.map(round2),
            ]
            if d.radii.contains(where: { $0 > 0.05 }) {
                obj["rad"] = d.radii.map(round2)
            }
            if let c = d.clip {
                obj["c"] = c.map(round2)
            }
            if !d.roundedClips.isEmpty {
                obj["rc"] = d.roundedClips.map { rc -> [Double] in
                    [
                        round2(rc.rect.count > 0 ? rc.rect[0] : 0),
                        round2(rc.rect.count > 1 ? rc.rect[1] : 0),
                        round2(rc.rect.count > 2 ? rc.rect[2] : 0),
                        round2(rc.rect.count > 3 ? rc.rect[3] : 0),
                        round2(rc.radii.count > 0 ? rc.radii[0] : 0),
                        round2(rc.radii.count > 1 ? rc.radii[1] : 0),
                        round2(rc.radii.count > 2 ? rc.radii[2] : 0),
                        round2(rc.radii.count > 3 ? rc.radii[3] : 0),
                    ]
                }
            }
            let fit = cssFit(fit: d.fit, unscaled: d.unscaled)
            if fit != "fill" {
                obj["f"] = fit
            }
            let pos = cssPosition(anchor: d.anchor)
            if pos != "50% 50%" {
                obj["p"] = pos
            }
            if d.nearest {
                obj["n"] = true
            }
            if d.opacity < 0.999 {
                obj["o"] = round3(d.opacity)
            }
            if let m = d.transform, m.count == 6 {
                obj["m"] = [
                    round4(m[0]), round4(m[1]), round4(m[2]), round4(m[3]),
                    round2(m[4]), round2(m[5]),
                ]
            }
            items.append(obj)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: items, options: [.withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }
}

/// Change-detecting synchronizer for `Runtime.webImages()` (`platform/web/web_images.rs`).
public struct WebImagesSync: Sendable, Equatable {
    private var last: [WebImageDraw] = []
    private var initialized = false

    public init() {}

    /// Returns encoded JSON bytes only when `draws` changed since the previous sync.
    public mutating func takeJSONData(for draws: [WebImageDraw]) -> Data? {
        if initialized && last == draws {
            return nil
        }
        initialized = true
        last = draws
        return Data(WebImage.toJSON(draws).utf8)
    }

    public mutating func reset() {
        initialized = false
        last.removeAll(keepingCapacity: true)
    }
}

// MARK: - El & Runtime WebImage Extensions

public extension El {
    /// Displays `url` on web using a display-only `<img>` keeping its aspect ratio (`El::web_image_fit`).
    func webImageFit(_ url: String, _ fit: SurfaceFit) -> Self {
        webImage(url, fit: fit)
    }

    /// Validated `webImage` URL if present and allowed by `WebImage.checkImageURL`.
    var validatedWebImageURL: String? {
        guard let raw = _cold?.webImageUrl else { return nil }
        return WebImage.checkImageURL(raw)
    }
}

public extension Runtime {
    /// Visible `El.webImage` / `El.webImageFit` elements from the current frame, in paint order
    /// and CSS pixels (`Runtime::web_images`).
    func webImages() -> [WebImageDraw] {
        guard !flatNodes.isEmpty else { return [] }
        let zoom = max(1e-3, self.zoom())
        let docY = isPageMode ? pageOffset * zoom : 0

        // Helper: 2D affine matrix [a, b, c, d, tx, ty] mapping (x, y) -> (a*x + b*y + tx, c*x + d*y + ty)
        func mul(_ lhs: [Float], _ rhs: [Float]) -> [Float] {
            [
                lhs[0] * rhs[0] + lhs[1] * rhs[2],
                lhs[0] * rhs[1] + lhs[1] * rhs[3],
                lhs[2] * rhs[0] + lhs[3] * rhs[2],
                lhs[2] * rhs[1] + lhs[3] * rhs[3],
                lhs[0] * rhs[4] + lhs[1] * rhs[5] + lhs[4],
                lhs[2] * rhs[4] + lhs[3] * rhs[5] + lhs[5],
            ]
        }

        func rotationMatrix(radians: Float, cx: Float, cy: Float) -> [Float] {
            let c = cos(radians)
            let s = sin(radians)
            // Clockwise screen rotation (y-down): x' = c*(x-cx) - s*(y-cy) + cx, y' = s*(x-cx) + c*(y-cy) + cy
            return [c, -s, s, c, cx - c * cx + s * cy, cy - s * cx - c * cy]
        }

        func transformPoint(_ m: [Float], _ x: Float, _ y: Float) -> (Float, Float) {
            (m[0] * x + m[1] * y + m[4], m[2] * x + m[3] * y + m[5])
        }

        func drawnRect(for index: Int) -> MotionRect {
            let node = flatNodes[index]
            return presentedRectByPath[node.path] ?? node.targetRect
        }

        func intersectEdges(_ a: [Float], _ b: [Float]) -> [Float] {
            [max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])]
        }

        var draws: [WebImageDraw] = []
        for i in flatNodes.indices {
            let node = flatNodes[i]
            let el = node.el
            guard let url = el.validatedWebImageURL else { continue }

            // Collect ancestry chain (outermost -> self) to compose opacity, clips, and rotations.
            var chain: [Int] = []
            var cur: Int? = i
            while let idx = cur {
                chain.append(idx)
                cur = flatNodes[idx].parentIndex
            }
            chain.reverse()

            var opacity: Float = 1.0
            var clipEdges: [Float] = [-1e9, -1e9, 1e9, 1e9]
            var hasClip = false
            var hasRotation = false
            var mat: [Float] = [1, 0, 0, 1, 0, 0]
            var outerClipBeforeTurn: [Float]? = nil
            var turnedAncestors = Set<Int>()

            for idx in chain {
                let anc = flatNodes[idx]
                let ael = anc.el
                opacity *= max(0, min(1, ael.opacity)) * max(0, min(1, ael.elLayerOpacity)) * max(0, min(1, ael.elPaintAlpha))
                let r = drawnRect(for: idx)
                let rot = ael.rotate
                if abs(rot) > 1e-4 {
                    if !hasRotation {
                        outerClipBeforeTurn = hasClip ? clipEdges : nil
                    }
                    hasRotation = true
                    turnedAncestors.insert(idx)
                    let cx = r.left + r.width * ael.origin.x
                    let cy = r.top + r.height * ael.origin.y
                    mat = mul(mat, rotationMatrix(radians: rot, cx: cx, cy: cy))
                }
                if idx != i {
                    let clips = ael.layout.clipOverflow || ael.clipRadius != nil || ael.clipCorners != nil || ael.clipFade != nil
                    if clips && !hasRotation {
                        let cEdges: [Float] = [r.left, r.top, r.right, r.bottom]
                        clipEdges = hasClip ? intersectEdges(clipEdges, cEdges) : cEdges
                        hasClip = true
                    }
                }
            }

            if opacity <= 0.001 { continue }

            let outer = drawnRect(for: i)
            guard outer.width > 0 && outer.height > 0 else { continue }

            // Inset by visible solid border so canvas-drawn border stays visible around the DOM <img>.
            let hasSolidBorder = el.dashedBorder == nil && el.borderColor.a > 0.0005 && (el.borderWidth > 0 || el.borderSides != nil)
            let bTop: Float, bRight: Float, bBottom: Float, bLeft: Float
            if hasSolidBorder {
                if let sides = el.borderSides {
                    bTop = max(0, sides.top)
                    bRight = max(0, sides.right)
                    bBottom = max(0, sides.bottom)
                    bLeft = max(0, sides.left)
                } else {
                    let bw = max(0, el.borderWidth)
                    bTop = bw; bRight = bw; bBottom = bw; bLeft = bw
                }
            } else {
                bTop = 0; bRight = 0; bBottom = 0; bLeft = 0
            }

            let innerX = outer.left + bLeft
            let innerY = outer.top + bTop
            let innerW = outer.width - bLeft - bRight
            let innerH = outer.height - bTop - bBottom
            guard innerW > 0 && innerH > 0 else { continue }

            let halfMin = min(innerW, innerH) * 0.5
            let rawRadii: [Float] = [
                max(0, abs(el.corners.topLeft) - max(bTop, bLeft)),
                max(0, abs(el.corners.topRight) - max(bTop, bRight)),
                max(0, abs(el.corners.bottomRight) - max(bBottom, bRight)),
                max(0, abs(el.corners.bottomLeft) - max(bBottom, bLeft)),
            ]
            let cssRadii = rawRadii.map { min($0, halfMin) * zoom }
            let cssRect: [Float] = [innerX * zoom, innerY * zoom + docY, innerW * zoom, innerH * zoom]

            let innerEdgesPt: [Float] = [innerX, innerY, innerX + innerW, innerY + innerH]
            let transform: [Float]?
            let bboxPt: [Float]
            let effectiveClipPt: [Float]?

            if hasRotation {
                let p0 = transformPoint(mat, innerX, innerY)
                let p1 = transformPoint(mat, innerX + innerW, innerY)
                let p2 = transformPoint(mat, innerX + innerW, innerY + innerH)
                let p3 = transformPoint(mat, innerX, innerY + innerH)
                let minX = min(min(p0.0, p1.0), min(p2.0, p3.0))
                let minY = min(min(p0.1, p1.1), min(p2.1, p3.1))
                let maxX = max(max(p0.0, p1.0), max(p2.0, p3.0))
                let maxY = max(max(p0.1, p1.1), max(p2.1, p3.1))
                bboxPt = [minX, minY, maxX, maxY]
                // CSS matrix(a, b, c, d, e, f) uses column-major [m00, m10, m01, m11, e, f].
                let e = p0.0 * zoom
                let f = p0.1 * zoom + docY
                transform = [mat[0], mat[2], mat[1], mat[3], e, f]
                effectiveClipPt = outerClipBeforeTurn
            } else {
                transform = nil
                bboxPt = innerEdgesPt
                effectiveClipPt = hasClip ? clipEdges : nil
            }

            let visiblePt: [Float]
            let clipCSS: [Float]?
            if let hard = effectiveClipPt {
                visiblePt = intersectEdges(bboxPt, hard)
                if visiblePt[2] <= visiblePt[0] || visiblePt[3] <= visiblePt[1] {
                    continue
                }
                let clipCuts = hard[0] > bboxPt[0] + 0.01
                    || hard[1] > bboxPt[1] + 0.01
                    || hard[2] < bboxPt[2] - 0.01
                    || hard[3] < bboxPt[3] - 0.01
                clipCSS = clipCuts ? [
                    visiblePt[0] * zoom,
                    visiblePt[1] * zoom + docY,
                    (visiblePt[2] - visiblePt[0]) * zoom,
                    (visiblePt[3] - visiblePt[1]) * zoom,
                ] : nil
            } else {
                visiblePt = bboxPt
                clipCSS = nil
            }

            let bboxCSS: [Float] = [
                visiblePt[0] * zoom,
                visiblePt[1] * zoom + docY,
                visiblePt[2] * zoom,
                visiblePt[3] * zoom + docY,
            ]

            // Collect enclosing upright rounded clips (outermost -> innermost).
            var roundedClips: [WebImageClip] = []
            var culledByRounded = false
            var ancTurned = false
            for idx in chain.dropLast() {
                if turnedAncestors.contains(idx) { ancTurned = true }
                if ancTurned { continue }
                let anc = flatNodes[idx]
                let ael = anc.el
                let isRoundedClip = ael.clipRadius != nil
                    || ael.clipCorners != nil
                    || (ael.layout.clipOverflow && ael.corners != .all(0))
                guard isRoundedClip else { continue }
                let dr = drawnRect(for: idx)
                let cRect: [Float] = [dr.left * zoom, dr.top * zoom + docY, dr.width * zoom, dr.height * zoom]
                if cRect[2] <= 0 || cRect[3] <= 0 {
                    culledByRounded = true
                    break
                }
                if bboxCSS[2] <= cRect[0] || bboxCSS[0] >= cRect[0] + cRect[2]
                    || bboxCSS[3] <= cRect[1] || bboxCSS[1] >= cRect[1] + cRect[3] {
                    culledByRounded = true
                    break
                }
                let rawR: [Float]
                if let cc = ael.clipCorners {
                    rawR = [cc.topLeft, cc.topRight, cc.bottomRight, cc.bottomLeft]
                } else if ael.corners != .all(0) {
                    let c = ael.corners
                    rawR = [c.topLeft, c.topRight, c.bottomRight, c.bottomLeft]
                } else {
                    let rVal = ael.clipRadius ?? 0
                    rawR = [rVal, rVal, rVal, rVal]
                }
                let halfC = min(cRect[2], cRect[3]) * 0.5
                let scaleAnc = anc.inheritedScale
                let cRadii = rawR.map { min(max(0, abs($0)) * scaleAnc * zoom, halfC) }
                if cRadii.contains(where: { $0 > 0.05 }) {
                    let maxL = max(cRadii[0], cRadii[3])
                    let maxR = max(cRadii[1], cRadii[2])
                    let maxT = max(cRadii[0], cRadii[1])
                    let maxB = max(cRadii[2], cRadii[3])
                    let insideH = bboxCSS[0] >= cRect[0] + maxL && bboxCSS[2] <= cRect[0] + cRect[2] - maxR
                    let insideV = bboxCSS[1] >= cRect[1] + maxT && bboxCSS[3] <= cRect[1] + cRect[3] - maxB
                    if !insideH && !insideV {
                        roundedClips.append(WebImageClip(rect: cRect, radii: cRadii))
                    }
                }
            }
            if culledByRounded { continue }

            draws.append(WebImageDraw(
                id: node.nodeId.rawValue,
                url: url,
                rect: cssRect,
                radii: cssRadii,
                clip: clipCSS,
                roundedClips: roundedClips,
                fit: el.pixelsFitMode,
                anchor: el.surfacePlace.anchor,
                unscaled: el.surfacePlace.unscaled,
                nearest: el._cold?.imageFilter == .nearest,
                opacity: opacity,
                transform: transform
            ))
        }
        return draws
    }
}

// MARK: - WebFile Handles & Browser File Picker Bridge (`clipboard/web_file.rs`, `platform/web/file_dialog.rs`)

/// Wire descriptor for a browser `File` offered by a DOM paste, drop, or `<input type="file">` picker.
public struct WebFileDescriptor: Codable, Sendable, Equatable, Hashable {
    public var id: UInt32
    public var name: String
    public var type: String
    public var size: UInt64

    public init(id: UInt32, name: String, type: String = "", size: UInt64 = 0) {
        self.id = id
        self.name = name
        self.type = type
        self.size = size
    }

    private enum CodingKeys: String, CodingKey { case id, name, type, size }

    /// Picker answers carry only `id`/`name`; drops and pastes add `type`/`size` (`bf28c3b5a`).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UInt32.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        size = (try? c.decodeIfPresent(UInt64.self, forKey: .size)) ?? 0
    }
}

/// Thread-safe handle store backing `WebFile` and web-picked `RuneFileHandle` instances on both
/// host unit tests and WASI browser sessions.
public final class WebFileRegistry: @unchecked Sendable {
    public static let shared = WebFileRegistry()

    private struct Entry {
        var name: String
        var mimeType: String
        var size: UInt64
        var loader: @Sendable (Int) -> Data?
        var rangeLoader: (@Sendable (UInt64, Int) -> Data?)?
        var writer: (@Sendable (Data) throws -> Void)?
        var claimed: Bool = false
        var browser: WebFileTransport?
    }

    private let lock = NSLock()
    private var entries: [UInt32: Entry] = [:]

    public init() {}

    /// Registers a host-side or JS-bridged file handle by `id`.
    public func register(
        id: UInt32,
        name: String,
        mimeType: String = "",
        size: UInt64 = 0,
        loader: @escaping @Sendable (Int) -> Data?,
        rangeLoader: (@Sendable (UInt64, Int) -> Data?)? = nil,
        writer: (@Sendable (Data) throws -> Void)? = nil
    ) {
        lock.withLock {
            entries[id] = Entry(name: name, mimeType: mimeType, size: size, loader: loader, rangeLoader: rangeLoader, writer: writer)
        }
    }

    /// Claims ownership of `id` once (returns `false` if unknown or already claimed).
    internal func offerBrowser(id: UInt32, transport: WebFileTransport) -> Bool {
        lock.withLock {
            guard id != 0, entries[id] == nil else { return false }
            entries[id] = Entry(name: "", mimeType: "", size: 0, loader: { _ in nil }, browser: transport)
            return true
        }
    }

    internal func settleBrowser(id: UInt32) -> Bool {
        lock.withLock {
            guard let entry = entries[id], entry.browser != nil else { return false }
            if entry.claimed { return true }
            entries.removeValue(forKey: id)
            return false
        }
    }

    internal func browser(id: UInt32) -> WebFileTransport? {
        lock.withLock {
            guard let entry = entries[id], entry.claimed else { return nil }
            return entry.browser
        }
    }

    @discardableResult
    public func claim(id: UInt32) -> Bool {
        lock.withLock {
            guard var entry = entries[id], !entry.claimed else { return false }
            entry.claimed = true
            entries[id] = entry
            return true
        }
    }

    /// Reads up to `maxBytes` from handle `id`; returns `nil` if unknown, larger than `maxBytes`, or unreadable.
    public func read(id: UInt32, maxBytes: Int) -> Data? {
        let entry: Entry? = lock.withLock { entries[id] }
        guard let entry, maxBytes >= 0, entry.size <= UInt64(maxBytes) else { return nil }
        guard let data = entry.loader(maxBytes), data.count <= maxBytes else { return nil }
        return data
    }

    func readRange(id: UInt32, offset: UInt64, length: Int, maxBytes: Int) throws -> Data {
        try WebFileTransport.validateRange(offset: offset, length: length, maxBytes: maxBytes)
        guard length > 0 else { return Data() }
        guard let entry = lock.withLock({ entries[id] }) else { throw FileDialogError("unknown file handle") }
        if entry.browser != nil { throw FileDialogError("use await readRange for a browser file") }
        if let load = entry.rangeLoader {
            guard let data = load(offset, length), data.count <= length else {
                throw FileDialogError("unable to read file range")
            }
            return data
        }
        guard entry.size <= UInt64(maxBytes), let data = entry.loader(maxBytes), data.count <= maxBytes else {
            throw FileDialogError("unable to read file")
        }
        return RuneFileHandle.slice(data, offset: offset, length: length)
    }

    /// Writes `data` to a save-picker handle `id` if a writer is installed.
    public func write(id: UInt32, data: Data) throws {
        let writer: (@Sendable (Data) throws -> Void)? = lock.withLock { entries[id]?.writer }
        guard let writer else {
            throw NSError(domain: "WebFileRegistry", code: 1, userInfo: [NSLocalizedDescriptionKey: "web file handle \(id) is read-only"])
        }
        try writer(data)
    }

    /// Releases handle `id`.
    public func release(id: UInt32) {
        let removed = lock.withLock { entries.removeValue(forKey: id) }
        removed?.browser?.release(id)
    }

    public func clear() {
        let removed = lock.withLock {
            defer { entries.removeAll() }
            return entries
        }
        for (id, entry) in removed { entry.browser?.release(id) }
    }
}

/// `FileHandleProvider` backed by a `WebFileRegistry` handle (`FileHandle::from_web`).
public final class WebFileHandleProvider: FileHandleProvider, @unchecked Sendable {
    public let id: UInt32
    public let maxReadBytes: Int
    /// The browser `File.type`, when non-empty (`bf28c3b5a`, `FileHandleProvider.mime`).
    public let mime: String?
    /// The browser `File.size`, when reported (`bf28c3b5a`).
    public let size: UInt64?
    private let registry: WebFileRegistry

    public init(id: UInt32, maxReadBytes: Int = 256 * 1024 * 1024, mime: String? = nil, size: UInt64? = nil, registry: WebFileRegistry = .shared) {
        self.id = id
        self.maxReadBytes = maxReadBytes
        self.mime = mime
        self.size = size
        self.registry = registry
    }

    deinit {
        registry.release(id: id)
    }

    internal var transport: WebFileTransport? { registry.browser(id: id) }

    public func readRange(offset: UInt64, length: Int) throws -> Data {
        try registry.readRange(id: id, offset: offset, length: length, maxBytes: maxReadBytes)
    }

    public func readData() throws -> Data {
        guard let data = registry.read(id: id, maxBytes: maxReadBytes) else {
            throw NSError(domain: "WebFileHandleProvider", code: 2, userInfo: [NSLocalizedDescriptionKey: "unable to read web file \(id)"])
        }
        return data
    }

    public func writeData(_ data: Data) throws {
        try registry.write(id: id, data: data)
    }
}

public extension WebFile {
    /// Maximum number of files accepted from a single web paste or drop (`clipboard::web_file::MAX_WEB_FILES`).
    static let maxWebFiles: Int = 32

    /// Constructs up to `maxWebFiles` handles from a browser paste/drop descriptor list (`web_file::from_event`).
    static func fromEvent(
        _ descriptors: [WebFileDescriptor],
        registry: WebFileRegistry = .shared,
        requireClaim: Bool = false
    ) -> [WebFile] {
        var out: [WebFile] = []
        out.reserveCapacity(min(descriptors.count, maxWebFiles))
        for item in descriptors.prefix(maxWebFiles) {
            if requireClaim && !registry.claim(id: item.id) { continue }
            let id = item.id
            let fileSize = item.size
            let limit = Int(min(fileSize, UInt64(Int.max)))
            let release: (@Sendable () -> Void)?
            if requireClaim { release = { registry.release(id: id) } }
            else { release = nil }
            out.append(WebFile(
                id: id,
                name: item.name,
                mimeType: item.type,
                size: item.size,
                bytesLoader: { registry.read(id: id, maxBytes: max(limit, 1)) },
                asyncLoader: { maxBytes in
                    if let browser = registry.browser(id: id) {
                        return try? await browser.read(id, maxBytes: maxBytes)
                    }
                    return registry.read(id: id, maxBytes: maxBytes)
                },
                release: release
            ))
        }
        return out
    }

    /// Reads the file's bytes only when `size <= maxBytes` (`WebFile::read`).
    func read(max maxBytes: Int) async -> Data? {
        guard maxBytes >= 0, size <= UInt64(maxBytes) else { return nil }
        guard let asyncLoader else { return readBytes(max: maxBytes) }
        defer { withExtendedLifetime(self) {} }
        guard let data = await asyncLoader(maxBytes), data.count <= maxBytes else { return nil }
        return data
    }

    func readBytes(max maxBytes: Int) -> Data? {
        guard maxBytes >= 0, size <= UInt64(maxBytes) else { return nil }
        guard let data = readBytes(), data.count <= maxBytes else { return nil }
        return data
    }
}

public extension RuneFileHandle {
    /// Creates a `RuneFileHandle` backed by a browser-picked file ID (`FileHandle::from_web`).
    static func fromWeb(id: UInt32, name: String, registry: WebFileRegistry = .shared) -> RuneFileHandle {
        RuneFileHandle(name: name, path: nil, provider: WebFileHandleProvider(id: id, registry: registry))
    }

    /// Creates a browser-picked or dropped handle that also records the `File`'s MIME type and byte
    /// size when the browser reported them (`FileHandle::from_web(id, name, mime, size)`, `bf28c3b5a`).
    /// Empty MIME strings and unknown sizes are dropped, as upstream filters them.
    static func fromWeb(id: UInt32, name: String, mimeType: String?, size: UInt64?, registry: WebFileRegistry = .shared) -> RuneFileHandle {
        let mime = mimeType.flatMap { $0.isEmpty ? nil : $0 }
        return RuneFileHandle(name: name, path: nil, provider: WebFileHandleProvider(id: id, mime: mime, size: size, registry: registry))
    }

    /// The browser-reported MIME type of a web-backed handle (`FileHandle::mime`), if any.
    internal var webProvider: WebFileHandleProvider? {
        var current = provider
        while let tagged = current as? MimeTaggedFileHandleProvider { current = tagged.base }
        return current as? WebFileHandleProvider
    }

    var webMimeType: String? { webProvider?.mime }

    /// The browser-reported byte size of a web-backed handle (`FileHandle::size`), if known.
    var webSize: UInt64? { webProvider?.size }
}

/// Outbound JSON payload emitted to the browser host to open `<input type="file">` / File System Access picker.
public struct WebFileDialogRequest: Codable, Sendable, Equatable {
    public struct Filter: Codable, Sendable, Equatable {
        public var name: String
        public var extensions: [String]

        public init(name: String, extensions: [String]) {
            self.name = name
            self.extensions = extensions
        }
    }

    public var id: UInt64
    public var kind: String
    public var multiple: Bool
    public var filters: [Filter]
    public var fileName: String
    /// `FileDialogOptions.title`, the hidden `<input type="file">`'s `aria-label` (`658d9af5b`).
    public var title: String

    public init(id: UInt64, kind: String, multiple: Bool, filters: [Filter] = [], fileName: String = "", title: String = "") {
        self.id = id
        self.kind = kind
        self.multiple = multiple
        self.filters = filters
        self.fileName = fileName
        self.title = title
    }

    private enum CodingKeys: String, CodingKey { case id, kind, multiple, filters, fileName, title }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UInt64.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        multiple = try c.decode(Bool.self, forKey: .multiple)
        filters = try c.decodeIfPresent([Filter].self, forKey: .filters) ?? []
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
    }
}

/// Inbound JSON event returned by the browser picker (`kind: "file_dialog"`).
public struct WebFileDialogResponse: Codable, Sendable, Equatable {
    public var id: UInt64
    public var error: String?
    public var cancel: Bool?
    public var files: [WebFileDescriptor]?

    public init(id: UInt64, error: String? = nil, cancel: Bool? = nil, files: [WebFileDescriptor]? = nil) {
        self.id = id
        self.error = error
        self.cancel = cancel
        self.files = files
    }
}

/// Web file-picker state machine (`platform/web/file_dialog.rs`).
/// Handle-based open/save requests emit `WebFileDialogRequest` payloads; path/folder requests are
/// refused cleanly because browsers expose no local filesystem paths.
public final class WebFileDialogBridge: @unchecked Sendable {
    public static let unsupportedMessage = "native file dialogs are unsupported on web"

    private let lock = NSLock()
    private var nextID: UInt64 = 0
    private var outbound: [WebFileDialogRequest] = []
    private var pending: [UInt64: (FileHandlesResult) -> Void] = [:]
    private let registry: WebFileRegistry

    public init(registry: WebFileRegistry = .shared) {
        self.registry = registry
    }

    /// Enqueues a handle-based open/save request; folder dialogs are immediately answered with an error.
    @discardableResult
    public func requestHandles(
        kind: FileDialogKind,
        multiple: Bool,
        options: FileDialogOptions = FileDialogOptions(),
        onResult: @escaping (FileHandlesResult) -> Void
    ) -> UInt64? {
        if kind == .folder {
            onResult(.failure(FileDialogError(Self.unsupportedMessage)))
            return nil
        }
        return lock.withLock {
            nextID &+= 1
            let id = nextID
            let filters = options.filters.map { WebFileDialogRequest.Filter(name: $0.name, extensions: $0.extensions) }
            let kindStr: String = (kind == .save) ? "save" : "open"
            outbound.append(WebFileDialogRequest(
                id: id,
                kind: kindStr,
                multiple: multiple,
                filters: filters,
                fileName: options.fileName ?? "",
                title: options.title
            ))
            pending[id] = onResult
            return id
        }
    }

    /// Refuses a path-based dialog on web with the standard upstream message.
    public static func refusePathDialog() -> FileDialogFilesResult {
        .failure(FileDialogError(unsupportedMessage))
    }

    /// Drains queued outbound requests as UTF-8 JSON for the browser bridge.
    public func takeRequestsJSON() -> Data? {
        let batch: [WebFileDialogRequest] = lock.withLock {
            guard !outbound.isEmpty else { return [] }
            defer { outbound.removeAll(keepingCapacity: true) }
            return outbound
        }
        guard !batch.isEmpty else { return nil }
        return try? JSONEncoder().encode(batch)
    }

    /// Delivers a browser picker answer (`kind: "file_dialog"`) back to the waiting callback.
    @discardableResult
    public func handleResponse(_ response: WebFileDialogResponse, requireClaim: Bool = false) -> Bool {
        let callback: ((FileHandlesResult) -> Void)? = lock.withLock {
            pending.removeValue(forKey: response.id)
        }
        guard let callback else { return false }
        if let err = response.error {
            callback(.failure(FileDialogError(err)))
            return true
        }
        if response.cancel == true {
            callback(.success(nil))
            return true
        }
        guard let files = response.files else {
            callback(.success(nil))
            return true
        }
        var handles: [RuneFileHandle] = []
        handles.reserveCapacity(files.count)
        for file in files {
            if requireClaim && !registry.claim(id: file.id) { continue }
            handles.append(.fromWeb(id: file.id, name: file.name, mimeType: file.type, size: file.size, registry: registry))
        }
        callback(.success(handles))
        return true
    }

    public func cancelAll() {
        let callbacks = lock.withLock {
            defer { pending.removeAll(); outbound.removeAll() }
            return Array(pending.values)
        }
        for callback in callbacks { callback(.success(nil)) }
    }

    public var hasPending: Bool {
        lock.withLock { !pending.isEmpty }
    }
}
