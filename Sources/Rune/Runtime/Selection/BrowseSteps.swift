import RuneMotion

/// The unscrolled geometry of one document text. Selection endpoints are in
/// displayed bytes, cursor operations are in the (possibly elided) layout.
struct BrowseFlow {
    var index: Int
    var text: String
    var origin: Vec2
    var scale: Vec2 = Vec2(1, 1)
    var positioned: PositionedText?
    var shaped: ShapedText?
    var pills: [(Int, Int)] = []

    func drawn(_ byte: Int) -> Int {
        shaped?.elided?.drawnOffset(forContent: byte, end: false) ?? byte
    }

    func content(_ drawn: Int) -> Int {
        let byte = shaped?.elided?.contentOffset(forDrawn: drawn) ?? drawn
        return SelectionMath.floorCharBoundary(in: text, offset: min(max(0, byte), text.utf8.count))
    }

    func outsideChip(_ byte: Int, forward: Bool) -> Int {
        for (a, b) in pills where a < byte && byte < b { return forward ? b : a }
        return byte
    }

    func caret(_ byte: Int, affinity: TextAffinity, using system: TextSystem, pixelScale: Float) -> SIMD4<Float> {
        if let box = positioned?.caret(at: byte) {
            return SIMD4(origin.x + box[0] * scale.x, origin.y + box[1] * scale.y, 0, box[3] * scale.y)
        }
        guard let shaped else { return SIMD4(origin.x, origin.y, 0, 0) }
        let box = system.caretRect(in: shaped, utf8Offset: drawn(byte), affinity: affinity, pixelScale: pixelScale)
        return SIMD4(origin.x + box.x, origin.y + box.y, box.z, box.w)
    }

    func horizontal(at byte: Int, side: TextAffinity, forward: inout Bool, word: Bool,
                    platform: KeyPlatform) -> BrowseLanding? {
        let right = forward
        let arrow: CaretArrow = word ? (right ? .wordRight : .wordLeft) : (right ? .right : .left)
        if let shaped, let (landing, direction) = CaretVisualStepper.primaryIn(
            shaped, at: drawn(byte), side: side, arrow: arrow, hidden: false) {
            switch landing {
            case .at(var next, var edge):
                if word && !platform.isMac {
                    let arrow: CaretArrow = right ? .right : .left
                    while CaretVisualStepper.primarySpaceAhead(shaped, at: next, side: edge, right: right),
                          case let (.at(j, affinity), _)? = CaretVisualStepper.primaryIn(
                            shaped, at: next, side: edge, arrow: arrow, hidden: false),
                          j != next {
                        next = j
                        edge = affinity
                    }
                }
                let hit = content(next)
                return BrowseLanding(index, outsideChip(hit, forward: hit > byte), edge)
            case .edge: forward = right == (direction == .ltr)
            }
        }
        if forward {
            guard byte < text.utf8.count else { return nil }
            let next = word ? nextWordIn(text, from: byte, pills: pills, platform: platform) : nextChar(in: text, after: byte)
            return BrowseLanding(index, outsideChip(next, forward: true))
        }
        guard byte > 0 else { return nil }
        let previous = word ? prevWordIn(text, from: byte, pills: pills) : prevChar(in: text, before: byte)
        return BrowseLanding(index, outsideChip(previous, forward: false))
    }

    func edge(end: Bool, word: Bool = false, platform: KeyPlatform = .current) -> BrowseLanding {
        var byte = end ? text.utf8.count : 0
        if word && (end || platform.isMac) {
            byte = end ? prevWordIn(text, from: byte, pills: pills) : nextWordIn(text, from: 0, pills: pills, platform: platform)
        }
        return BrowseLanding(index, byte)
    }

    func lineEdge(at byte: Int, side: TextAffinity, end: Bool, using system: TextSystem) -> BrowseLanding {
        if let positioned { return BrowseLanding(index, positioned.lineEdge(at: byte, end: end)) }
        guard let shaped else { return edge(end: end) }
        let hit = system.lineEdge(in: shaped, utf8Offset: drawn(byte), toEnd: end, affinity: side)
        return BrowseLanding(index, content(hit.utf8Offset), hit.affinity)
    }

    func vertical(at byte: Int, side: TextAffinity, down: Bool, x: Float,
                  using system: TextSystem, pixelScale: Float) -> BrowseLanding? {
        let localX = (x - origin.x) / max(0.0001, scale.x)
        if let positioned {
            guard let hit = positioned.moveLineStrict(from: byte, down: down, goalX: localX) else { return nil }
            return BrowseLanding(index, hit.byte, x: x)
        }
        guard let shaped else { return nil }
        let row = shaped.lineIndex(forUTF8Offset: drawn(byte), affinity: side) + (down ? 1 : -1)
        guard row >= 0 && row < shaped.cursorLineCount else { return nil }
        let hit = system.caretHit(in: shaped, on: row, atX: localX, pixelScale: pixelScale)
        return BrowseLanding(index, outsideChip(content(hit.utf8Offset), forward: down), hit.affinity, x: x)
    }

