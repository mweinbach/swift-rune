import Foundation
import Testing
@testable import Rune

@Suite("Sync 3086: Text, Edit, Image & Media Parity")
struct Sync3086TextEditMediaTests {

    // MARK: - 1. Edit: max_len (`ff7554370`, crates/rune-edit/src/max_len_tests.rs)

    private func typeScalars(_ edit: inout TextEdit, _ s: String) {
        for scalar in s.unicodeScalars {
            _ = edit.handleKey(KeyEvent(key: .text(String(scalar))))
        }
    }

    private func limitedField(_ text: String, _ maxLen: Int) -> TextEdit {
        var e = TextEdit(text)
        e.multiline = false
        e.setMaxLen(maxLen)
        return e
    }

    @Test("max_len: typing stops at the limit and a paste is cut to fit")
    func typingStopsAtTheLimitAndAPasteIsCutToFit() {
        var e = limitedField("ab", 4)
        typeScalars(&e, "cdef")
        #expect(e.text == "abcd", "typing past four characters does nothing")

        var p = limitedField("ab", 4)
        p.paste("cdef")
        #expect(p.text == "abcd", "a paste is cut to what fits")
        #expect(p.cursor == 4, "caret sits after the pasted slice")
    }

    @Test("max_len: replacing a selection makes room")
    func aSelectionReplacedMakesRoom() {
        var e = limitedField("abcd", 4)
        e.setSelection(anchor: 1, focus: 3)
        e.paste("WXYZ")
        #expect(e.text == "aWXd", "the two selected characters' room, no more")
    }

    @Test("max_len: cut keeps graphemes whole and counts Unicode scalars, not bytes")
    func aCutKeepsGraphemesWholeAndCountsCharactersNotBytes() {
        // "e\u{0301}" is one extended grapheme cluster of two Unicode scalars: fits whole or not at all.
        var e = limitedField("ab", 3)
        e.paste("e\u{0301}x")
        #expect(e.text == "ab", "two characters don't fit in one")

        var umlaut = limitedField("ä", 3)
        umlaut.paste("öüß")
        #expect(umlaut.text == "äöü", "three characters, six UTF-8 bytes")
    }

    @Test("max_len: IME preedit shows in full and only its commit is cut")
    func aCompositionShowsInFullAndOnlyItsCommitIsCut() {
        var e = limitedField("ab", 3)
        e.setPreedit("かな", cursor: nil)
        #expect(e.preedit?.text == "かな", "composition is not cut while composing")
        e.commitPreedit("かな")
        #expect(e.text == "abか")
    }

    @Test("max_len: rich paste takes plain text cut to fit and unlimited edits stay unchanged")
    func richPasteTakesThePlainTextCutToFitAndNoLimitChangesNothing() {
        var e = limitedField("", 3)
        e.isRichEnabled = true
        e.pasteHTML("<b>bold</b>", plain: "bold")
        #expect(e.text == "bol")
        #expect(e.richMarks.isEmpty)

        var unlimited = TextEdit("ab")
        unlimited.paste("cdef")
        #expect(unlimited.text == "abcdef")
    }

    @Test("max_len: text that does not fit at all leaves an active selection alone")
    func textThatDoesNotFitAtAllLeavesASelectionAlone() {
        // Text set longer than the limit: typing over a selection would still exceed the limit.
        var e = limitedField("abcdef", 4)
        e.setSelection(anchor: 2, focus: 3)
        typeScalars(&e, "x")
        #expect(e.text == "abcdef", "typing that can't go in doesn't delete the selection")

        // A 2-scalar grapheme over a 1-scalar selection in a full field.
        var g = limitedField("abcd", 4)
        g.setSelection(anchor: 1, focus: 2)
        g.paste("e\u{0301}x")
        #expect(g.text == "abcd", "paste cut to nothing doesn't delete the selection")

        // Deleting a selection with Backspace still deletes it.
        var d = limitedField("abcdef", 4)
        d.setSelection(anchor: 2, focus: 3)
        _ = d.handleKey(KeyEvent(key: .backspace))
        #expect(d.text == "abdef")
    }

    // MARK: - 2. Edit: Browser KeyPlatform Detection & Helper Cleanup (`0e90ba8cf`, `b765b9ad2`)

