import Testing
@testable import Rune

@Suite("Middle truncation and wrapped overflow")
struct MiddleTruncateTests {
    private static let name = "Quarterly report final revised version two of the budget.xlsx"
    private static let style = TextStyle(size: 13, lineHeight: 16)

    private func units(_ text: String, _ maxWidth: Float, _ options: MiddleTruncate) -> MiddleFit {
        TextMeasure.fitMiddleBy(text, maxWidth: maxWidth, options: options) { Float($0.count) }
    }

    @Test func measuredCutsRespectCustomMarkerAndByteIdentity() {
        let name = "abcdefghij.rs"
        #expect(MiddleTruncate.tail(4).even().isDefault)
        #expect(MiddleTruncate.tail(4) == MiddleTruncate().tailGraphemes(4))
        for (marker, expected) in [
            ("...", "abc...j.rs"), ("..", "abcd..j.rs"), (" ⋯ ", "abc ⋯ j.rs"),
            ("", "abcdefj.rs"), ("•••", "abc•••j.rs")
        ] {
            let fit = units(name, 10, .tail(4).ellipsis(marker))
            #expect(fit.truncated)
            #expect(fit.suffix(name) == "j.rs")
            #expect(fit.format(name, ellipsis: marker) == expected)
            #expect(fit.width == 10)
        }
        let composed = MiddleTruncate.tail(4).ellipsis("é")
        let decomposed = MiddleTruncate.tail(4).ellipsis("e\u{301}")
        #expect(Set([composed, decomposed]).count == 2)
        let fit = units(name, .infinity, .tail(4))
        #expect(!fit.truncated && fit.head == name.utf8.count && fit.tail == fit.head)
        #expect(fit.format(name) == name)
    }

    @Test func budgetIncludesMarkerAndPreservedWhitespace() {
        let doc = "hello   world v3.pdf"
        let fit = units(doc, 16, .tail(7).ellipsis("..."))
        #expect(fit.suffix(doc) == " v3.pdf")
        #expect(fit.format(doc, ellipsis: "...") == "hello... v3.pdf")
        let alphabet = "abcdefghijklmnopqrstuvwxyz"
        #expect(units(alphabet, 10, .default).format(alphabet) == "abcde…wxyz")
        for count in [0, 7, alphabet.count, Int.max] {
            let fallback = units(alphabet, 6, .tail(count).ellipsis(".."))
            #expect(fallback.format(alphabet, ellipsis: "..") == "abcd..")
        }
        for width: Float in [-1, 0, .nan] {
            #expect(units(doc, width, .tail(7)).format(doc) == "…")
        }
        #expect(units("", 0, .default) == MiddleFit(head: 0, tail: 0, truncated: false, width: 0))
    }

    @Test func noCutSplitsEmojiCombiningMarksOrLineBreaks() {
        let family = "👨‍👩‍👧‍👦"
        #expect(!units(family, 1, .tail(3)).truncated)
        #expect(units(family, 0.5, .tail(3)).format(family) == "…")
        let tail = "🇨🇦\r\n" + family + "e\u{301}東京"
        let label = "Résumé for 海辺 10000/" + tail
        let fit = units(label, 10, .tail(6))
        #expect(fit.suffix(label) == tail[...])
        #expect(fit.tail == label.utf8.count - tail.utf8.count)
        #expect(fit.format(label) == "Rés…" + tail)
    }

    @Test func measuredTailGrowsWithAvailableWidth() {
        let name = "quarterly_financial_report_v3.pdf"
        let options = MiddleTruncate.tail(7).ellipsis("...")
        func advance(_ text: String) -> Float {
            fitMiddle(text, style: Self.style, maxWidth: .infinity).width
        }
        let lower = advance("..._v3.pdf")
        let upper = advance(name)
        var last = 0
        for width in stride(from: lower + 1, to: upper - 1, by: 8) {
            let fit = TextMeasure.fitMiddle(name, style: Self.style, maxWidth: width, options: options)
            #expect(fit.truncated && fit.width <= width && fit.head >= last && fit.head < fit.tail)
            #expect(fit.suffix(name) == "_v3.pdf")
            #expect(fit.width == advance(fit.format(name, ellipsis: "...")))
            last = fit.head
        }
        #expect(last > 0)
    }

