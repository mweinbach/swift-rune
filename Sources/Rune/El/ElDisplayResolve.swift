import Foundation
import RuneMotion

/// Resolved input-field display state shared across layout measurement, scene emission, and hit-testing.
internal struct ElResolvedInput {
    var displayString: String
    var renderedString: String
    var showingPlaceholder: Bool
    var spans: [TextSpan]?
    var pills: [PillChip]
    var style: TextStyle
    var isSingleLine: Bool
    var isRich: Bool
    var isSecure: Bool
    /// Proof that the edit produced a synthetic mask, independent of the
    /// displayed characters. A revealed string of bullets is still private.
    var maskedDisplay: Bool = false
    var richStyle: RichStyle
    var maxWidthForShape: Float?
    /// Empty storage represents an unformatted document. Inspecting the
    /// per-line view explicitly materializes it, without making a large plain
    /// paste allocate thousands of blocks during normal measure and paint.
    var storedBlocks: [Block] = []
    var blocks: [Block] {
        get {
            guard storedBlocks.isEmpty, isRich, !isSecure else { return storedBlocks }
            let count = renderedString.utf8.reduce(into: 1) { if $1 == 10 { $0 += 1 } }
            return Array(repeating: .paragraph, count: count)
        }
        set { storedBlocks = newValue }
    }
    /// `El.lineWidget` slots as display bytes of `renderedString` (`TextCold::line_widgets`, 8f48c9eb7).
    var lineWidgets: [LineWidgetRun] = []

    func selectionRange(for edit: TextEdit) -> Range<Int> {
        let selected = edit.selectedUTF8Range
        guard maskedDisplay else {
            // Concealed/replaced bytes: the drawn range (`display_selection_range`, 226090a5e/17b7cc5ac).
            guard edit.hasDisplayTransforms else { return selected }
            let (a, b) = edit.displaySelectionRange(selected.lowerBound, selected.upperBound)
            return min(a, b)..<max(a, b)
        }
        if edit.multiline { return 0..<renderedString.utf8.count }
        func bulletOffset(_ byte: Int) -> Int {
            let index = edit.text.utf8.index(edit.text.utf8.startIndex, offsetBy: min(byte, edit.text.utf8.count))
            return edit.text[..<index].unicodeScalars.count * "•".utf8.count
        }
        return bulletOffset(selected.lowerBound)..<bulletOffset(selected.upperBound)
    }

    func needsSingleLineClip(_ shape: ShapedText, innerWidth: Float, scale: Float, scroll: Float) -> Bool {
        guard isSingleLine else { return false }
        if scroll != 0 || shape.size.x > innerWidth { return true }
        let extent = shape.lineExtent(scale: scale)
        return extent.lowerBound < 0 || extent.upperBound > innerWidth
    }

    func measureWidth(_ availMaxWidth: Float?) -> Float? {
        if isSingleLine { return nil }
        return style.wrap == .noWrap ? nil : availMaxWidth
    }
}

/// Resolved static/rich/case/run text state shared across layout measurement, scene emission, and rendering.
internal struct ElResolvedText {
    var authoredText: String
    var displayedText: String
    var caseMap: TextCaseMapping?
    var spans: [TextSpan]?
    var pills: [PillChip]
    var spanRings: [(range: Range<Int>, color: Color, width: Float)]
    var style: TextStyle
    var advanceRun: (run: TextRun, byteOffset: Int)?
    var isSecure: Bool
    var maskedDisplay = false
    var truncateFade: Bool
    var truncateFadeEm: Float
    var pretty: Bool = false

    func measure(using textSystem: TextSystem, maxWidth: Float?, pixelScale: Float) -> Vec2 {
        if isSecure {
            var size = shape(using: textSystem, maxWidth: maxWidth, pixelScale: pixelScale, emitGlyphs: false).size
            if truncateFade, let maxWidth { size.x = min(size.x, max(0, maxWidth)) }
            return size
        }
        if let box = textSystem.preparedOverflowLayout(self, width: maxWidth, scale: pixelScale, forMeasurement: true) {
            var size = box.shaped.size
            if truncateFade, let maxWidth { size.x = min(size.x, max(0, maxWidth)) }
            return size
        }
        if let (run, offset) = advanceRun, !(isSecure && textSystem.isPreparingLayouts) {
            return textSystem.measureRunSlice(run, at: offset, style: style, pixelScale: pixelScale)
                ?? Vec2(0, TextSystem.specLineHeight(lineCount: 1, lineHeightPt: style.resolvedLineHeight, scale: pixelScale, exact: style.exactLines))
        }
        if truncateFade {
            var singleStyle = style
            singleStyle.wrap = .noWrap
            singleStyle.maxLines = 0
            var sz = textSystem.shape(
                text: displayedText,
                spans: spans,
                pills: pills,
                style: singleStyle,
                maxWidth: nil,
                pixelScale: pixelScale,
                emitGlyphs: false
            ).size
            if let mw = maxWidth, mw.isFinite {
                sz.x = min(sz.x, max(0, mw))
            }
            return sz
        }
        let shapeMaxW: Float? = (style.wrap == .noWrap && style.maxLines == 0) ? nil : maxWidth
        if let spans, !spans.isEmpty {
            return textSystem.shape(
                text: "",
                spans: spans,
                pills: pills,
                style: style,
                maxWidth: shapeMaxW,
                pixelScale: pixelScale,
                emitGlyphs: false,
                bypassCache: isSecure,
                pretty: pretty
            ).size
        }
        return textSystem.measure(
            displayedText,
            style: style,
            maxWidth: shapeMaxW,
            pixelScale: pixelScale,
            pills: pills,
            bypassCache: isSecure,
            pretty: pretty
        )
    }

