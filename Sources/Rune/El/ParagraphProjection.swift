// Direction changes split eligible labels into independently keyed
// paragraphs. Each paragraph owns its text-relative metadata.
extension El {
    internal func resolvingParagraphDirections() -> Self {
        var source = self
        source.textDirByParagraph = true
        guard !hasEditLens, !isSecure, liveText == nil, advanceInRun == nil, !hasTextPath,
              !isTruncateFadeEnabled, textStyle.wrap != .ellipsis, textStyle.maxLines == 0,
              _cold?.inlineBoxes?.isEmpty != false, trailingLastLineSpec == nil else { return source }

        source = source.applyingIsolates()
        guard let string = source.staticProjectionSource else { return source }
        let ranges = splitParagraphUTF8Ranges(string)
        guard ranges.count > 1, source.canSplitReaderRanges(ranges) else { return source }
        let bytes = Array(string.utf8)
        var previous: Direction?
        var slices = [(text: String, resolved: Direction?, inherited: Bool)]()
        slices.reserveCapacity(ranges.count)
        for range in ranges {
            let text = String(decoding: bytes[range], as: UTF8.self)
            let own = Direction.of(text)
            previous = own ?? previous
            slices.append((text, previous, own == nil))
        }
        guard slices.dropFirst().contains(where: { $0.resolved != slices[0].resolved }) else { return source }

        let splitSpans = source.richSpans.map(splitRichSpansIntoParagraphs)
        var children = [Self]()
        children.reserveCapacity(ranges.count + source.children.count)
        for i in ranges.indices {
            var child = El<State>(direction: .row)
            child.keyId = "p\(i)"
            child.role = .text
            child.plainText = slices[i].text
            if let splitSpans { child.richSpans = splitSpans[i] }
            if let colors = source.compactSpans { child = child.spans(colors.clipRange(ranges[i])) }
            child.explicitDir = slices[i].inherited ? slices[i].resolved : .auto
            child.textStyle = source.textStyle
            child.textStyle.restrictLineLayout(to: i)
            child.textStyle.exactLines = true
            child.textColor = source.textColor
            if !source.textStyle.paragraphBlocks.isEmpty {
                child.textStyle.paragraphBlocks = source.textStyle.paragraphBlocks.indices.contains(i)
                    ? [source.textStyle.paragraphBlocks[i]] : []
            }
            children.append(source.projectingParagraph(child, range: ranges[i], first: i == 0, last: i + 1 == ranges.count))
        }
        children.append(contentsOf: source.children)

        if !source.textLinks.isEmpty {
            source.focusable = false
            source.textLinks = []
        }
        // Move selection to the paragraph labels before the parent loses
        // its text. Selection changes on a non-text container are ignored.
        source.setSelectable(false)
        if source.role == .text { source.role = .group }
        source.layout.direction = .column
        source.plainText = nil
        source.richSpans = nil
        source.children = children
        return source
    }