    @Test func settingsRemainLocalAndRespectExplicitConstraints() {
        let options = MiddleTruncate.tail(5).ellipsis(" ⋯ ")
        let title: El<Void> = text(Self.name)
        let fixed = title.minW(32).shrink(2).truncateMiddleWith(options).font(Self.style)
        #expect(fixed.layout.minWidth == .points(32))
        #expect(fixed.layout.flexShrink == 2)
        #expect(fixed.textStyle.wrap == .ellipsis && fixed.textStyle.middleTruncate == options)
        #expect(fixed.truncateMiddle().textStyle.middleTruncate == nil)
        #expect(fixed.truncateHead().textStyle.middleTruncate == nil)
        #expect(fixed.truncate().textStyle.middleTruncate == nil)
        #expect(title.maxLines(2).elideMiddleWith(options).textStyle == title.elideMiddleWith(options).maxLines(2).textStyle)
        #expect(title.maxLines(2).elideHead().textStyle == title.elideHead().maxLines(2).textStyle)
        #expect(title.maxLines(2).truncateMiddleWith(options).textStyle.maxLines == 0)
        let input = textInput(key: "field", \TextEdit.self)
        let ignored = input.truncateMiddleWith(options).elideMiddleWith(options).maxLines(2).elideHead()
        #expect(ignored.textStyle == input.textStyle)
        #expect(title.textStyle.middleTruncate == nil)
    }

    @Test func explicitSuffixRemapsLinksSpansAndSelectionWithEachMarker() throws {
        let system = TextSystem()
        let suffix = Self.name.utf8.count - 5
        let link = TextLink(suffix..<Self.name.utf8.count, id: "suffix")
        let spans = [TextSpan(String(Self.name.dropLast(5))), TextSpan(".xlsx")]
        let markers = ["", "...", " ⋯ ", "é", "e\u{301}"]
        for marker in markers {
            var style = TextStyle(size: 13, lineHeight: 16, wrap: .ellipsis, elide: .middle)
            style.middleTruncate = .tail(5).ellipsis(marker)
            let layout = system.shape(text: Self.name, style: style, maxWidth: 118, pixelScale: 2, emitGlyphs: false)
            let cut = try #require(layout.elided)
            #expect(cut.marker.utf8.elementsEqual(marker.utf8))
            #expect(cut.tail == suffix && cut.head > 0)
            #expect(layout.drawnText.hasSuffix(marker + ".xlsx"))
            let drawn = cut.afterEllipsis..<layout.drawnText.utf8.count
            #expect(cut.mapLinks([link], contentLength: Self.name.utf8.count).first?.link.byteRange == drawn)
            #expect(cut.selectionRange(link.byteRange) == drawn)
            #expect(cut.contentOffset(forDrawn: drawn.lowerBound + 1) == suffix + 1)
            let mapped = cut.mapSpans(spans, originalLength: Self.name.utf8.count, drawn: layout.drawnText)
            #expect(mapped.map(\.text).joined().utf8.elementsEqual(layout.drawnText.utf8))
        }
        #expect(system.cachedElisionCount == markers.count)
    }

    @Test func narrowEndClipsFirstGraphemeAndKeepsSingleCluster() throws {
        let system = TextSystem()
        let style = TextStyle(size: 20, wrap: .ellipsis, elide: .end)
        let name = "👩🏽‍🎤"
        let one = system.shape(text: name, style: style, maxWidth: 1, pixelScale: 2, emitGlyphs: false)
        #expect(one.elided == nil && one.drawnText == name)
        let two = system.shape(text: name + "!", style: style, maxWidth: 1, pixelScale: 2, emitGlyphs: false)
        #expect(two.drawnText == name + "…")
        #expect(two.elided?.head == name.utf8.count)
    }