    /// Live labels own the current layout. Sharing a cache entry for each value
    /// of a clock or ticker would keep every previous string until the next commit.
    func liveLayout(using system: TextSystem, width: Float?, scale: Float, glyphs: Bool,
                    glide: Vec2 = .zero, window: TextRasterWindow? = nil) -> TextLayoutBox {
        var layoutStyle = style
        if truncateFade {
            layoutStyle.wrap = .noWrap
            layoutStyle.maxLines = 0
        }
        let wrap = layoutStyle.wrap == .noWrap && layoutStyle.maxLines == 0 ? nil : width
        return system.layoutKeyed(retaining: nil, text: displayedText, spans: spans, pills: pills,
                                  style: layoutStyle, maxWidth: wrap, pixelScale: scale,
                                  emitGlyphs: glyphs, glidePx: glide, keep: .owned,
                                  pretty: wrap != nil && pretty, rasterWindow: window,
                                  forMeasurement: !glyphs)
    }

    /// Reuse a mounted label's break or painted masks only when its authored UTF-8 offsets,
    /// dimensions and raster environment match the current paint.
    func retainedGlyphLayout(in box: TextLayoutBox, using textSystem: TextSystem,
                        maxWidth: Float?, pixelScale: Float, window: TextRasterWindow,
                        live: Bool = false) -> TextLayoutBox? {
        guard matchesMountedLabel(box, using: textSystem, maxWidth: maxWidth, pixelScale: pixelScale,
                                  window: window, live: live) else { return nil }
        #if canImport(CoreText) && canImport(CoreGraphics)
        let geometry = box.cachedGeometry
        if geometry.hasGlyphs, !geometry.shaped.glyphPlacementsAreResident(in: textSystem.glyphAtlas) { return nil }
        #elseif os(Linux)
        if spans != nil {
            let geometry = box.cachedGeometry
            if geometry.hasGlyphs, !textSystem.glyphAtlas.retainPages(geometry.desktopPages, since: geometry.desktopAtlasResets, glyphs: geometry.shaped.glyphs) {
                return nil
            }
        }
        #endif
        let painted = textSystem.presentedLayout(box, spans: spans)
        if !painted.hasGlyphs { return textSystem.glyphsForCommittedLabel(painted) }
        #if canImport(CoreText) && canImport(CoreGraphics)
        if painted.shaped.glyphPlacements !== geometry.shaped.glyphPlacements,
           !painted.shaped.glyphPlacementsAreResident(in: textSystem.glyphAtlas) { return nil }
        #else
        guard textSystem.glyphAtlas.retainPages(painted.desktopPages, since: painted.desktopAtlasResets, glyphs: painted.shaped.glyphs) else { return nil }
        #endif
        return painted
    }

    func matchesMountedLabel(_ box: TextLayoutBox, using textSystem: TextSystem,
                             maxWidth: Float?, pixelScale: Float, window: TextRasterWindow,
                             live: Bool = false) -> Bool {
        // A fully painted live box owns its cut. A measured placeholder has
        // no masks and cannot stand in for the currently displayed string.
        let overflow = style.maxLines > 0 || style.wrap == .ellipsis
        guard box.rasterWindow == nil, !isSecure, advanceRun == nil, !truncateFade,
              !overflow || (live && box.hasGlyphs), box.paragraphs == nil,
              box.shaped.lineCount <= 1 || (window.lowerY <= 0 && window.upperY >= box.shaped.size.y),
              box.pixelScale == max(1, pixelScale), box.maxWidth == (style.wrap == .noWrap && !overflow ? nil : maxWidth),
              box.shapeKey.pretty == TextShapeKey.layoutPretty(pretty, style: style),
              box.style == style, box.shapeKey.matchesLayoutSpans(spans), box.pills == pills,
              TextUTF8Key.equalBytes(box.authText, displayedText),
              box.shapeKey.usesSmoothing(textSystem.smoothing),
              box.shapeKey.fontEpoch == textSystem.currentFontEpoch, box.shapeKey.languageTag == textSystem.language,
              box.shaped.canReplayGlyphInks else { return false }
        return true
    }