    func hit(x: Float, y: Float?, first: Bool, using system: TextSystem, pixelScale: Float) -> BrowseLanding {
        let localX = (x - origin.x) / max(0.0001, scale.x)
        if let positioned {
            let byte = y.map { positioned.hit(x: localX, y: ($0 - origin.y) / max(0.0001, scale.y)).caretByte }
                ?? positioned.edgeLineHit(x: localX, first: first)
            return BrowseLanding(index, byte, x: x)
        }
        guard let shaped else { return BrowseLanding(index, first ? 0 : text.utf8.count, x: x) }
        let row: Int
        if let y {
            let localY = y - origin.y
            if let custom = shaped.custom {
                row = custom.lineIndex(y: localY) ?? 0
            } else {
                row = shaped.lineIndex(atLocalY: localY, lineCount: shaped.cursorLineCount, localX: localX)
            }
        } else {
            row = first ? 0 : max(0, shaped.cursorLineCount - 1)
        }
        let hit = system.caretHit(in: shaped, on: row, atX: localX, pixelScale: pixelScale)
        return BrowseLanding(index, outsideChip(content(hit.utf8Offset), forward: first), hit.affinity, x: x)
    }
}

extension Runtime {
    func browseFlow(_ index: Int) -> BrowseFlow {
        let node = flatNodes[index]
        let r = node.unscrolledRect
        let pad = textInsets(node)
        let inner = max(0, r.width - pad.left - pad.right)
        let origin = Vec2(r.left + pad.left, r.top + pad.top)
        if let pt = node.el._cold?.positionedTextPayload {
            let sc = pt.scaleFor(contentW: inner, contentH: max(0, r.height - pad.top - pad.bottom))
            return BrowseFlow(index: index, text: pt.text, origin: origin, scale: Vec2(sc[0], sc[1]), positioned: pt)
        }
        let resolved = ElDisplayResolver.resolveText(el: node.el, rawText: node.el.liveText?.get() ?? node.el.plainText, isSecure: node.el.isSecure,
            innerHeight: max(0, r.height - pad.top - pad.bottom))
        let text = resolved.displayedText
        let width = resolved.style.layoutWrapWidth(inner, scale: pixelScale)!
        let shaped = resolved.shape(using: textSystem, maxWidth: width, pixelScale: pixelScale,
                                   emitGlyphs: false, bypassCache: false)
        let x = TextBoxGeometry.inlineOffset(align: node.el.textStyle.align,
            wrap: resolved.truncateFade ? .noWrap : resolved.style.wrap, shaped: shaped,
            innerWidth: inner, textScale: 1, pixelScale: pixelScale)
        var pills: [(Int, Int)] = []
        for pill in resolved.pills where !pill.isBare && !pill.range.isEmpty {
            var a = pill.range.lowerBound
            var b = pill.range.upperBound
            guard a >= 0 && b <= text.utf8.count else { continue }
            let bytes = text.utf8
            if a >= 3 {
                let start = bytes.index(bytes.startIndex, offsetBy: a - 3)
                let prefix = String(decoding: bytes[start...].prefix(3), as: UTF8.self)
                if prefix == "\u{2066}" || prefix == "\u{2067}" || prefix == "\u{2068}" { a -= 3 }
            }
            let end = bytes.index(bytes.startIndex, offsetBy: b)
            if bytes[end...].starts(with: "\u{2069}".utf8) { b += 3 }
            pills.append((a, b))
        }
        return BrowseFlow(index: index, text: text, origin: Vec2(origin.x + x, origin.y), shaped: shaped, pills: pills)
    }

    /// Pick a text in the next vertical band by horizontal distance. With
    /// multiple columns this retains the selected column across rows.
    func browseAdjacent(_ texts: [Int], position: Int, down: Bool, x: Float) -> Int? {
        let source = flatNodes[texts[position]].unscrolledRect
        let candidates = texts.filter { i in
            let r = flatNodes[i].unscrolledRect
            return i != texts[position] && (down ? r.top >= source.bottom - 1 : r.bottom <= source.top + 1)
        }
        if candidates.isEmpty {
            let next = position + (down ? 1 : -1)
            return texts.indices.contains(next) ? texts[next] : nil
        }
        func edge(_ i: Int) -> Float {
            let r = flatNodes[i].unscrolledRect
            return down ? r.top : -r.bottom
        }
        let band = candidates.map(edge).min()!
        return candidates.filter { edge($0) < band + 2 }.min { browseDistance($0, x) < browseDistance($1, x) }
    }

    private func browseDistance(_ i: Int, _ x: Float) -> Float {
        let r = flatNodes[i].unscrolledRect
        return max(0, r.left - x, x - r.right)
    }

    func browsePage(_ texts: [Int], at source: Int, x: Float, y: Float, down: Bool) -> BrowseLanding {
        let edge = down ? texts.last! : texts[0]
        guard let scroll = flatNodes[source].enclosingVScrollIndex else {
            return browseFlow(edge).edge(end: down)
        }
        let height = max(1, flatNodes[scroll].unscrolledRect.height)
        let targetY = y + (down ? height : -height)
        func distance(_ i: Int) -> Float {
            let r = flatNodes[i].unscrolledRect
            if r.top <= targetY && r.bottom >= targetY { return 0 }
            let dy = down ? r.top - targetY : targetY - r.bottom
            return dy <= 0 ? .infinity : dy
        }
        let band = texts.map(distance).min() ?? .infinity
        let target = texts.filter { distance($0) < band + (band == 0 ? 0.0001 : 2) }
            .min { browseDistance($0, x) < browseDistance($1, x) } ?? edge
        let rect = flatNodes[target].unscrolledRect
        let lineY: Float? = (targetY >= rect.top && targetY <= rect.bottom) ? targetY : nil
        return browseFlow(target).hit(x: x, y: lineY, first: lineY == nil ? targetY < rect.top : down,
                                      using: textSystem, pixelScale: pixelScale)
    }
}