    private func projectingParagraph(_ piece: Self, range: Range<Int>, first: Bool, last: Bool) -> Self {
        let offset = range.lowerBound
        func local(_ span: Range<Int>) -> Range<Int>? {
            let start = max(offset, span.lowerBound)
            let end = min(range.upperBound, span.upperBound)
            return start < end ? (start - offset)..<(end - offset) : nil
        }
        var child = piece
        if let mode = textCaseValue { child = child.textCase(mode) }
        for (span, mode) in caseRangeOverrides {
            if let bounds = local(span) { child = child.textCaseRange(bounds, mode) }
        }
        for replacement in a11yReplacements {
            if let span = local(replacement.range) { child = child.a11yReplace(span, replacement.text) }
        }
        for span in uncopiedRanges {
            if let bounds = local(span) { child = child.uncopied(bounds) }
        }
        if let hidden = concealedOverride { child = child.conceal(hidden.compactMap(local)) }
        for replacement in replacementsOverride?.list ?? [] {
            if let span = local(replacement.range) { child = child.replaceRange(span, replacement.text) }
        }
        if isSelectable { child = child.selectable() }
        if let cursor = attachedCursor { child = child.cursor(cursor) }
        if let style = resolvedSelectionStyle { child = child.selectionStyle(style) }
        let breaks = copyBreaksPair
        if first && breaks.before != 1 || last && breaks.after != 1 {
            child = child.copyBreaks(first ? breaks.before : 1, last ? breaks.after : 1)
        }
        if first, let prefix = copyPrefixString { child = child.copyPrefix(prefix) }

        if let fills = _cold?.lineFills {
            child = child.lineFills(fills.compactMap { fill in local(fill.range).map(fill.withRange) })
        }
        if !textDecorations.isEmpty {
            child = child.textDecorations(textDecorations.compactMap { deco in local(deco.range).map(deco.withRange) })
        }
        if let highlights = textHighlights {
            child.textHighlights = highlights.compactMap { highlight in
                var result = highlight
                if highlight.isCaret {
                    let at = highlight.byteRange.lowerBound
                    guard at >= offset, at <= range.upperBound || last else { return nil }
                    let byte = min(range.upperBound, at) - offset
                    result.byteRange = byte..<byte
                } else {
                    guard let bounds = local(highlight.byteRange) else { return nil }
                    result.byteRange = bounds
                }
                return result
            }
        }
        if !spanRingsSpec.isEmpty {
            child.spanRingsSpec = spanRingsSpec.compactMap { ring in
                local(ring.range).map { ($0, ring.color, ring.width) }
            }
        }
        if !textStyle.spanStyles.isEmpty {
            child.textStyle.spanStyles = textStyle.spanStyles.compactMap { spec in
                local(spec.start..<spec.end).map { spec.withRange($0.lowerBound, $0.upperBound) }
            }
        }
        if !textStyle.noWrapRanges.isEmpty {
            child.textStyle.noWrapRanges = textStyle.noWrapRanges.compactMap(local)
        }
        if let boxes = _cold?.spanBoxes {
            child.ensureCold().spanBoxes = boxes.compactMap { entry in
                guard let bounds = local(entry.range) else { return nil }
                var style = entry.style.withOpenEdges(
                    start: entry.range.lowerBound < range.lowerBound, end: range.upperBound < entry.range.upperBound)
                // An edge split by a hard break is interior to the same span.
                // Avoid a second horizontal inset or rounded cap there.
                if entry.range.lowerBound < range.lowerBound {
                    style.padLeft = 0
                    if style.corners.count == 4 { style.corners[0] = 0; style.corners[3] = 0 }
                }
                if range.upperBound < entry.range.upperBound {
                    style.padRight = 0
                    if style.corners.count == 4 { style.corners[1] = 0; style.corners[2] = 0 }
                }
                return (bounds, style)
            }
        }
        if !pillChips.isEmpty {
            child.runtimeExtras["pillChips"] = pillChips.compactMap { pill -> PillChip? in
                guard offset <= pill.range.lowerBound, pill.range.upperBound <= range.upperBound,
                      let bounds = local(pill.range) else { return nil }
                var projected = pill
                projected.range = bounds
                return projected
            }
        }
        if !inlineIcons.isEmpty {
            child.runtimeExtras["inlineIcons"] = inlineIcons.compactMap { icon -> InlineIcon? in
                guard range.contains(icon.byteOffset) else { return nil }
                var projected = icon
                projected.byteOffset -= offset
                return projected
            }
        }
        if let stroke = textStrokeSpec { child = child.textStroke(stroke.width, stroke.color) }
        if !textShadowSpecs.isEmpty { child = child.textShadows(textShadowSpecs) }
        if let gradient = textGradientSpec { child = child.textGradient(gradient) }
        if !textHelpRanges.isEmpty {
            child.textHelpRanges = textHelpRanges.compactMap { help in local(help.range).map(help.withRange) }
        }
        for link in textLinks {
            guard let bounds = local(link.byteRange) else { continue }
            var projected = link
            projected.byteRange = bounds
            child = child.link(projected)
        }
        if !child.textLinks.isEmpty {
            child.handlers.onLink = handlers.onLink
            child.handlers.onLinkSecondary = handlers.onLinkSecondary
            child.handlers.onLinkHover = handlers.onLinkHover
            child.handlers.onLinkFocus = handlers.onLinkFocus
            child.ensureCold().linkCursor = _cold?.linkCursor
            child.ensureCold().linkMenuEnabled = _cold?.linkMenuEnabled ?? true
        }
        if a11yDisabled { child = child.disabled() }
        if focusOptOut { child.focusOptOut = true; child.focusable = false }
        return child
    }
}