    func shape(
        using textSystem: TextSystem,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool,
        glidePx: Vec2 = .zero,
        bypassCache: Bool? = nil,
        rasterWindow: TextRasterWindow? = nil
    ) -> ShapedText {
        // A fixed-size live label may change without a layout pass. Resolve
        // its cut before rasterizing so the first frame and subsequent
        // prepared frames use the same masks and advances.
        if !isSecure, bypassCache != true,
           let box = textSystem.preparedOverflowLayout(
               self, width: maxWidth, scale: pixelScale,
               create: emitGlyphs && !truncateFade && !textSystem.isPreparingLayouts
           ) {
            return emitGlyphs ? textSystem.drawPreparedOverflow(self, box: box, glide: glidePx) : box.shaped
        }
        if let (run, offset) = advanceRun, !(isSecure && textSystem.isPreparingLayouts) {
            if let sliced = textSystem.shapeRunSlice(run, at: offset, style: style, pixelScale: pixelScale, emitGlyphs: emitGlyphs) {
                guard let spans, emitGlyphs else { return sliced }
                var painted = sliced.applyingSpanInks(spans)
                painted.applyScopedGlyphMasks(in: textSystem.glyphAtlas)
                return painted
            }
        }
        var effectiveStyle = style
        var shapeMaxW = maxWidth
        var effectivePretty = pretty
        if truncateFade {
            effectiveStyle.wrap = .noWrap
            effectiveStyle.maxLines = 0
            shapeMaxW = nil
            effectivePretty = false
        } else if effectiveStyle.wrap == .noWrap && effectiveStyle.maxLines == 0 {
            shapeMaxW = nil
            effectivePretty = false
        }
        if isSecure {
            return textSystem.layoutKeyed(retaining: nil, text: displayedText, spans: spans, pills: pills,
                                          style: effectiveStyle, maxWidth: shapeMaxW, pixelScale: pixelScale,
                                          emitGlyphs: emitGlyphs, glidePx: glidePx, keep: .secret,
                                          countAsRebreak: false, pretty: effectivePretty, maskedDisplay: maskedDisplay).shaped
        }
        if let rasterWindow, emitGlyphs, bypassCache != true {
            return textSystem.layoutKeyed(text: displayedText, spans: spans, pills: pills,
                                          style: effectiveStyle, maxWidth: shapeMaxW, pixelScale: pixelScale,
                                          emitGlyphs: true, glidePx: glidePx, pretty: effectivePretty,
                                          rasterWindow: rasterWindow).shaped
        }
        return textSystem.shape(
            text: displayedText,
            spans: spans,
            pills: pills,
            style: effectiveStyle,
            maxWidth: shapeMaxW,
            pixelScale: pixelScale,
            emitGlyphs: emitGlyphs,
            glidePx: glidePx,
            bypassCache: bypassCache ?? isSecure,
            pretty: effectivePretty
        )
    }
}

internal enum ElDisplayResolver {
    private static func utf8Substring(_ str: String, byteRange: Range<Int>) -> String {
        let count = str.utf8.count
        let lo = max(0, min(byteRange.lowerBound, count))
        let hi = max(lo, min(byteRange.upperBound, count))
        let startIdx = str.utf8.index(str.utf8.startIndex, offsetBy: lo)
        let endIdx = str.utf8.index(str.utf8.startIndex, offsetBy: hi)
        return String(decoding: str.utf8[startIdx..<endIdx], as: UTF8.self)
    }

    private static func buildInputPills<State>(
        el: El<State>,
        specPills: [(Range<Int>, String)],
        defaultPillBg: Color,
        defaultPillFg: Color?
    ) -> [PillChip] {
        var pills: [PillChip] = []
        pills.reserveCapacity(specPills.count)
        for (pRange, pillId) in specPills {
            if let image = el._cold?.pillInlineImageLookup?(pillId) {
                pills.append(PillChip(pRange, style: .default, inlineImage: image, label: image.label))
                continue
            }
            let customStyle = el.pillStyleLookup?(pillId)
            let resolvedBg: Color?
            if let st = customStyle {
                resolvedBg = (st.background == PillStyle.default.background) ? defaultPillBg : st.background
            } else {
                resolvedBg = defaultPillBg
            }
            let resolvedFg = customStyle?.color ?? defaultPillFg
            let image = el._cold?.pillImageLookup?(pillId)
            let resolvedIcon = image == nil ? customStyle?.icon ?? el.pillIconLookup?(pillId).map { BareIcon($0, size: 12.0) } : nil
            // Retain independent animation controls and styling when applying
            // the field's inherited colors and image precedence.
            var pillStyle = customStyle ?? .default
            pillStyle.background = resolvedBg
            pillStyle.color = resolvedFg
            pillStyle.icon = resolvedIcon
            pills.append(PillChip(pRange, style: pillStyle, icon: resolvedIcon, pillPixels: image))
        }
        return pills
    }

