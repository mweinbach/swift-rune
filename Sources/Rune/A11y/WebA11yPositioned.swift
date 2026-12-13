import Foundation

// MARK: - Positioned Text Web Mirror Runs (`runtime/web/a11y/text.rs::positioned_runs`, upstream 4713dca96)

/// Per-line (and per-inline-link) positioned DOM runs for `positionedText`, preserving exact
/// reading-order text while placing each line and link at its scaled CSS-pixel box over the canvas.
enum WebA11yPositionedRuns {
    /// Larger documents fall back to plain runs so mirror patches stay bounded.
    static let maxMirrorBytes = 64 * 1024
    static let maxMirrorLines = 512

    @inline(__always)
    private static func round1(_ v: Float) -> Float { (v * 10).rounded() / 10 }

    static func scaleRect(_ r: [Float], _ scale: [Float]) -> [Float] {
        let sx = scale.count > 0 ? scale[0] : 1, sy = scale.count > 1 ? scale[1] : 1
        return [round1(r[0] * sx), round1(r[1] * sy), round1(max(0, r[2]) * sx), round1(max(0, r[3]) * sy)]
    }

    static func rangeRect(_ geometry: PositionedTextGeometry, _ range: Range<Int>, fallback: [Float]) -> [Float] {
        var bounds: [Float]? = nil
        geometry.forEachRangeBox(range) { r in
            if let b = bounds {
                bounds = [min(b[0], r[0]), min(b[1], r[1]), max(b[2], r[0] + r[2]), max(b[3], r[1] + r[3])]
            } else {
                bounds = [r[0], r[1], r[0] + r[2], r[1] + r[3]]
            }
        }
        guard let b = bounds else { return fallback }
        return [b[0], b[1], max(0, b[2] - b[0]), max(0, b[3] - b[1])]
    }

    static func unionRect(_ a: [Float], _ b: [Float]) -> [Float] {
        if a[2] <= 0 || a[3] <= 0 { return b }
        if b[2] <= 0 || b[3] <= 0 { return a }
        let x0 = min(a[0], b[0]), y0 = min(a[1], b[1])
        let x1 = max(a[0] + a[2], b[0] + b[2]), y1 = max(a[1] + a[3], b[1] + b[3])
        return [x0, y0, max(0, x1 - x0), max(0, y1 - y0)]
    }

    /// UTF-8 byte slice of `text` (geometry line and link ranges sit on scalar boundaries).
    static func slice(_ text: String, _ range: Range<Int>) -> String {
        let utf8 = text.utf8
        let lo = min(max(0, range.lowerBound), utf8.count)
        let hi = min(max(lo, range.upperBound), utf8.count)
        guard lo < hi else { return "" }
        let start = utf8.index(utf8.startIndex, offsetBy: lo)
        let end = utf8.index(start, offsetBy: hi - lo)
        return String(decoding: utf8[start..<end], as: UTF8.self)
    }

    /// Plain fallback (`text_runs`): the whole text, split only at links.
    static func plainRuns(path: String, text: String, links: [TextLink],
                          projection: AccessibilityTextProjection? = nil) -> [WebA11yRun] {
        func spoken(_ range: Range<Int>) -> String { projection?.slice(range) ?? slice(text, range) }
        guard !links.isEmpty else {
            let words = projection?.text ?? text
            return words.isEmpty ? [] : [WebA11yRun(text: words)]
        }
        var out: [WebA11yRun] = []
        func pushPlain(_ s: String) {
            guard !s.isEmpty else { return }
            if let last = out.last, last.isPlain { out[out.count - 1].text += s } else { out.append(WebA11yRun(text: s)) }
        }
        let total = text.utf8.count
        var at = 0
        for (idx, link) in links.enumerated() {
            let la = min(link.byteRange.lowerBound, total), lb = min(link.byteRange.upperBound, total)
            if la > at { pushPlain(spoken(at..<la)) }
            if lb > max(la, at) {
                let label = spoken(max(la, at)..<lb)
                if label.isEmpty { at = lb; continue }
                if let run = linkRun(link, index: idx, path: path, label: label) {
                    out.append(run)
                } else {
                    pushPlain(label)
                }
            }
            at = max(at, lb)
        }
        if at < total { pushPlain(spoken(at..<total)) }
        return out
    }