    @Test("KeyPlatform.fromBrowserPlatform detects Windows, Mac, and Linux with userAgentData precedence")
    func browserPlatformDetectsWindowsMacAndLinuxWithUADPrecedence() {
        let cases: [(String?, String?, KeyPlatform)] = [
            // Windows
            ("Windows", "Win32", .windows),
            ("Windows", nil, .windows),
            ("windows", "Linux x86_64", .windows),
            (nil, "Win32", .windows),
            (nil, "Win64", .windows),
            (nil, "WinCE", .windows),
            ("", "Win32", .windows),
            ("   ", "Win32", .windows),
            ("Unknown", "Win32", .windows),
            // Apple
            ("macOS", "MacIntel", .mac),
            ("iOS", nil, .mac),
            (nil, "MacIntel", .mac),
            (nil, "MacPPC", .mac),
            (nil, "Mac68K", .mac),
            (nil, "iPhone", .mac),
            (nil, "iPad", .mac),
            (nil, "iPod", .mac),
            ("", "MacIntel", .mac),
            ("Unknown", "iPhone", .mac),
            // Linux and other non-Apple, non-Windows platforms
            ("Linux", "Linux x86_64", .linux),
            ("Linux", "Win32", .linux),
            ("Android", "Linux armv8l", .linux),
            ("Chrome OS", "Linux x86_64", .linux),
            (nil, "Linux x86_64", .linux),
            (nil, "FreeBSD amd64", .linux),
            (nil, "Darwin", .linux),
            (nil, "日本語", .linux),
            (nil, "", .linux),
            (nil, nil, .linux),
        ]
        for (uad, nav, expected) in cases {
            #expect(
                KeyPlatform.fromBrowserPlatform(userAgentDataPlatform: uad, navigatorPlatform: nav) == expected,
                "userAgentData=\(String(describing: uad)), platform=\(String(describing: nav))"
            )
        }
    }

    @Test("TextEdit.setCaret delegates to setSelection and overlapping link/color marks normalize cleanly")
    func setCaretAndRichMarkScratchReuse() {
        var e = TextEdit("hello world")
        e.isRichEnabled = true
        e.allowColor = true
        e.setSelection(anchor: 0, focus: 5)
        e.setCaret(6)
        #expect(e.anchor == 6 && e.cursor == 6)
        e.setSelection(anchor: 0, focus: 11)
        e.setLink("https://a.example")
        e.setSelection(anchor: 3, focus: 8)
        e.setLink("https://b.example")
        #expect(e.richMarks.count == 3)
    }

    // MARK: - 3. Text: CJK Loaded-System-Font Coverage Skip (`60ee12143`)

    @Test("CJK covered by a loaded system font skips platform fallback lookup while uncovered scalar is asked once")
    func cjkCoveredByALoadedSystemFontIsNotLookedUpAgain() {
        let ts = TextSystem()
        let text = "日本語の中"
        ts.registerLoadedSystemCJK(
            familyID: 42,
            coveredScalars: Set(["日", "本", "語"].compactMap(\.unicodeScalars.first))
        )
        let locale = TextLanguageRegistry.effectiveLanguageTag(for: text, chosen: ts.language)
        ts.markCJKLocaleLoaded(locale)
        _ = ts.shape(text: text, style: TextStyle(size: 16.0, weight: 400.0), maxWidth: nil, pixelScale: 1.0, emitGlyphs: false)
        let asked = ts.cjkFallbackAsked
        for ch: Unicode.Scalar in ["日", "本", "語"].compactMap(\.unicodeScalars.first) {
            #expect(!asked.contains(ch), "\(ch) is covered by a loaded system CJK font: \(asked)")
        }
        #expect(asked.contains("中".unicodeScalars.first!), "'中' is uncovered and must be asked once: \(asked)")
    }

    @Test("SystemFontFallbackRules.scriptTags deduplicates non-Common/Inherited ISO 15924 script tags")
    func scriptTagsDeduplicatesDistinctScripts() {
        let scalars = Array("A1 日本語 中 αβ!".unicodeScalars)
        let tags = SystemFontFallbackRules.scriptTags(for: scalars)
        #expect(tags == ["Latn", "Hani", "Grek"])
    }

    // MARK: - 4. Text: trailingOnLastLine (`53f8eada8`)

    @Test("TrailingLastLineLayout fits, wraps, aligns, clamps, and handles RTL")
    func trailingOnLastLinePlacement() {
        let ts = TextSystem()
        let style = TextStyle(size: 14.0, weight: 400.0, lineHeight: 20.0, align: .leading, wrap: .wrap)
        let text = "Short chat message"
        let shaped = ts.shape(text: text, style: style, maxWidth: 300.0, pixelScale: 2.0, emitGlyphs: false)
        let child = Vec2(42.0, 14.0)

        // Wide container: fits on the last line, right-aligned at container edge, bottom-aligned to line.
        let fit = TrailingLastLineLayout.compute(
            shaped: shaped, style: style, nodeFlow: .ltr, content: text,
            gap: 8.0, childSize: child, containerWidth: 300.0, scale: 2.0
        )
        #expect(fit.onLastLine)
        #expect(abs(fit.x - (300.0 - 42.0)) < 0.01)
        #expect(fit.y >= 0 && fit.y <= shaped.size.y)
        #expect(abs(fit.totalHeight - shaped.size.y) < 0.01)

        // Narrow container: does not fit on the last line -> moves below text.
        let narrowW = max(10.0, shaped.size.x + 10.0)
        let wrapped = TrailingLastLineLayout.compute(
            shaped: shaped, style: style, nodeFlow: .ltr, content: text,
            gap: 8.0, childSize: child, containerWidth: narrowW, scale: 2.0
        )
        #expect(!wrapped.onLastLine)
        #expect(abs(wrapped.y - shaped.size.y) < 0.01)
        #expect(abs(wrapped.totalHeight - (shaped.size.y + child.y)) < 0.01)
        #expect(abs(wrapped.x - max(0, narrowW - child.x)) < 0.01)

        // End-aligned text always places the trailing child below.
        var endStyle = style
        endStyle.align = .trailing
        let endPlaced = TrailingLastLineLayout.compute(
            shaped: shaped, style: endStyle, nodeFlow: .ltr, content: text,
            gap: 8.0, childSize: child, containerWidth: 300.0, scale: 2.0
        )
        #expect(!endPlaced.onLastLine)

        // Center-aligned text checks symmetric right edge and minWidth = lastLineW + 2*(gap + childW).
        var centerStyle = style
        centerStyle.align = .center
        let centerShaped = ts.shape(text: text, style: centerStyle, maxWidth: 400.0, pixelScale: 1.0, emitGlyphs: false)
        let centerUnconstrained = TrailingLastLineLayout.compute(
            shaped: centerShaped, style: centerStyle, nodeFlow: .ltr, content: text,
            gap: 8.0, childSize: child, containerWidth: nil, scale: 1.0
        )
        #expect(centerUnconstrained.onLastLine)
        #expect(centerUnconstrained.minWidth > centerShaped.size.x + child.x + 8.0)

        // RTL forces trailing child below at x = 0.
        let rtlPlaced = TrailingLastLineLayout.compute(
            shaped: shaped, style: style, nodeFlow: .rtl, content: text,
            gap: 8.0, childSize: child, containerWidth: 300.0, scale: 2.0
        )
        #expect(!rtlPlaced.onLastLine)
        #expect(rtlPlaced.x == 0)
    }

    // MARK: - 5. Text: Preserve Inline Images, Pills & Span Boxes Across Truncation/Clamping (`99e3b6c4a`)

    @Test("layoutCutRich and layoutCutLiveRich preserve replaced inline images and padded span boxes")
    func layoutCutRichPreservesPillsInlineImagesAndPaddedSpanBoxes() {
        let ts = TextSystem()
        let style = TextStyle(size: 14.0, weight: 400.0, lineHeight: 20.0)
        let scale: Float = 2.0
        let cut = "so $e^x$ grows…"
        let dummyPx = Pixels()
        dummyPx.set(width: 1, height: 1, rgba: [255, 0, 0, 255])
        let imgPill = PillChip(
            3..<8,
            isBare: true,
            inlineImage: InlineImage(pixels: dummyPx, width: 22.0, ascent: 9.0, descent: 0.5, rise: 0.0, bleed: 0.0)
        )
        let pills = [imgPill]
        let padded = [
            SpanBoxRun(start: 9, end: 14, style: SpanBox().bg(.white).padX(6.0)),
        ]

        let cutPlain = ts.layoutCutRich(
            text: cut, pills: [], spanBoxes: [], style: style, maxWidth: nil, pixelScale: scale, emitGlyphs: true, cache: true
        )
        let cutRich = ts.layoutCutRich(
            text: cut, pills: pills, spanBoxes: padded, style: style, maxWidth: nil, pixelScale: scale, emitGlyphs: true, cache: true
        )
        let cutLive = ts.layoutCutLiveRich(
            text: cut, pills: pills, spanBoxes: padded, style: style, maxWidth: nil, pixelScale: scale, emitGlyphs: true
        )
        let cutNoPad = ts.layoutCutRich(
            text: cut, pills: pills, spanBoxes: [], style: style, maxWidth: nil, pixelScale: scale, emitGlyphs: true, cache: true
        )

        for (name, box) in [("cached", cutRich), ("live", cutLive)] {
            let icons = box.shaped.inlineIcons
            #expect(icons.count == 1, "\(name): inline image must survive layoutCutRich")
            #expect(icons.first?.pillIndex == 0)
            if let rect = icons.first?.rect {
                #expect(abs(rect.z * scale - 44.0) < 0.5, "\(name): image width \(rect.z * scale) != 44px")
            }
            // Replaced bytes 3..<8 must emit zero visible glyphs.
            let replacedGlyphs = box.shaped.glyphs.filter { $0.utf8Offset >= 3 && $0.utf8Offset < 8 }
            #expect(replacedGlyphs.isEmpty, "\(name): replaced bytes 3..<8 must draw no glyphs")
            // Padded SpanBox adds 12pt * 2 = 24px of spacer boxes.
            #expect(abs(box.shaped.spanBoxPaddingWidthPx - 24.0) < 0.5, "\(name): span box pad width \(box.shaped.spanBoxPaddingWidthPx) != 24px")
        }

        #expect(cutPlain.shaped.inlineIcons.isEmpty)
        let widthDeltaPx = (cutRich.shaped.size.x - cutNoPad.shaped.size.x) * scale
        #expect(abs(widthDeltaPx - 24.0) < 1.5, "span box padding must add ~24px: delta=\(widthDeltaPx)")
    }

    @Test("TextElision cutBounds, pills, spanBoxes, and truncation keep pills and inline images whole")
    func elisionPreservesWholePillsAndRemapsSpanBoxes() {
        let content = "hello $e^x$ world"
        let dummyPx = Pixels()
        dummyPx.set(width: 1, height: 1, rgba: [255, 0, 0, 255])
        let pill = PillChip(
            6..<11,
            isBare: true,
            inlineImage: InlineImage(pixels: dummyPx, width: 24.0, ascent: 10.0, descent: 1.0)
        )
        let bounds = TextElision.cutBounds(in: content, start: 0, end: content.utf8.count, pills: [pill])
        // Interior bytes 7, 8, 9, 10 of the pill must be omitted from cutBounds.
        for interior in 7..<11 {
            #expect(!bounds.contains(interior), "cutBounds must omit interior pill byte \(interior)")
        }
        #expect(bounds.contains(6) && bounds.contains(11))
        #expect(TextElision.hasPillOverlap([pill], 5, 7))
        #expect(!TextElision.hasPillOverlap([pill], 0, 6))
        #expect(TextElision.pillStartBefore([pill], at: 8) == 6)
        #expect(TextElision.pillEndAfter([pill], at: 8, len: content.utf8.count) == 11)

        // Pill wholly before cut is kept; pill straddling cut is dropped; pill after tail shifts.
        let elisionKeep = TextElision(head: 11, tail: content.utf8.count)
        #expect(elisionKeep.pills([pill]).map(\.range) == [6..<11])

        let elisionStraddle = TextElision(head: 8, tail: content.utf8.count)
        #expect(elisionStraddle.pills([pill]).isEmpty)

        let elisionHead = TextElision(head: 0, tail: 6)
        let shifted = elisionHead.pills([pill])
        #expect(shifted.count == 1)
        #expect(shifted[0].range == (3..<8)) // "…" is 3 UTF-8 bytes

        // SpanBoxRun and noWrapRanges remap cleanly across cuts.
        let sbs = [SpanBoxRun(start: 0, end: 5, style: SpanBox().bg(.white).padX(4.0))]
        #expect(elisionKeep.spanBoxes(sbs).first?.start == 0)
        #expect(elisionKeep.spanBoxes(sbs).first?.end == 5)
        #expect(elisionHead.noWrapRanges([6..<11]) == [3..<8])

        // End-to-end truncation via TextSystem keeps inline image when it fits and drops it whole otherwise.
        let ts = TextSystem()
        var style = TextStyle(size: 14.0, weight: 400.0, lineHeight: 20.0, wrap: .ellipsis)
        style.elide = .end
        let full = ts.shape(text: content, pills: [pill], style: TextStyle(size: 14.0, weight: 400.0, lineHeight: 20.0), maxWidth: nil, pixelScale: 1.0, emitGlyphs: false)
        let cut = ts.shape(text: content, pills: [pill], style: style, maxWidth: full.size.x * 0.72, pixelScale: 1.0, emitGlyphs: false)
        #expect(cut.wasTruncated)
        #expect(cut.inlineIcons.count == 1, "whole inline image before ellipsis must survive truncation")
    }

    // MARK: - 6. Text: noWrapRanges (`27807fd84`, crates/rune-text/src/layout/line_break_tests.rs)

    private func lineSlices(_ shaped: ShapedText, in content: String) -> [String] {
        let utf8 = content.utf8
        return (0..<shaped.lineCount).map { i in
            let r = shaped.lineUTF8Range(at: i)
            let lo = utf8.index(utf8.startIndex, offsetBy: min(max(0, r.lowerBound), utf8.count))
            let hi = utf8.index(utf8.startIndex, offsetBy: min(max(r.lowerBound, r.upperBound), utf8.count))
            return String(content[lo..<hi])
        }
    }

    @Test("noWrapRange keeps suffix unit together and preserves outer breaks")
    func noWrapRangeKeepsSuffixUnitTogetherAndPreservesOuterBreaks() {
        let ts = TextSystem()
        let baseStyle = TextStyle(size: 14.0, weight: 400.0, lineHeight: 20.0, wrap: .wrap)
        let content = "A long paragraph with enough words before (Edit description)"
        let parensStart = content.utf8.distance(from: content.startIndex, to: content.range(of: "(Edit")!.lowerBound)
        let parens = parensStart..<content.utf8.count
        let withSpace = (parensStart - 1)..<content.utf8.count

        let fitEdit = ts.measure("A long paragraph with enough words before (Edit", style: baseStyle, maxWidth: nil, pixelScale: 1.0).x
        let fitAll = ts.measure(content, style: baseStyle, maxWidth: nil, pixelScale: 1.0).x
        let maxW = ((fitEdit + fitAll) * 0.5).rounded(.up)

        // Baseline without noWrapRanges splits "(Edit" and "description)".
        let baseline = ts.shape(text: content, style: baseStyle, maxWidth: maxW, pixelScale: 1.0, emitGlyphs: false)
        let baseLines = lineSlices(baseline, in: content)
        #expect(baseLines.count >= 2 && baseLines[0].contains("(Edit"), "baseline should split inside suffix: \(baseLines)")

        // With noWrapRange over "(Edit description)", break before start applies and whole range moves to line 1.
        let laid1 = ts.shape(text: content, style: baseStyle.noWrapRange(parens), maxWidth: maxW, pixelScale: 1.0, emitGlyphs: false)
        let lines1 = lineSlices(laid1, in: content)
        #expect(lines1.count == 2, "expected 2 lines: \(lines1)")
        #expect(lines1[1] == "(Edit description)", "whole suffix should move to next line: \(lines1)")
        #expect(!lines1[0].contains("(Edit"), "line 0 must break before range: \(lines1)")

        // With noWrapRange over " (Edit description)" (leading space inside range), zero break falls strictly inside.
        let laid2 = ts.shape(text: content, style: baseStyle.noWrapRange(withSpace), maxWidth: maxW, pixelScale: 1.0, emitGlyphs: false)
        let lines2 = lineSlices(laid2, in: content)
        #expect(lines2.count >= 2, "expected wrapping: \(lines2)")
        #expect(lines2.contains(where: { $0.contains(" (Edit description)") }), "leading-space noWrapRange must never split internally: \(lines2)")

        // Break AFTER end remains active, including right after a hyphen at range.upperBound.
        let trailing = "alpha beta-gamma delta"
        let headEnd = "alpha beta-".utf8.count
        let headW = ts.measure("alpha beta-", style: baseStyle, maxWidth: nil, pixelScale: 1.0).x + 2.0
        let laidT = ts.shape(text: trailing, style: baseStyle.noWrapRange(0..<headEnd), maxWidth: headW, pixelScale: 1.0, emitGlyphs: false)
        let linesT = lineSlices(laidT, in: trailing)
        #expect(linesT.first == "alpha beta-", "break right after hyphen at range.end must remain active: \(linesT)")
        #expect(linesT.count >= 2 && linesT[1].hasPrefix("gamma"), "\(linesT)")
    }

    @Test("noWrapRange overflows cleanly when wider than container and honors explicit newlines")
    func noWrapRangeOverflowsCleanlyAndHonorsExplicitNewlines() {
        let ts = TextSystem()
        let baseStyle = TextStyle(size: 14.0, weight: 400.0, lineHeight: 20.0, wrap: .wrap)

        // Wider than container stays on one line even under wrapAnywhere.
        let wide = "Unbreakable multi word suffix phrase"
        let fullW = ts.measure(wide, style: baseStyle, maxWidth: nil, pixelScale: 1.0).x
        let styleWide = baseStyle.wrapAnywhere(true).noWrapRange(0..<wide.utf8.count)
        let laid = ts.shape(text: wide, style: styleWide, maxWidth: 40.0, pixelScale: 1.0, emitGlyphs: false)
        #expect(laid.lineCount == 1, "oversized no-wrap range must stay on one line and overflow cleanly")
        #expect(laid.size.x >= fullW - 1.0)

        // Explicit hard newlines inside a no-wrap range still break lines while suppressing soft breaks.
        let multi = "first line here\nsecond line here"
        let laidNL = ts.shape(text: multi, style: baseStyle.noWrapRange(0..<multi.utf8.count), maxWidth: 40.0, pixelScale: 1.0, emitGlyphs: false)
        let linesNL = lineSlices(laidNL, in: multi)
        #expect(linesNL.count == 2)
        #expect(linesNL[0].trimmingCharacters(in: .newlines) == "first line here")
        #expect(linesNL[1] == "second line here")
    }

    @Test("noWrapRange handles overlapping, adjacent, out-of-bounds, and mid-UTF-8 ranges")
    func noWrapRangeHandlesOverlappingAdjacentAndHostileRanges() {
        let ts = TextSystem()
        let baseStyle = TextStyle(size: 14.0, weight: 400.0, lineHeight: 20.0, wrap: .wrap)

        // Overlapping ranges merge into one unbroken span.
        let text = "one two three four"
        let laidOv = ts.shape(
            text: text,
            style: baseStyle.noWrapRanges([0..<11, 4..<text.utf8.count]),
            maxWidth: 40.0, pixelScale: 1.0, emitGlyphs: false
        )
        #expect(laidOv.lineCount == 1, "overlapping ranges should merge across the full string")

        // Touching adjacent ranges stay breakable at their seam.
        let split = "one two ".utf8.count
        let firstW = ts.measure("one two", style: baseStyle, maxWidth: nil, pixelScale: 1.0).x + 2.0
        let laidAdj = ts.shape(
            text: text,
            style: baseStyle.noWrapRanges([0..<split, split..<text.utf8.count]),
            maxWidth: firstW, pixelScale: 1.0, emitGlyphs: false
        )
        let linesAdj = lineSlices(laidAdj, in: text)
        #expect(linesAdj == ["one two ", "three four"], "touching adjacent ranges must allow break at seam: \(linesAdj)")

        // Hostile empty, mid-UTF-8-boundary, and out-of-bounds ranges never trap.
        let utf8Text = "caf\u{00e9} \u{1f680} rocket launch"
        #expect(!InlineIconLayout.isUTF8Boundary(4, in: utf8Text))
        #expect(!InlineIconLayout.isUTF8Boundary(7, in: utf8Text))
        let launchStart = utf8Text.utf8.distance(from: utf8Text.startIndex, to: utf8Text.range(of: "rocket")!.lowerBound)
        let hostile: [Range<Int>] = [
            5..<5,
            4..<10,
            0..<7,
            500..<600,
            launchStart..<9999,
        ]
        let laidH = ts.shape(text: utf8Text, style: baseStyle.noWrapRanges(hostile), maxWidth: 60.0, pixelScale: 1.0, emitGlyphs: false)
        let linesH = lineSlices(laidH, in: utf8Text)
        #expect(linesH.contains(where: { $0.contains("rocket launch") }), "valid clamped range survives hostile neighbors: \(linesH)")
    }

    @Test("noWrapRange cache key, rebreak without reshaping, pretty wrap, layoutCutRich, and ParagraphLayout")
    func noWrapRangeCacheKeyRebreakPrettyParagraphsAndLayoutCutRich() {
        let ts = TextSystem()
        let baseStyle = TextStyle(size: 14.0, weight: 400.0, lineHeight: 20.0, wrap: .wrap)
        let content = "A long paragraph with enough words before (Edit description)"
        let suffixStart = content.utf8.distance(from: content.startIndex, to: content.range(of: "(Edit")!.lowerBound)
        let suffix = suffixStart..<content.utf8.count

        let baseHash: UInt64 = 0x1234_5678_9ABC_DEF0
        #expect(TextNoWrap.mixNoWrapRanges(key: baseHash, ranges: []) == baseHash)
        #expect(TextNoWrap.mixNoWrapRanges(key: baseHash, ranges: [suffix]) != baseHash)

        // Rebreaking across widths reuses the shaped layout without reshaping while keeping the range whole.
        let fitEdit = ts.measure("A long paragraph with enough words before (Edit", style: baseStyle, maxWidth: nil, pixelScale: 1.0).x
        let fitAll = ts.measure(content, style: baseStyle, maxWidth: nil, pixelScale: 1.0).x
        let midW = ((fitEdit + fitAll) * 0.5).rounded(.up)

        let styleNW = baseStyle.noWrapRange(suffix)
        let beforeShapes = ts.shapedCount
        let wide = ts.layoutKeyed(text: content, style: styleNW, maxWidth: fitAll + 20.0, pixelScale: 1.0, emitGlyphs: false, pretty: true)
        #expect(wide.shaped.lineCount == 1)
        let narrow = ts.layoutKeyed(text: content, style: styleNW, maxWidth: midW, pixelScale: 1.0, emitGlyphs: false, pretty: true)
        #expect(ts.shapedCount - beforeShapes == 1, "rebreaking with noWrapRanges must not reshape")
        let narrowLines = lineSlices(narrow.shaped, in: content)
        #expect(narrowLines.contains(where: { $0.contains("(Edit description)") }), "pretty rebreak must not split inside noWrapRange: \(narrowLines)")

        // layoutCutRich preserves remapped noWrapRanges across cuts.
        let cut = "A long paragraph … (Edit description)"
        let cutStart = cut.utf8.distance(from: cut.startIndex, to: cut.range(of: "(Edit")!.lowerBound)
        let cutEditW = ts.measure("A long paragraph … (Edit", style: baseStyle, maxWidth: nil, pixelScale: 1.0).x
        let cutAllW = ts.measure(cut, style: baseStyle, maxWidth: nil, pixelScale: 1.0).x
        let cutW = ((cutEditW + cutAllW) * 0.5).rounded(.up)
        let cutLaid = ts.layoutCutRich(
            text: cut,
            noWrapRanges: [cutStart..<cut.utf8.count],
            style: baseStyle,
            maxWidth: cutW,
            pixelScale: 1.0
        )
        let cutLines = lineSlices(cutLaid.shaped, in: cut)
        #expect(cutLines.contains(where: { $0.contains("(Edit description)") }), "layoutCutRich must keep noWrapRange unbroken: \(cutLines)")

        // ParagraphLayout preserves per-paragraph noWrapRanges.
        let paraText = "First paragraph\n\(content)"
        let offset = "First paragraph\n".utf8.count
        let paraStyle = baseStyle.noWrapRange((offset + suffix.lowerBound)..<(offset + suffix.upperBound))
        let req = ParagraphRequest(field: 99, forced: .ltr, startFlow: .ltr, byLine: false)
        let pl = ts.layoutParagraphs(text: paraText, style: paraStyle, maxWidth: midW, pixelScale: 1.0, request: req)
        #expect(pl.paragraphs.count == 2)
        let p1Lines = lineSlices(pl.paragraphs[1].layout.shaped, in: content)
        #expect(p1Lines.contains(where: { $0.contains("(Edit description)") }), "ParagraphLayout must preserve noWrapRanges on paragraph 1: \(p1Lines)")
    }

    // MARK: - 7. Text: MaskCache Budget, Bounded Caches & Line Helpers (`b765b9ad2`)

    @Test("MaskCache counts table entry bytes toward snapshot budget while preserving verticalLcd and displayProfileBits")
    func blankEntriesCountTowardMaskCacheSnapshotBudget() throws {
        let items: [MaskCache.SnapshotEntry] = (0..<25_000 as Range<UInt32>).map { i in
            let key = MaskCache.StableKey(
                font: MaskCache.iconFont,
                index: 0,
                glyph: i,
                size: 16,
                // Stable icon keys store the glyph in the high half of the ID.
                coords: (UInt64(i) << 32) | UInt64(i)
            )
            return MaskCache.SnapshotEntry(key: key, width: 0, height: 0, left: 0, top: 0, bytes: [])
        }
        let encoded = MaskCache.encode(stamp: 11, items: items)
        let headerBytes = MaskCache.magic.count + 16
        #expect(
            encoded.count <= headerBytes + MaskCache.budget,
            "blank entries pushed encoded snapshot (\(encoded.count)) past header + BUDGET (\(headerBytes + MaskCache.budget))"
        )
        let cache = try #require(MaskCache.decode(encoded, stamp: 11))
        #expect(cache.count == MaskCache.budget / MaskCache.entryBytes)

        // Confirm local subpixel/OLED fields (`verticalLcd`, `displayProfileBits`) remain intact.
        let vlcdKey = MaskCache.StableKey(font: 0xAA, glyph: 7, size: 160, displayProfileBits: 0x0208)
        let vlcdEntry = try #require(MaskCache.SnapshotEntry.verticalLCD(
            key: vlcdKey, logicalWidth: 2, logicalHeight: 2, left: 0, top: 0,
            bytes: [UInt8](repeating: 128, count: 2 * 2 * 3)
        ))
        let roundTrip = try #require(MaskCache.decode(MaskCache.encode(stamp: 11, items: [vlcdEntry]), stamp: 11))
        #expect(roundTrip.entries[vlcdKey]?.verticalLcd == true)
    }

    @Test("ASCII line cache stays bounded at 512 and trims > 64 at rest while keeping small sets warm")
    func asciiLineCacheStaysBoundedAndTrimsAtRest() {
        let ts = TextSystem()
        // Small active style counts stay warm across rest.
        for i in 0..<10 {
            _ = ts.asciiLine(style: TextStyle(size: 12.0 + Float(i) * 0.25, weight: 400.0), scale: 1.0)
        }
        #expect(ts.cachedAsciiLineCount == 10)
        ts.rest()
        #expect(ts.cachedAsciiLineCount == 10, "small ascii cache stays warm across rest")

        // Sweeping past 512 distinct styles caps the table instead of growing without bound.
        for i in 0..<520 {
            _ = ts.asciiLine(
                style: TextStyle(size: 10.0 + Float(i) * 0.125, weight: 400.0, wrapAnywhere: i % 2 == 0),
                scale: 1.0
            )
            #expect(ts.cachedAsciiLineCount <= 512, "ascii cache exceeded cap: \(ts.cachedAsciiLineCount)")
        }

        // Grow above 64 entries, then verify rest clears and shrinks the dictionary.
        for i in 0..<100 {
            _ = ts.asciiLine(style: TextStyle(size: 20.0 + Float(i) * 0.125, weight: 500.0), scale: 1.0)
        }
        #expect(ts.cachedAsciiLineCount > 64)
        ts.rest()
        #expect(ts.cachedAsciiLineCount == 0, "rest clears oversized ascii cache")
        #expect(ts.cachedAsciiLineCapacity <= 64, "ascii dictionary shrank: \(ts.cachedAsciiLineCapacity)")
    }

    @Test("primaryTraks and primaryAxes stay bounded at 256 and trim > 64 at rest")
    func primaryTraksAndAxesStayBoundedAndTrimAtRest() {
        let ts = TextSystem()
        for i in 0..<12 {
            let w = 300.0 + Float(i) * 25.0
            _ = ts.primaryTrak(family: .systemUI, weight: w, italic: false)
            _ = ts.primaryVariationAxes(family: .systemUI, weight: w, italic: false)
        }
        #expect(ts.cachedPrimaryTrakCount == 12)
        #expect(ts.cachedPrimaryAxesCount == 12)
        ts.rest()
        #expect(ts.cachedPrimaryTrakCount == 12)
        #expect(ts.cachedPrimaryAxesCount == 12)

        for i in 0..<300 {
            let w = 300.0 + Float(i) * 1.1
            _ = ts.primaryTrak(family: .systemUI, weight: w, italic: false)
            _ = ts.primaryVariationAxes(family: .systemUI, weight: w, italic: false)
            #expect(ts.cachedPrimaryTrakCount <= 256)
            #expect(ts.cachedPrimaryAxesCount <= 256)
        }

        for i in 0..<100 {
            let w = 100.0 + Float(i) * 2.5
            _ = ts.primaryTrak(family: .systemUI, weight: w, italic: true)
            _ = ts.primaryVariationAxes(family: .systemUI, weight: w, italic: true)
        }
        #expect(ts.cachedPrimaryTrakCount > 64)
        #expect(ts.cachedPrimaryAxesCount > 64)
        ts.rest()
        #expect(ts.cachedPrimaryTrakCount == 0)
        #expect(ts.cachedPrimaryAxesCount == 0)
        #expect(ts.cachedPrimaryTrakCapacity <= 64)
        #expect(ts.cachedPrimaryAxesCapacity <= 64)
    }

    @Test("TextLineMetrics.lineHeightLag and TextRasterWindow.firstLineInBand match upstream formulas")
    func lineHeightLagAndFirstLineInBand() {
        let single = TextLineMetrics.lineHeightLag(
            lineHeightPx: 40.0, lineAdvancePx: 100.0, hangingAdvancePx: 0.0, widthPx: 200.0, scale: 2.0, multi: false
        )
        let multi = TextLineMetrics.lineHeightLag(
            lineHeightPx: 40.0, lineAdvancePx: 100.0, hangingAdvancePx: 0.0, widthPx: 200.0, scale: 2.0, multi: true
        )
        #expect(abs(single - (20.0 * 0.52 * 0.5 * 64.0).rounded() / 64.0) < 1e-6)
        #expect(abs(multi - (20.0 * 0.82 * 0.5 * 64.0).rounded() / 64.0) < 1e-6)
        #expect(single == TextLineMetrics.streamHeightLag(
            lineCount: 1, lineHeightPx: 40.0, lineAdvancePx: 100.0, hangingAdvancePx: 0.0, widthPx: 200.0, scale: 2.0
        ))

        let ts = TextSystem()
        let shaped = ts.shape(
            text: "line0\nline1\nline2\nline3",
            style: TextStyle(size: 14.0, lineHeight: 20.0),
            maxWidth: nil, pixelScale: 1.0, emitGlyphs: false
        )
        #expect(TextRasterWindow.firstLineInBand(in: shaped, bandStart: 0) == 0)
        #expect(TextRasterWindow.firstLineInBand(in: shaped, bandStart: 45) == 2)
    }

    // MARK: - 8. Image: WebCodecs ImageDecoder Animation Helpers & Unlocked Waker (`25ba6d944`, `f73a2eaa6`)

    private func riffWebPTest(_ chunks: [(String, [UInt8])]) -> Data {
        var body: [UInt8] = Array("WEBP".utf8)
        for (fourcc, payload) in chunks {
            body.append(contentsOf: fourcc.utf8)
            var len = UInt32(payload.count).littleEndian
            withUnsafeBytes(of: &len) { body.append(contentsOf: $0) }
            body.append(contentsOf: payload)
            if payload.count & 1 == 1 { body.append(0) }
        }
        var out: [UInt8] = Array("RIFF".utf8)
        var bodyLen = UInt32(body.count).littleEndian
        withUnsafeBytes(of: &bodyLen) { out.append(contentsOf: $0) }
        out.append(contentsOf: body)
        return Data(out)
    }

    private func pngWithAcTL(numFrames: UInt32) -> Data {
        var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        func pushChunk(_ kind: String, _ body: [UInt8]) {
            var len = UInt32(body.count).bigEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(contentsOf: kind.utf8)
            out.append(contentsOf: body)
            out.append(contentsOf: [0, 0, 0, 0])
        }
        pushChunk("IHDR", [UInt8](repeating: 0, count: 13))
        var actl: [UInt8] = []
        var nf = numFrames.bigEndian
        withUnsafeBytes(of: &nf) { actl.append(contentsOf: $0) }
        actl.append(contentsOf: [0, 0, 0, 0])
        pushChunk("acTL", actl)
        pushChunk("IDAT", [])
        pushChunk("IEND", [])
        return Data(out)
    }

    @Test("WebAnimatedImage.animatedMime sniffs GIF, animated WebP, and APNG only")
    func animatedMimeSniffsGifAnimatedWebpAndApngOnly() {
        #expect(WebAnimatedImage.animatedMime(Data([0x47, 0x49, 0x46, 0x38, 0x37, 0x61, 2, 0, 2, 0])) == "image/gif")
        #expect(WebAnimatedImage.animatedMime(Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 2, 0, 2, 0])) == "image/gif")

        var vp8xAnim = [UInt8](repeating: 0, count: 10)
        vp8xAnim[0] = 0x02
        #expect(WebAnimatedImage.animatedMime(riffWebPTest([("VP8X", vp8xAnim)])) == "image/webp")

        var vp8xStill = [UInt8](repeating: 0, count: 10)
        vp8xStill[0] = 0x10
        #expect(WebAnimatedImage.animatedMime(riffWebPTest([("VP8X", vp8xStill)])) == nil)
        #expect(WebAnimatedImage.animatedMime(riffWebPTest([("VP8L", [0x2f, 0, 0, 0, 0])])) == nil)

        #expect(WebAnimatedImage.animatedMime(pngWithAcTL(numFrames: 2)) == "image/png")
        #expect(WebAnimatedImage.animatedMime(pngWithAcTL(numFrames: 1)) == nil)

        // Non-animated / still formats return nil.
        #expect(WebAnimatedImage.animatedMime(Data([0xFF, 0xD8, 0xFF, 0xE0])) == nil) // JPEG
        #expect(WebAnimatedImage.animatedMime(Data("BM\0\0\0\0".utf8)) == nil) // BMP
        #expect(WebAnimatedImage.animatedMime(Data([0, 0, 0, 0x14] + Array("ftypavis".utf8) + [0, 0, 0, 0] + Array("avis".utf8))) == nil)
        #expect(WebAnimatedImage.animatedMime(Data([0xFF, 0x0A, 0x00])) == nil) // JXL
        #expect(WebAnimatedImage.animatedMime(Data()) == nil)
    }

    @Test("WebAnimatedImage.playsFromRepetitionCount matches W3C WebCodecs spec")
    func playsFromRepetitionCountMatchesWebCodecsSpec() {
        #expect(WebAnimatedImage.playsFromRepetitionCount(.infinity) == nil)
        #expect(WebAnimatedImage.playsFromRepetitionCount(.nan) == nil)
        #expect(WebAnimatedImage.playsFromRepetitionCount(-1.0) == nil)
        #expect(WebAnimatedImage.playsFromRepetitionCount(0.0) == 1)
        #expect(WebAnimatedImage.playsFromRepetitionCount(1.0) == 2)
        #expect(WebAnimatedImage.playsFromRepetitionCount(4.0) == 5)
        #expect(WebAnimatedImage.playsFromRepetitionCount(Double(UInt32.max)) == UInt32.max)
        #expect(WebAnimatedImage.playsFromRepetitionCount(1e20) == UInt32.max)
        #expect(AnimationScanner.frameDurationSeconds(ms: .nan) == 0.1)
        #expect(AnimationScanner.frameDurationSeconds(ms: .infinity) == 0.1)
    }

    @Test("BrowserAnimationBuilder drives ImageAtlas playback timing and loop counts")
    func browserAnimationBuilderDrivesAtlasPlaybackTimingAndLoopCounts() throws {
        func solidMips(_ rgba: [UInt8], w: UInt32 = 4, h: UInt32 = 4) -> [ImageMipLevel] {
            var buf: [UInt8] = []
            buf.reserveCapacity(Int(w * h) * 4)
            for _ in 0..<Int(w * h) { buf.append(contentsOf: rgba) }
            return DecodedImage.generateMipChain(width: w, height: h, rgba: Data(buf))
        }
        let frame0Bytes = solidMips([255, 0, 0, 255]).reduce(0) { $0 + $1.rgba.count }

        // Infinite loop: frame 0 has 10 ms delay (clamped to 100 ms), frame 1 has 250 ms delay.
        var builder = BrowserAnimationBuilder(frameCount: 2, repetitionCount: .infinity, limits: .new())
        #expect(try builder.checkFrame(srcWidth: 4, srcHeight: 4) == .continue)
        #expect(builder.pushFrame(durationUs: 10_000.0, mips: solidMips([255, 0, 0, 255])) == .continue)
        #expect(try builder.checkFrame(srcWidth: 4, srcHeight: 4) == .continue)
        #expect(builder.pushFrame(durationUs: 250_000.0, mips: solidMips([0, 0, 255, 255])) == .continue)

        let decoded = try #require(builder.finish())
        #expect(decoded.isAnimated)
        #expect(decoded.decodedBytes == frame0Bytes * 2)

        let pixels = Pixels()
        pixels.setDecoded(decoded)
        var atlas = ImageAtlas()

        let r0Opt = atlas.placeAtFiltered(pixels, drawnSize: SIMD2(4, 4), at: 0.0)
        let r0 = try #require(r0Opt)
        #expect(abs((r0.nextDeadline ?? -1) - 0.1) < 1e-6, "10 ms delay clamps to 100 ms")
        #expect(Array(atlas.pages[r0.placed.page].data[0..<4]) == [255, 0, 0, 255])

        let r1Opt = atlas.placeAtFiltered(pixels, drawnSize: SIMD2(4, 4), at: 0.1)
        let r1 = try #require(r1Opt)
        #expect(abs((r1.nextDeadline ?? -1) - 0.35) < 1e-6)
        #expect(Array(atlas.pages[r1.placed.page].data[0..<4]) == [0, 0, 255, 255])

        let r2Opt = atlas.placeAtFiltered(pixels, drawnSize: SIMD2(4, 4), at: 0.35)
        let r2 = try #require(r2Opt)
        #expect(abs((r2.nextDeadline ?? -1) - 0.45) < 1e-6)
        #expect(Array(atlas.pages[r2.placed.page].data[0..<4]) == [255, 0, 0, 255])

        // Finite repetitionCount = 0.0 plays once and stops on frame 1 with nextDeadline == nil.
        var once = BrowserAnimationBuilder(frameCount: 2, repetitionCount: 0.0, limits: .new())
        #expect(try once.checkFrame(srcWidth: 4, srcHeight: 4) == .continue)
        #expect(once.pushFrame(durationUs: 100_000.0, mips: solidMips([255, 0, 0, 255])) == .continue)
        #expect(try once.checkFrame(srcWidth: 4, srcHeight: 4) == .continue)
        #expect(once.pushFrame(durationUs: 100_000.0, mips: solidMips([0, 0, 255, 255])) == .continue)

        let onceDecoded = try #require(once.finish())
        let oncePixels = Pixels()
        oncePixels.setDecoded(onceDecoded)
        var onceAtlas = ImageAtlas()
        let f0Opt = onceAtlas.placeAtFiltered(oncePixels, drawnSize: SIMD2(4, 4), at: 0.0)
        let f0 = try #require(f0Opt)
        #expect(f0.nextDeadline != nil)
        let fDoneOpt = onceAtlas.placeAtFiltered(oncePixels, drawnSize: SIMD2(4, 4), at: 0.2)
        let fDone = try #require(fDoneOpt)
        #expect(fDone.nextDeadline == nil, "repetitionCount = 0 must stop after 1 play")
        #expect(Array(onceAtlas.pages[fDone.placed.page].data[0..<4]) == [0, 0, 255, 255])
    }

    @Test("BrowserAnimationBuilder enforces limits, budget fallback, and dimension consistency")
    func browserAnimationBuilderEnforcesLimitsBudgetFallbackAndDimensionConsistency() throws {
        func solidMips(_ rgba: [UInt8], w: UInt32 = 16, h: UInt32 = 8) -> [ImageMipLevel] {
            var buf: [UInt8] = []
            buf.reserveCapacity(Int(w * h) * 4)
            for _ in 0..<Int(w * h) { buf.append(contentsOf: rgba) }
            return DecodedImage.generateMipChain(width: w, height: h, rgba: Data(buf))
        }

        // Tight maxAlloc fits frame 0 (512 bytes) but not 3 frames (3 * 682 = 2046).
        let tight = ImageLimits.new().withMaxAlloc(1024)
        let frame0Bytes = solidMips([255, 0, 0, 255]).reduce(0) { $0 + $1.rgba.count }
        var capped = BrowserAnimationBuilder(frameCount: 3, repetitionCount: .infinity, limits: tight)
        #expect(try capped.checkFrame(srcWidth: 16, srcHeight: 8) == .continue)
        #expect(capped.pushFrame(durationUs: 100_000.0, mips: solidMips([255, 0, 0, 255])) == .fallBackToStill)
        let still = try #require(capped.finish())
        #expect(!still.isAnimated, "budget-capped animation must fall back to frame 0 still")
        #expect(still.decodedBytes == frame0Bytes)

        // Oversized frame 0 throws from checkFrame.
        let tiny = ImageLimits.new().withMaxSide(8)
        var oversized = BrowserAnimationBuilder(frameCount: 2, repetitionCount: .infinity, limits: tiny)
        #expect(throws: (any Error).self) {
            _ = try oversized.checkFrame(srcWidth: 16, srcHeight: 8)
        }

        // Mismatched frame 1 dimensions stops cleanly and keeps frame 0 still.
        var mismatch = BrowserAnimationBuilder(frameCount: 2, repetitionCount: .infinity, limits: .new())
        #expect(try mismatch.checkFrame(srcWidth: 16, srcHeight: 8) == .continue)
        #expect(mismatch.pushFrame(durationUs: 100_000.0, mips: solidMips([255, 0, 0, 255])) == .continue)
        #expect(try mismatch.checkFrame(srcWidth: 8, srcHeight: 8) == .stop)
        #expect(try #require(mismatch.finish()).isAnimated == false)

        // Downsampled animation with streamAnimationsOver computes budget from downsampled dimensions.
        let scaledLimits = ImageLimits.new().withStreamAnimationsOver(2048)
        var scaled = BrowserAnimationBuilder(frameCount: 2, repetitionCount: .infinity, limits: scaledLimits, maxRasterPx: 16)
        #expect(try scaled.checkFrame(srcWidth: 64, srcHeight: 32) == .continue)
        #expect(scaled.pushFrame(durationUs: 100_000.0, mips: solidMips([0, 255, 0, 255])) == .continue)
        #expect(try scaled.checkFrame(srcWidth: 64, srcHeight: 32) == .continue)
        #expect(scaled.pushFrame(durationUs: 100_000.0, mips: solidMips([0, 255, 0, 255])) == .continue)
        #expect(try #require(scaled.finish()).isAnimated)
    }

    @Test("ImageCache inline RGBA finishes outside entries lock and allows reentrant waker")
    func imageCacheInlineRgbaRunsWakerUnlocked() {
        final class State: @unchecked Sendable {
            let lock = NSLock()
            weak var cache: ImageCache?
            var wakes = 0
            var unlockedInWaker = false
        }
        let state = State()
        let cache = ImageCache {
            let count: Int = state.lock.withLock {
                state.wakes += 1
                return state.wakes
            }
            if count == 1, let c = state.lock.withLock({ state.cache }) {
                let unlocked = c.isEntriesLockUnlocked
                state.lock.withLock { state.unlockedInWaker = unlocked }
                let nested = c.rgba(width: 1, height: 1, data: [1, 2, 3, 255])
                #expect(nested.size?.width == 1 && nested.size?.height == 1)
            }
        }
        state.lock.withLock { state.cache = cache }

        let pixels: [UInt8] = [10, 20, 30, 255, 10, 20, 30, 255, 10, 20, 30, 255, 10, 20, 30, 255]
        let inline = cache.rgba(width: 2, height: 2, data: pixels)
        #expect(inline.size?.width == 2 && inline.size?.height == 2)
        let (unlocked, wakes) = state.lock.withLock { (state.unlockedInWaker, state.wakes) }
        #expect(unlocked, "waker must run with entries lock unlocked")
        #expect(wakes == 2)

        let hit = cache.rgba(width: 2, height: 2, data: pixels)
        #expect(inline.state === hit.state)
    }

    // MARK: - 9. Media: Thumbnail Queue Pruning & Shrink, AudioMachine, DmabufBarrier, Header Dedupe (`f73a2eaa6`)

    #if !os(WASI)
    @Test("Cancelled queued thumbnail batches prune on enqueue (reentrant drop safe) and live batches keep FIFO")
    func cancelledQueuedThumbnailBatchesPruneOnEnqueueWhileUncancelledKeepFifo() {
        final class Token: @unchecked Sendable {}
        final class WeakToken: @unchecked Sendable {
            weak var ref: Token?
            init(_ t: Token) { self.ref = t }
        }
        final class CounterGate: @unchecked Sendable {
            let cond = NSCondition()
            var entered = 0
            var firstOpen = false
            var open = false
            func markEnteredAndWait(first: Bool) {
                cond.lock()
                entered += 1
                cond.broadcast()
                while !open && !(first && firstOpen) { cond.wait() }
                cond.unlock()
            }
            func waitUntilEntered(_ target: Int) {
                cond.lock()
                while entered < target { cond.wait() }
                cond.unlock()
            }
            func releaseFirst() {
                cond.lock()
                firstOpen = true
                cond.broadcast()
                cond.unlock()
            }
            func releaseAll() {
                cond.lock()
                open = true
                cond.broadcast()
                cond.unlock()
            }
        }
        final class OrderLog: @unchecked Sendable {
            let lock = NSLock()
            var items: [Int] = []
            func append(_ i: Int) { lock.withLock { items.append(i) } }
            func snapshot() -> [Int] { lock.withLock { items } }
        }
        final class ReentrantDropGuard: @unchecked Sendable {
            let ran = NSLock()
            deinit {
                let nested = Thumbnails.request("nested-on-drop.mp4")
                    .at(0.0)
                    .startWithDecoder { _, _, _, _ in
                        .success(ClosureThumbnailDecoder { at, _, _ in
                            .success(ThumbnailDecodedFrame(width: 1, height: 1, rgba: [9, 9, 9, 255], actualTime: at))
                        })
                    }
                nested.cancel()
            }
        }
        final class ClosureThumbnailDecoder: ThumbnailDecoderProtocol, @unchecked Sendable {
            let fn: @Sendable (Double, UInt32, ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError>
            init(_ fn: @escaping @Sendable (Double, UInt32, ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError>) {
                self.fn = fn
            }
            func decode(at seconds: Double, maxSize: UInt32, precision: ThumbnailPrecision) -> Result<ThumbnailDecodedFrame, ThumbnailError> {
                fn(seconds, maxSize, precision)
            }
        }

        let workerCap = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount))
        let gate = CounterGate()
        defer { gate.releaseAll() }
        var blockers: [Thumbnails] = []
        for i in 0..<workerCap {
            let b = Thumbnails.request("hold-\(i).mp4")
                .at(0.0)
                .startWithDecoder { _, _, _, _ in
                    gate.markEnteredAndWait(first: i == 0)
                    return .success(ClosureThumbnailDecoder { at, _, _ in
                        .success(ThumbnailDecodedFrame(width: 1, height: 1, rgba: [UInt8(i), 1, 2, 255], actualTime: at))
                    })
                }
            blockers.append(b)
        }
        gate.waitUntilEntered(workerCap)

        var cancelledWeaks: [WeakToken] = []
        var liveBatches: [(Token, Thumbnails)] = []
        let order = OrderLog()

        for i in 0..<70 {
            let token: Token? = Token()
            let held = token!
            var req = Thumbnails.request("queued-\(i).mp4").at(0.0)
            if i == 0 {
                let guardObj = ReentrantDropGuard()
                req = req.waker(Waker {
                    _ = guardObj
                })
            }
            let strip = req.startWithDecoder { _, _, _, _ in
                _ = held
                order.append(i)
                return .success(ClosureThumbnailDecoder { at, _, _ in
                    .success(ThumbnailDecodedFrame(width: 1, height: 1, rgba: [UInt8(i), 3, 4, 255], actualTime: at))
                })
            }
            if i == 20 || i == 55 {
                liveBatches.append((held, strip))
            } else {
                cancelledWeaks.append(WeakToken(held))
                if i % 2 == 1 {
                    strip.cancel()
                }
                // `strip` goes out of scope here, cancelling queued work via `Thumbnails.deinit`.
            }
        }

        let tailToken = Token()
        let tail = Thumbnails.request("queued-70.mp4")
            .at(0.0)
            .startWithDecoder { _, _, _, _ in
                _ = tailToken
                order.append(70)
                return .success(ClosureThumbnailDecoder { at, _, _ in
                    .success(ThumbnailDecodedFrame(width: 1, height: 1, rgba: [70, 5, 6, 255], actualTime: at))
                })
            }
        liveBatches.append((tailToken, tail))

        let unreleased = cancelledWeaks.filter { $0.ref != nil }.count
        let liveQueued = order.snapshot().isEmpty && liveBatches.allSatisfy { _, strip in
            !strip.isDone && strip.frame(0)?.isSettled == false
        }

        // A single worker makes FIFO dequeue order observable. Four workers
        // can record callbacks out of order after dequeuing in FIFO order.
        gate.releaseFirst()
        blockers[0].wait()
        for (_, strip) in liveBatches { strip.wait() }
        gate.releaseAll()
        for blocker in blockers.dropFirst() { blocker.wait() }
        for (_, strip) in liveBatches {
            #expect(strip.isDone)
            #expect(strip.frame(0)?.isReady == true)
        }
        #expect(liveQueued, "surviving batches must stay queued until a worker is released")

        #expect(unreleased == 0, "cancelled queued batches must prune on enqueue before workers resume")
        #expect(order.snapshot() == [20, 55, 70], "uncancelled batches must execute in FIFO order: \(order.snapshot())")

        let (peakCap, shrunkCap) = shrinkOversizedEmptyThumbnailQueueSample(burst: 128)
        #expect(peakCap >= 128)
        #expect(shrunkCap >= 16)
        #expect(shrunkCap <= 64, "oversized empty queue must shrink to <= 64, got \(shrunkCap)")
    }
    #endif

    @Test("AudioMachine advanceHeard, DmabufBarrier.dedupHandlesInto, and Media/Thumbnail header dedupe")
    func mediaHelperDedupesPreserveExactBehavior() {
        // DmabufBarrier.dedupHandlesInto reuses destination storage and preserves first-seen order.
        var out: [UInt64] = [999]
        DmabufBarrier.dedupHandlesInto([10, 20, 10, 30, 20, 40], into: &out)
        #expect(out == [10, 20, 30, 40])
        #expect(DmabufBarrier.dedupHandles([5, 5, 7, 5]) == [5, 7])

        // MediaRequest & ThumbnailRequest share case-insensitive header replacement.
        let mReq = MediaRequest(source: .parse("https://example.com/v.mp4"))
            .header("Authorization", "Bearer a")
            .header("authorization", "Bearer b")
        #expect(mReq.headers.count == 1)
        #expect(mReq.headers[0].value == "Bearer b")

        let tReq = ThumbnailRequest.new("https://example.com/v.mp4")
            .header("X-Token", "one")
            .header("x-token", "two")
        #expect(tReq.headers.count == 1)
        #expect(tReq.headers[0].1 == "two")

        // AudioMachine advanceHeard preserves monotonic heard advancement across wrote / dryPoll / drainPoll.
        var phase = AudioPhase.initial
        _ = AudioMachine.step(phase: &phase, sampleRate: 48_000, event: .play(now: 0.0))
        _ = AudioMachine.step(phase: &phase, sampleRate: 48_000, event: .wrote(frames: 4800, latency: 2400, now: 0.05))
        #expect(phase.heardAt(0.05, sampleRate: 48_000) == 2400)
        _ = AudioMachine.step(phase: &phase, sampleRate: 48_000, event: .dryPoll(latency: 1200, now: 0.075))
        #expect(phase.heardAt(0.075, sampleRate: 48_000) == 3600)
        _ = AudioMachine.step(phase: &phase, sampleRate: 48_000, event: .finish(now: 0.1, hasBuffered: false))
        let drainEffects = AudioMachine.step(phase: &phase, sampleRate: 48_000, event: .drainPoll(latency: 0, now: 0.15))
        #expect(drainEffects == [.emit(.ended)])
    }
}