    static func preResolveInputPills<State>(el: inout El<State>, edit inputEdit: TextEdit) {
        var edit = inputEdit
        edit.applyFieldLineMode(singleLine: el.fieldSingleLine)
        if el.isSecure {
            edit.isSecure = true
            if el.isRevealed { edit.isRevealed = true }
        }
        el.applyEditDisplayOverrides(to: &edit)
        let isSecureHidden = edit.isSecure && !edit.isRevealed
        guard !isSecureHidden, edit.isRichEnabled else { return }
        let richStyle = el.richStyleSpec ?? RichStyle()
        var inputStyle = el.textStyle
        inputStyle.maxLines = 0
        let specs = edit.richDisplaySpecs(baseStyle: inputStyle, style: richStyle, includePlainBlocks: false)
        let specRanges = specs.pills.map(\.0)
        if el.runtimeExtras["resolvedPillInputPills"] is [PillChip],
           let cachedRanges = el.runtimeExtras["resolvedPillInputRanges"] as? [Range<Int>],
           let cachedText = el.runtimeExtras["resolvedPillInputText"] as? String,
           cachedText == specs.displayText && cachedRanges == specRanges {
            return
        }
        let defaultPillBg = el.pillColorsSpec?.bg ?? richStyle.link.alpha(0.2)
        let defaultPillFg = el.pillColorsSpec?.fg
        let pills = buildInputPills(
            el: el,
            specPills: specs.pills,
            defaultPillBg: defaultPillBg,
            defaultPillFg: defaultPillFg
        )
        el.runtimeExtras["pillChips"] = pills
        el.runtimeExtras["resolvedPillInputPills"] = pills
        el.runtimeExtras["resolvedPillInputRanges"] = specRanges
        el.runtimeExtras["resolvedPillInputText"] = specs.displayText
    }