    // Validate the authored destination before distinguishing real URLs
    // from action IDs. An invalid explicit href must never fall back to the ID.
    private static func linkRun(_ link: TextLink, index: Int, path: String, label: String,
                                rect: [Float]? = nil) -> WebA11yRun? {
        guard let target = WebURLSecurity.checkHref(link.href ?? link.id) else { return nil }
        let href = link.href != nil || isInlineURL(target) ? target : nil
        return WebA11yRun(text: label, href: href, path: path, link: index,
                          description: description(link.help, label: label), rect: rect)
    }

    static func isInlineURL(_ url: String) -> Bool {
        url.hasPrefix("http://") || url.hasPrefix("https://") || url.hasPrefix("mailto:") ||
            url.hasPrefix("/") || url.hasPrefix("./") || url.hasPrefix("../") || url.hasPrefix("?") ||
            (url.hasPrefix("#") && url.utf8.count > 1)
    }

    static func description(_ help: String?, label: String) -> String? {
        guard let help else { return nil }
        let words = runeHelpWords(help).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, words != label.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return words
    }

    /// Per-line runs with `rect` boxes scaled by `scale` (`[sx, sy]`).
    static func runs(path: String, text pt: PositionedText, links: [TextLink], scale: [Float],
                     projection: AccessibilityTextProjection? = nil) -> [WebA11yRun] {
        let geometry = pt.geometry
        guard !geometry.isEmpty else { return [] }
        let text = geometry.text
        func spoken(_ range: Range<Int>) -> String { projection?.slice(range) ?? slice(text, range) }
        if geometry.len > maxMirrorBytes || geometry.lineCount > maxMirrorLines {
            return plainRuns(path: path, text: text, links: links, projection: projection)
        }
        var lines: [(range: Range<Int>, rect: [Float])] = []
        lines.reserveCapacity(geometry.lineCount)
        var lastLine: Int? = nil
        for chunk in geometry.a11yLines() {
            if lastLine == chunk.lineIdx, !lines.isEmpty {
                let prev = lines[lines.count - 1]
                lines[lines.count - 1] = (prev.range.lowerBound..<chunk.range.upperBound, unionRect(prev.rect, chunk.rect))
            } else {
                lastLine = chunk.lineIdx
                lines.append((chunk.range, chunk.rect))
            }
        }
        let total = geometry.len
        var out: [WebA11yRun] = []
        out.reserveCapacity(lines.count)
        for (range, lineRect) in lines {
            if links.isEmpty {
                let s = spoken(range)
                if !s.isEmpty { out.append(WebA11yRun(text: s, rect: scaleRect(lineRect, scale))) }
                continue
            }
            var at = range.lowerBound
            for (idx, link) in links.enumerated() {
                let rawA = min(link.byteRange.lowerBound, total), rawB = min(link.byteRange.upperBound, total)
                if rawB <= at || rawA >= range.upperBound { continue }
                let la = max(rawA, at), lb = min(rawB, range.upperBound)
                if la > at {
                    let s = spoken(at..<la)
                    if !s.isEmpty {
                        out.append(WebA11yRun(text: s, rect: scaleRect(rangeRect(geometry, at..<la, fallback: lineRect), scale)))
                    }
                }
                if lb > la {
                    let label = spoken(la..<lb)
                    if !label.isEmpty {
                        let rect = scaleRect(rangeRect(geometry, la..<lb, fallback: lineRect), scale)
                        if let run = linkRun(link, index: idx, path: path, label: label, rect: rect) {
                            out.append(run)
                        } else {
                            out.append(WebA11yRun(text: label, rect: rect))
                        }
                    }
                }
                at = max(at, lb)
            }
            if at < range.upperBound {
                let s = spoken(at..<range.upperBound)
                if !s.isEmpty {
                    out.append(WebA11yRun(text: s, rect: scaleRect(rangeRect(geometry, at..<range.upperBound, fallback: lineRect), scale)))
                }
            }
        }
        return out
    }

    /// JSON form of runs for the DOM mirror packet (`{text, rect?, href?, path?, link?, description?}`).
    static func json(_ runs: [WebA11yRun]) -> [[String: Any]] {
        runs.map { run in
            var o: [String: Any] = ["text": run.text]
            if let rect = run.rect { o["rect"] = rect.map(Double.init) }
            if let href = run.href { o["href"] = href }
            if let path = run.path { o["path"] = path }
            if let link = run.link { o["link"] = link }
            if let description = run.description { o["description"] = description }
            return o
        }
    }
}