    @Test(arguments: [false, true])
    func flattenedCutTracksFractionalWidthsAndOriginalBytes(native: Bool) throws {
        struct Label {
            var title: String
            var width: Float
        }
        let marker = MiddleTruncate.tail(5).ellipsis("...")
        let rt = Runtime(state: Label(title: "", width: 0), viewport: Vec2(760, 80), pixelScale: 1.8) { label, _ in
            col().wFull().child(
                text(label.title).key("file").w(label.width)
                    .truncateMiddleWith(marker).font(Self.style)
            )
        }
        let widths: [Float] = [108.375, 171.125, 171.125, 738.75, 108.375]
        for (index, width) in widths.enumerated() {
            let title = (index == 2 ? "e\u{301}" : "é") + Self.name
            let now = Double(index) * 2
            rt.update(at: now) { label, _ in label = Label(title: title, width: width) }
            if native { _ = rt.renderFrame(at: now) } else { _ = rt.frame(at: now) }
            let flat = try #require(rt.flatNodes.first { $0.key == "file" })
            let proposal = TextBoxGeometry.wrapWidth(flat.localRect.width, scale: rt.pixelScale)
            let reference = rt.textSystem.shape(
                text: title, style: flat.el.textStyle, maxWidth: proposal, pixelScale: rt.pixelScale,
                emitGlyphs: false, bypassCache: true
            )
            #expect((reference.elided == nil) == (index == 3))
            #expect(flat.elided == reference.elided)
            #expect(rt.element(byKey: "file")?.textCut == (reference.elided != nil))
        }
    }

    @Test func wrappingUsesChosenEndAndKeepsAuthoredSelection() throws {
        let options = MiddleTruncate.tail(5).ellipsis("..")
        let rt = Runtime<Void>(state: (), viewport: Vec2(180, 360), pixelScale: 2) { _, _ in
            col().w(120)
                .child(text(Self.name).key("end").font(Self.style).wFull().maxLines(2))
                .child(text(Self.name).key("mid").font(Self.style).wFull().maxLines(2).elideMiddleWith(options).selectable())
                .child(text(Self.name).key("head").font(Self.style).wFull().elideHead().maxLines(2))
                .child(text(Self.name).key("even").font(Self.style).wFull().maxLines(2).elideMiddle())
        }
        _ = rt.frame(at: 0)
        func shown(_ key: String) throws -> String {
            let node = try #require(rt.flatNodes.first(where: { $0.key == key }))
            let cut = try #require(node.elided)
            #expect(node.targetRect.height == 32)
            return cut.drawnString(from: Self.name)
        }
        let end = try shown("end")
        let middle = try shown("mid")
        let head = try shown("head")
        let even = try shown("even")
        #expect(end.hasSuffix("…"))
        #expect(middle.hasSuffix("...xlsx") && middle.first == "Q")
        #expect(head.hasPrefix("…") && head.hasSuffix(".xlsx"))
        #expect(even.hasSuffix(".xlsx") && even.first == "Q")
        let node = try #require(rt.flatNodes.first(where: { $0.key == "mid" }))
        let p = Vec2(node.targetRect.x + 8, node.targetRect.y + 8)
        rt.pointerMove(to: p, at: 0.1)
        rt.pointerDown(at: p, at: 0.1)
        rt.pointerUp(at: p, at: 0.1)
        _ = rt.frame(at: 0.2)
        _ = rt.keyDown(KeyEvent(key: .command("a"), mods: RuneTestKey.primaryMods()), at: 0.3)
        _ = rt.frame(at: 0.4)
        #expect(rt.selectedText() == Self.name)
    }
}