    static func resolveInput<State>(
        el: El<State>,
        edit inputEdit: TextEdit,
        innerWidth: Float? = nil,
        pxScale: Float? = nil,
        fallbackDirection: TextFlow? = nil
    ) -> ElResolvedInput {
        var edit = inputEdit
        edit.applyFieldLineMode(singleLine: el.fieldSingleLine)
        if el.isSecure {
            edit.isSecure = true
            if let rev = el.revealedOverride { edit.isRevealed = rev }
        }
        // `El.conceal` / `El.replaceRanges` / byte order on the field (`el/input.rs` overrides).
        el.applyEditDisplayOverrides(to: &edit)
        let richStyle = el.richStyleSpec ?? RichStyle()
        let isSingle = !edit.multiline
        var inputStyle = el.textStyle
        inputStyle.maxLines = 0
        if !inputStyle.lineLayouts.isEmpty {
            inputStyle.lineLayouts = edit.remapLines(inputStyle.lineLayouts, default: LineLayout())
        }
        // A byte-order edit lays out in byte order (`text_input`: `t.dir = TextDir::ByteOrder`, 17b7cc5ac).
        if edit.isByteOrder && !inputStyle.isByteOrder { inputStyle = inputStyle.byteOrder(true) }
        // Label truncation builders ignore editors. A field can still
        // explicitly opt into a cut line through its own text style.
        let elide = inputStyle.wrap == .ellipsis && !edit.isSecure
        if elide {
            inputStyle.wrapAnywhere = false
        } else if isSingle {
            inputStyle.wrap = .noWrap
            inputStyle.wrapAnywhere = false
        } else if edit.multiline {
            // Fields wrap by default. Preserve an explicitly unwrapped multi-line
            // field and give its placeholder the very same line geometry.
            if !inputStyle.suppliesWrap || edit.isSecure { inputStyle.wrap = .wrap }
            if edit.isSecure {
                inputStyle.wrapAnywhere = true
            }
        }
        if let fDir = edit.forcedDir {
            inputStyle.direction = fDir
        } else if let fallbackDirection {
            inputStyle.direction = fallbackDirection
        }

        // On the element it holds its resolved flow for `dirByParagraph`; the shaped style says
        // whether the field lays out by paragraph (`applyByParagraph`).
        let plaintextStart = el.textStyle.byParagraphStart
        inputStyle.byParagraphStart = nil
        // A wrapping field wraps at `w * scale + FIT_SLACK` device px, as every text lays out (#948).
        let wrapsAt: Float? = pxScale.flatMap { TextBoxGeometry.wrapWidth(innerWidth, scale: $0) } ?? innerWidth
        let shapeMaxW: Float? = elide ? innerWidth : (!isSingle && inputStyle.wrap != .noWrap)
            ? wrapsAt
            : ((inputStyle.direction == .rtl || inputStyle.align != .leading) ? innerWidth : nil)
        let isSecureHidden = edit.isSecure && !edit.isRevealed
        if isSecureHidden {
            inputStyle.wrap = .noWrap
            inputStyle.wrapAnywhere = false
        }
        let showingPlaceholder = edit.textByteCount == 0 && (edit.preeditByteCount ?? 0) == 0
        // Concealed bytes omitted, replacements drawn, any preedit spliced in (`TextEdit::display`).
        let rawDisplay = edit.isDirectDisplay ? edit.text : edit.display().text
        if !inputStyle.noWrapRanges.isEmpty {
            let ranges = TextNoWrap.sanitize(inputStyle.noWrapRanges, in: edit.text)
            let map = edit.displayMapCow()
            var displayRanges: [Range<Int>] = []
            displayRanges.reserveCapacity(ranges.count)
            for range in ranges {
                edit.forEachDisplayRange(in: map, range.lowerBound, range.upperBound) {
                    displayRanges.append($0..<$1)
                }
            }
            inputStyle.noWrapRanges = TextNoWrap.sanitize(displayRanges, in: rawDisplay)
        }
        if !inputStyle.spanStyles.isEmpty {
            if isSecureHidden || showingPlaceholder {
                inputStyle.spanStyles = []
            } else {
                let ranges = SpanStyle.sanitize(inputStyle.spanStyles, in: edit.text)
                let map = edit.displayMapCow()
                var projected: [SpanStyle] = []
                projected.reserveCapacity(ranges.count)
                for range in ranges {
                    guard let style = range.forTextInput() else { continue }
                    edit.forEachDisplayRange(in: map, style.start, style.end) {
                        projected.append(style.withRange($0, $1))
                    }
                }
                inputStyle.spanStyles = projected
            }
        }
        if showingPlaceholder {
            var placeholderStyle = el.placeholderFont ?? inputStyle
            placeholderStyle.spanStyles = []
            placeholderStyle.noWrapRanges = []
            placeholderStyle.maxLines = 0
            placeholderStyle.lineLayouts = inputStyle.lineLayouts
            placeholderStyle.textIndent = inputStyle.textIndent
            placeholderStyle.wrap = inputStyle.wrap
            placeholderStyle.align = inputStyle.align
            // A placeholder is laid out in its own direction, as one text.
            placeholderStyle.byParagraphStart = nil
            let blocks = edit.isRichEnabled && !edit.isSecure && !edit.blockStorage.isPlain ? edit.blocks : []
            placeholderStyle.placeholderIndent = blocks.first?.indentPt(fontSize: inputStyle.size) ?? 0
            if let fDir = edit.forcedDir {
                placeholderStyle.direction = fDir
            } else if placeholderStyle.direction == nil, let fallbackDirection {
                placeholderStyle.direction = fallbackDirection
            }
            return ElResolvedInput(
                displayString: rawDisplay,
                renderedString: el.placeholder ?? "",
                showingPlaceholder: true,
                spans: nil,
                pills: [],
                style: placeholderStyle,
                isSingleLine: isSingle,
                isRich: false,
                isSecure: edit.isSecure || el.inheritsSecureText,
                // Placeholder text comes from the author. It is private in
                // a secure field, but cannot carry generated-mask provenance.
                maskedDisplay: false,
                richStyle: richStyle,
                maxWidthForShape: elide ? innerWidth : (!isSingle && placeholderStyle.wrap != .noWrap)
                    ? wrapsAt
                    : ((placeholderStyle.direction == .rtl || placeholderStyle.align != .leading) ? innerWidth : nil),
                storedBlocks: blocks
            )
        }

        let decorations = el.inputDecorations
        let isRich = !isSecureHidden && (edit.isRichEnabled || !decorations.isEmpty || el.hasPillPresentation || el.richStyleSpec != nil)
        if !isRich {
            Self.applyByParagraph(&inputStyle, plaintextStart: plaintextStart, el: el, edit: edit, isSingle: isSingle, display: rawDisplay)
            return ElResolvedInput(
                displayString: rawDisplay,
                renderedString: rawDisplay,
                showingPlaceholder: false,
                spans: nil,
                pills: [],
                style: inputStyle,
                isSingleLine: isSingle,
                isRich: false,
                isSecure: edit.isSecure || el.inheritsSecureText,
                maskedDisplay: isSecureHidden,
                richStyle: richStyle,
                maxWidthForShape: shapeMaxW,
                lineWidgets: el.displayLineWidgetRuns(edit: edit, displayText: rawDisplay)
            )
        }

        let specs = edit.richDisplaySpecs(baseStyle: inputStyle, style: richStyle, includePlainBlocks: false)
        if specs.blocks.contains(where: { $0 != .paragraph }) {
            inputStyle.paragraphBlocks = specs.blocks
        }
        let defaultPillBg = el.pillColorsSpec?.bg ?? richStyle.link.alpha(0.2)
        let defaultPillFg = el.pillColorsSpec?.fg
        var combinedSpans = specs.spans
        if !decorations.isEmpty {
            // All ranges use the same model and preedit snapshot. Keep any
            // split fragments in authored order without a per-span array.
            let map = edit.displayMapCow()
            combinedSpans.reserveCapacity(combinedSpans.count + decorations.count)
            for deco in decorations {
                edit.forEachDisplayRange(in: map, deco.byteRange.lowerBound, deco.byteRange.upperBound) { start, end in
                    var shifted = deco
                    shifted.byteRange = start..<end
                    combinedSpans.append(shifted)
                }
            }
        }
        let pills: [PillChip]
        if let cachedPills = el.runtimeExtras["resolvedPillInputPills"] as? [PillChip],
           let cachedRanges = el.runtimeExtras["resolvedPillInputRanges"] as? [Range<Int>],
           let cachedText = el.runtimeExtras["resolvedPillInputText"] as? String,
           cachedText == specs.displayText && cachedRanges == specs.pills.map(\.0) {
            pills = cachedPills
        } else {
            pills = buildInputPills(
                el: el,
                specPills: specs.pills,
                defaultPillBg: defaultPillBg,
                defaultPillFg: defaultPillFg
            )
        }
        for pill in pills {
            let resolvedFg = pill.style.color
            if resolvedFg != nil || pill.style.bold || pill.style.italic || pill.style.mono {
                var sp = RichSpan(pill.range)
                if let fg = resolvedFg { sp = sp.color(fg) }
                if pill.style.bold { sp = sp.weight(700) }
                if pill.style.italic { sp = sp.italic(true) }
                if pill.style.mono { sp = sp.mono(true) }
                combinedSpans.append(sp)
            }
        }

        Self.applyByParagraph(&inputStyle, plaintextStart: plaintextStart, el: el, edit: edit, isSingle: isSingle, display: specs.displayText)
        let flatSpans: [TextSpan]? = combinedSpans.isEmpty
            ? nil
            : RichSpanFlattener.flatten(combinedSpans, in: specs.displayText, base: inputStyle)
        return ElResolvedInput(
            displayString: rawDisplay,
            renderedString: specs.displayText,
            showingPlaceholder: false,
            spans: flatSpans,
            pills: pills,
            style: inputStyle,
            isSingleLine: isSingle,
            isRich: true,
            isSecure: edit.isSecure || el.inheritsSecureText,
            maskedDisplay: isSecureHidden,
            richStyle: richStyle,
            maxWidthForShape: shapeMaxW,
            storedBlocks: specs.blocks,
            lineWidgets: el.displayLineWidgetRuns(edit: edit, displayText: specs.displayText)
        )
    }

