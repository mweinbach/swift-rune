import Foundation

public func countHTMLElements(_ html: String) -> Int {
    let scan = MarkupScanner(html)
    var cursor = 0
    var count = 0
    while let lt = scan.bytes[cursor...].firstIndex(of: 60), lt + 1 < scan.count {
        if scan.matches("!--", at: lt + 1) {
            guard let end = scan.find("-->", from: lt + 4) else { break }
            cursor = end + 3
        } else {
            if scan.bytes[lt + 1].asciiAlpha { count += 1 }
            guard let end = scan.tagEnd(lt + 1) else { break }
            cursor = end + 1
        }
    }
    return count
}

/// Extract and sanitize the visible fragment from a standalone HTML export,
/// collecting its styles so each comparison frame can inline them in isolation.
public func splitExportedHTML(_ rawHTML: String) -> (html: String, css: String) {
    let scan = MarkupScanner(stripScriptTags(rawHTML))
    var bytes: [UInt8] = []
    var styles: [String] = []
    var cursor = 0
    var i = 0
    while let lt = scan.bytes[i...].firstIndex(of: 60) {
        i = lt + 1
        guard scan.startsTag("style", at: i) else { continue }
        bytes.append(contentsOf: scan.bytes[cursor..<lt])
        guard let open = scan.tagEnd(i), let close = scan.closingTag("style", from: open + 1) else {
            cursor = scan.count
            break
        }
        let style = scan.text((open + 1)..<close.lowerBound).trimmingCharacters(in: .whitespacesAndNewlines)
        if !style.isEmpty { styles.append(style) }
        cursor = close.upperBound
        i = cursor
    }
    bytes.append(contentsOf: scan.bytes[cursor...])
    let stripped = MarkupScanner(bytes: bytes)
    var body = 0..<bytes.count
    for index in bytes.indices where bytes[index] == 60 && stripped.startsTag("body", at: index + 1) {
        if let end = stripped.tagEnd(index + 1) {
            let finish = stripped.closingTag("body", from: end + 1)?.lowerBound ?? bytes.count
            body = (end + 1)..<finish
        }
        break
    }
    let fragment = stripped.text(body).trimmingCharacters(in: .whitespacesAndNewlines)
    return (sanitizeHTMLFragment(fragment), styles.joined(separator: "\n"))
}

public func extractVisibleTextTokens(_ html: String) -> [String] {
    let scan = MarkupScanner(stripScriptTags(html))
    var tokens: [String] = []
    var cursor = 0
    while cursor < scan.count {
        let lt = scan.bytes[cursor...].firstIndex(of: 60) ?? scan.count
        if lt > cursor {
            let token = scan.text(cursor..<lt).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !token.isEmpty { tokens.append(decodeBasicEntities(token)) }
        }
        if lt == scan.count { break }
        if scan.matches("!--", at: lt + 1) {
            guard let end = scan.find("-->", from: lt + 4) else { break }
            cursor = end + 3
        } else {
            guard let open = scan.tagEnd(lt + 1) else { break }
            if scan.startsTag("style", at: lt + 1) {
                cursor = scan.closingTag("style", from: open + 1)?.upperBound ?? scan.count
            } else {
                cursor = open + 1
            }
        }
    }
    return tokens
}

private func decodeBasicEntities(_ text: String) -> String {
    guard text.utf8.contains(38) else { return text }
    // Decode '&amp;' last to keep double-encoded markup inert.
    var decoded = text
    for (entity, value) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
        decoded = decoded.replacingOccurrences(of: entity, with: value)
    }
    return decoded
}

/// Markup units end at either a closing angle bracket or a newline. Byte
/// keys distinguish differently encoded text even under Unicode equivalence.
private struct TokenCounts {
    var counts: [[UInt8]: Int] = [:]

    mutating func countMarkup(_ html: String, sign: Int) {
        let scan = MarkupScanner(html)
        var first = 0
        for index in scan.bytes.indices where scan.bytes[index] == 62 || scan.bytes[index] == 10 {
            let piece = scan.text(first..<(index + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { counts[Array(piece.utf8), default: 0] += sign }
            first = index + 1
        }
        if first < scan.count {
            let tail = scan.text(first..<scan.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { counts[Array(tail.utf8), default: 0] += sign }
        }
    }

    mutating func countText(_ html: String, sign: Int) {
        for item in extractVisibleTextTokens(html) { counts[Array(item.utf8), default: 0] += sign }
    }

    var totals: (added: Int, removed: Int) {
        counts.values.reduce(into: (0, 0)) { totals, delta in
            if delta > 0 { totals.0 += delta } else { totals.1 -= delta }
        }
    }

    func samples() -> [String] {
        let changed = counts.filter { $0.value != 0 }.sorted { $0.key.lexicographicallyPrecedes($1.key) }
        return changed.prefix(PreviewLimits.maxSampleChanges).map { bytes, delta in
            let text = String(decoding: bytes, as: UTF8.self)
            let sign = delta > 0 ? "+ " : "- "
            if bytes.count <= 160 { return sign + text }
            let prefix = text.unicodeScalars.prefix(160)
            guard prefix.endIndex != text.endIndex else { return sign + text }
            var sample = String()
            sample.reserveCapacity(2 + 160 * 4 + 3)
            sample.append(sign)
            sample.unicodeScalars.append(contentsOf: prefix)
            sample.append("…")
            return sample
        }
    }
}

public func computeViewportDiff(_ input: ViewportDiffInput) -> ViewportDiffStats {
    let hasBaseline = input.baselineHTML != nil || input.baselineCSS != nil
    let html = input.baselineHTML ?? ""
    let css = input.baselineCSS ?? ""
    let nodes = hasBaseline ? (input.baselineNodes ?? countHTMLElements(html)) : 0
    let headHTML = UInt64(input.headHTML.utf8.count)
    let headCSS = UInt64(input.headCSS.utf8.count)
    let baselineHTML = UInt64(html.utf8.count)
    let baselineCSS = UInt64(css.utf8.count)
    let htmlIdentical = hasBaseline && input.headHTML.utf8.elementsEqual(html.utf8)
    let cssIdentical = hasBaseline && input.headCSS.utf8.elementsEqual(css.utf8)
    var markup = TokenCounts()
    var tokens = TokenCounts()
    if !htmlIdentical {
        markup.countMarkup(html, sign: -1)
        markup.countMarkup(input.headHTML, sign: 1)
        tokens.countText(html, sign: -1)
        tokens.countText(input.headHTML, sign: 1)
    }
    let lines = markup.totals
    let text = tokens.totals
    return ViewportDiffStats(
        widthPx: input.widthPx, headNodes: input.headNodes, baselineNodes: nodes,
        nodeDelta: Int64(max(0, input.headNodes)) - Int64(max(0, nodes)),
        headHTMLBytes: headHTML, baselineHTMLBytes: baselineHTML, htmlByteDelta: Int64(headHTML) - Int64(baselineHTML),
        headCSSBytes: headCSS, baselineCSSBytes: baselineCSS, cssByteDelta: Int64(headCSS) - Int64(baselineCSS),
        htmlIdentical: htmlIdentical, cssIdentical: cssIdentical, addedLines: lines.added, removedLines: lines.removed,
        textAdded: text.added, textRemoved: text.removed, sampleChanges: hasBaseline ? tokens.samples() : []
    )
}