    /// `TextSpec::by_paragraph` / `paragraphs_flow` / `plaintext_flow` for a field's shaped style:
    /// a wrapped multi-line field (not secure) lays out by paragraph when its text holds more than
    /// one paragraph, or always under `El.dirByParagraph` (`TextDir::Plaintext`). Then every
    /// paragraph reads the way the element does, else the whole text's first strong character
    /// does, as one layout of it would; under `dirByParagraph` (unless the edit forces a
    /// direction, `TextDir::Fixed`) each reads its own way, starting from the element's flow
    /// (`plaintextStart`, left to right when nothing above sets one).
    static func applyByParagraph<State>(_ style: inout TextStyle, plaintextStart: TextFlow?, el: El<State>, edit: TextEdit, isSingle: Bool, display: String) {
        style.byParagraphStart = nil
        let plaintext = el.textDirByParagraph && edit.forcedDir == nil
        guard !isSingle, edit.multiline, !edit.isSecure, style.wrap != .ellipsis, style.maxLines == 0,
              plaintext || !style.lineLayouts.isEmpty || display.utf8.contains(0x0a) else { return }
        if plaintext {
            style.direction = nil
            style.byParagraphStart = plaintextStart ?? .ltr
        } else {
            let flow = style.direction ?? (Direction.of(display) == .rtl ? .rtl : .ltr)
            style.direction = flow
            style.byParagraphStart = flow
        }
    }

    static func resolveText<State>(
        el: borrowing El<State>,
        rawText: String?,
        isSecure: Bool,
        fallbackDirection: TextFlow? = nil,
        innerHeight: Float? = nil
    ) -> ElResolvedText {
        var style = el.textStyle
        if style.usesColumns {
            if el.hasEditLens || isSecure {
                style.textColumns = .single
            } else if style.textColumns.columnPolicy == .sequential {
                let padding = el.layout.padding.top + el.layout.padding.bottom
                var cap: Float?
                if case let .points(h) = el.layout.height { cap = h }
                if case let .points(h) = el.layout.maxHeight { cap = min(cap ?? h, h) }
                if let height = innerHeight, height >= 0 {
                    style.columnHeight = height
                } else {
                    style.columnHeight = cap.map { max(0, $0 - padding) }
                }
            }
        }
        if isSecure { style.lineLayouts = [] }
        if (el.runtimeExtra("htmlWrapAnywhere") as? Bool == true) || (el.runtimeExtra("shell.wrapAnywhere") as? Bool == true) {
            style.wrapAnywhere = true
            if style.wrap == .noWrap {
                style.wrap = .wrap
            }
        }
        if let fallbackDirection, style.direction == nil {
            style.direction = fallbackDirection
        }

        // Unwrapped labels align the whole layout within their box during painting. Their
        // individual lines start at their paragraph's leading edge.
        if style.wrap == .noWrap || el.isTruncateFadeEnabled {
            style.align = .leading
        }

        let authored: String
        if let rawText {
            authored = rawText
        } else if let rawSpans = el.richSpans, !rawSpans.isEmpty {
            if rawSpans.count == 1 {
                authored = rawSpans[0].text
            } else {
                var total = 0
                for sp in rawSpans { total += sp.text.utf8.count }
                var joined = ""
                joined.reserveCapacity(total)
                for sp in rawSpans { joined.append(sp.text) }
                authored = joined
            }
        } else {
            authored = ""
        }
        let isHiddenSecure = isSecure && !el.isRevealed && !authored.isEmpty
        let caseMap = isHiddenSecure ? nil : el.staticTextProjection(authored)
        let displayedText = isHiddenSecure ? "••••••••••••" : caseMap?.displayed ?? authored
        let resolvedSpans: [TextSpan]?
        if !isHiddenSecure, el.compactSpans != nil {
            // A color-only label is still rich text for the host measurer.
            // A single neutral run carries that distinction without walking
            // any of the producer's ranges or storing them on the layout.
            resolvedSpans = [TextSpan(displayedText)]
        } else if !isHiddenSecure, let rawSpans = el.richSpans, !rawSpans.isEmpty {
            if let caseMap {
                var cursor = 0
                var previousEnd = 0
                resolvedSpans = rawSpans.compactMap { span in
                    cursor += span.text.utf8.count
                    let end = caseMap.displayedOffset(forSourceUTF8Offset: cursor, up: true)
                    guard end > previousEnd else { return nil }
                    var mapped = span
                    mapped.text = utf8Substring(displayedText, byteRange: previousEnd..<end)
                    previousEnd = end
                    return mapped
                }
            } else {
                resolvedSpans = rawSpans
            }
        } else {
            resolvedSpans = nil
        }

        if !isHiddenSecure, let boxes = el._cold?.inlineBoxes, !boxes.isEmpty {
            style.inlineBoxSpacers = boxes.compactMap { entry in
                if let concealed = el.concealedOverride, concealed.contains(where: { $0.contains(entry.offset) }) {
                    return nil
                }
                var anchor = entry.offset
                if let live = el._cold?.liveTextLayout {
                    // Trailing slots follow the current end. Every other
                    // anchor remains at its original byte, floored only for
                    // the current sample if it now falls inside a scalar.
                    if anchor > 0 && anchor == live.placeholder.utf8.count {
                        anchor = authored.utf8.count
                    } else {
                        anchor = SelectionMath.floorCharBoundary(in: authored,
                            offset: min(max(anchor, 0), authored.utf8.count))
                    }
                }
                let at = caseMap?.displayedOffset(forSourceUTF8Offset: anchor) ?? anchor
                return InlineBoxRun(offset: at, box: entry.slot)
            }
            if let height = style.inlineBoxSpacers.map({ $0.box.height }).max(), height > style.resolvedLineHeight {
                style.lineHeight = height
            }
        }
        func displayRange(_ bytes: Range<Int>) -> Range<Int> {
            caseMap?.displayedRange(forSourceUTF8Range: bytes) ?? bytes
        }

        let rawPills = isHiddenSecure ? [] : el.pillChips
        let resolvedPills: [PillChip] = rawPills.compactMap { chip in
            var c = chip
            if let pc = el.pillColorsSpec {
                if c.style.background == PillStyle.default.background {
                    c.style.background = pc.bg
                }
                if c.style.color == nil, let fg = pc.fg {
                    c.style.color = fg
                }
            }
            c.range = displayRange(c.range)
            return c.range.isEmpty ? nil : c
        }

        if isHiddenSecure {
            style.noWrapRanges = []
        } else if !style.noWrapRanges.isEmpty {
            let mapped = style.noWrapRanges.map(displayRange)
            style.noWrapRanges = TextNoWrap.sanitize(mapped, in: displayedText)
        }
        // Per-span font family / OpenType features follow the displayed text (upstream `2bc25b066`).
        if isHiddenSecure {
            style.spanStyles = []
        } else if !style.spanStyles.isEmpty, caseMap != nil {
            style.spanStyles = SpanStyle.sanitize(style.spanStyles.compactMap { s in
                let r = displayRange(s.range)
                return r.isEmpty ? nil : s.withRange(r.lowerBound, r.upperBound)
            }, in: displayedText)
        }

        // Carry the same projected byte ranges into wrapping, elision and
        // decoration geometry, including boxes authored before a font change.
        if isHiddenSecure {
            style.spanBoxSpacers.removeAll()
        } else {
            if !style.spanBoxSpacers.isEmpty, caseMap != nil {
                style.spanBoxSpacers = style.spanBoxSpacers.compactMap { run in
                    guard run.start < run.end else { return nil }
                    let range = displayRange(Int(clamping: run.start)..<Int(clamping: run.end))
                    return range.isEmpty ? nil : SpanBoxRun(range, style: run.style)
                }
            }
            if let boxes = el._cold?.spanBoxes {
                for box in boxes {
                    let range = displayRange(box.range)
                    if !range.isEmpty { style.spanBoxSpacers.append(SpanBoxRun(range, style: box.style)) }
                }
            }
        }

        let resolvedRings: [(range: Range<Int>, color: Color, width: Float)] = isHiddenSecure ? [] : el.spanRingsSpec.compactMap { entry in
            let r = displayRange(entry.range)
            guard !r.isEmpty else { return nil }
            return (r, entry.color, entry.width)
        }

        let isPretty = (style.pretty ?? TextSystem.prettyWrap) &&
            !el.isWrapGreedy &&
            !isHiddenSecure &&
            style.align != .justified &&
            style.maxLines == 0 &&
            style.wrap == .wrap &&
            !el.isTruncateFadeEnabled

        return ElResolvedText(
            authoredText: authored,
            displayedText: displayedText,
            caseMap: caseMap,
            spans: resolvedSpans,
            pills: resolvedPills,
            spanRings: resolvedRings,
            style: style,
            advanceRun: isSecure || el.inheritsSecureText || caseMap != nil ? nil : el.advanceInRun,
            isSecure: isSecure || el.inheritsSecureText,
            maskedDisplay: isHiddenSecure,
            truncateFade: el.isTruncateFadeEnabled,
            truncateFadeEm: el.truncateFadeEm,
            pretty: isPretty
        )
    }

    /// Computes glyph clip and edge fade parameters when `truncateFade` overflows the element's inner box.
    static func truncateFadeParams<State>(
        el: El<State>,
        shaped: ShapedText,
        innerW: Float,
        innerH: Float,
        exactInnerWPx: Float? = nil,
        exactInnerHPx: Float? = nil,
        layoutInnerW: Float? = nil,
        layoutInnerH: Float? = nil,
        scaleVec: Vec2,
        pxScale: Float,
        textOriginX: Float,
        textOriginY: Float,
        baseClipPx: SIMD4<Float> // [x, y, width, height] in device px
    ) -> (
        glyphClip: SIMD4<Float>,
        glyphFadeLTRB: SIMD4<Float>,
        boxBoundsPx: SIMD4<Float>,
        refFade: SIMD4<Float>,
        refFadeOrigin: SIMD2<Float>,
        isTruncated: Bool
    ) {
        let sc = max(1e-4, scaleVec.x)
        let laidWidth = layoutInnerW ?? (innerW / sc)
        let outdent = el.textStyle.hasOutdent
        let fullWidthPx = (outdent ? shaped.lineExtent(scale: pxScale).upperBound : shaped.size.x) * pxScale
        let laidOutPx = max(0, laidWidth) * pxScale
        let boxX = textOriginX * pxScale
        let boxY = textOriginY * pxScale
        let boxW = max(0, innerW) * pxScale
        let boxH = max(0, innerH) * pxScale
        let exactW = max(0, exactInnerWPx ?? boxW)
        let overflows = (laidOutPx <= 0 && fullWidthPx > 0) ||
            (fullWidthPx > laidOutPx + 0.5 && fullWidthPx * sc > max(boxW, exactW) + 0.5 * sc)
        let laidOutHeight = max(0, layoutInnerH ?? innerH / max(scaleVec.y, 1e-4)) * pxScale
        let textHeight = shaped.size.y * pxScale
        let overflowsY = (laidOutHeight <= 0 && textHeight > 0) ||
            (el.liveText != nil && shaped.lineCount > 1 && textHeight > laidOutHeight + 0.5 &&
                textHeight * scaleVec.y > max(boxH, exactInnerHPx ?? boxH) + 0.5 * scaleVec.y)
        guard overflows || overflowsY else {
            return (baseClipPx, .zero, .zero, .zero, .zero, false)
        }
        let isRtl: Bool
        if let dir = shaped.forcedDirection ?? el.textStyle.direction {
            isRtl = (dir == .rtl)
        } else {
            isRtl = shaped.primaryIsRTL
        }
        // Only clip overflowing axes. Outdents are permitted past the
        // content inset on the leading edge of the line.
        let padding = el.textContentInsets(scale: pxScale)
        let left = outdent && !isRtl ? padding.left * sc * pxScale : 0
        let right = outdent && isRtl ? padding.right * sc * pxScale : 0
        let boxBoundsPx = SIMD4<Float>(overflows ? boxX - left : baseClipPx.x,
                                        overflowsY ? boxY : baseClipPx.y,
                                        overflows ? boxX + boxW + right : baseClipPx.x + baseClipPx.z,
                                        overflowsY ? boxY + boxH : baseClipPx.y + baseClipPx.w)
        let x0 = max(baseClipPx.x, boxBoundsPx.x)
        let y0 = max(baseClipPx.y, boxBoundsPx.y)
        let x1 = min(baseClipPx.x + baseClipPx.z, boxBoundsPx.z)
        let y1 = min(baseClipPx.y + baseClipPx.w, boxBoundsPx.w)
        let clipped = SIMD4<Float>(x0, y0, max(0, x1 - x0), max(0, y1 - y0))
        guard overflows && el.isTruncateFadeEnabled else {
            return (clipped, .zero, boxBoundsPx, .zero, .zero, overflows || overflowsY)
        }
        let fadeW = min(65_504, max(0, el.textStyle.size * el.truncateFadeEm * scaleVec.x * pxScale),
                        max(0, boxBoundsPx.z - boxBoundsPx.x))
        let fadeLeft = (el.textStyle.align == .trailing) != isRtl
        let fadeLTRB = fadeLeft ? SIMD4<Float>(fadeW, 0, 0, 0) : SIMD4<Float>(0, 0, fadeW, 0)
        let refFade: SIMD4<Float>
        let refFadeOrigin: SIMD2<Float>
        if fadeW > 0 {
            let dirX: Float = fadeLeft ? 1.0 : -1.0
            refFade = SIMD4<Float>(dirX, 0, 1.0 / max(1, fadeW), 0)
            refFadeOrigin = SIMD2<Float>(fadeLeft ? boxBoundsPx.x : boxBoundsPx.z, boxY)
        } else {
            refFade = .zero
            refFadeOrigin = .zero
        }
        return (clipped, fadeLTRB, boxBoundsPx, refFade, refFadeOrigin, true)
    }
}
