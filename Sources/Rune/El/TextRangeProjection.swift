public extension El {
    /// Apply a case override to an authored UTF-8 byte range. Later overrides win where
    /// ranges overlap, regardless of where the whole-text case was set.
    func textCaseRange(_ range: Range<Int>, _ mode: TextCase) -> Self {
        textCaseRanges([(range, mode)])
    }

    func textCaseRanges(_ ranges: [(Range<Int>, TextCase)]) -> Self {
        guard !ranges.isEmpty, let source = staticProjectionSource else { return self }
        var cases = caseRangeOverrides
        let count = cases.count
        for (range, mode) in ranges {
            let start = max(0, min(source.utf8.count, range.lowerBound))
            let end = max(0, min(source.utf8.count, range.upperBound))
            guard start < end, DisplayTransforms.floorCharBoundary(source, start) == start,
                  DisplayTransforms.floorCharBoundary(source, end) == end else { continue }
            cases.append((start..<end, mode))
        }
        guard count != cases.count else { return self }
        var copy = self
        copy.runtimeExtras[EditDisplayTransformKey.cases] = cases
        return copy
    }

    /// A changing string can keep a whole-label case. Byte range projections require the
    /// authored string to remain stable.
    func liveText(_ handle: LiveText, file: StaticString = #fileID, line: UInt = #line,
                  column: UInt = #column) -> Self {
        bindLiveText(handle, reflow: false, source: .init(file: file, line: line, column: column))
    }

    /// Bind changing text and reflow the retained layout when its intrinsic
    /// size or first baseline changes. Fixed boxes only need paint updates.
    func liveTextReflow(_ handle: LiveText, file: StaticString = #fileID, line: UInt = #line,
                        column: UInt = #column) -> Self {
        bindLiveText(handle, reflow: true, source: .init(file: file, line: line, column: column))
    }

    private func bindLiveText(_ handle: LiveText, reflow: Bool, source: LiveTextLayout.Source) -> Self {
        if let reason = liveTextConflict {
            #if DEBUG
            PerfWarn.liveTextIgnored(site: source.location, reason: reason)
            #endif
            return self
        }
        guard let placeholder = _cold?.liveTextLayout?.placeholder ?? plainText else { return self }
        var copy = self
        copy.liveText = handle
        copy.ensureCold().liveTextLayout = LiveTextLayout(placeholder: placeholder, reflow: reflow, source: source)
        copy.plainText = handle.get()
        return copy
    }
}

internal struct LiveTextLayout {
    struct Source {
        let file: StaticString
        let line: UInt
        let column: UInt
        var location: String { "\(file):\(line):\(column)" }
    }
    var placeholder: String
    var reflow: Bool
    let source: Source
}

internal extension El {
    var supportsLiveText: Bool { liveTextConflict == nil }

    /// A dynamic source can replace the entire UTF-8 string. Offsets in
    /// authored rich content then point at unrelated or invalid bytes.
    var liveTextConflict: String? {
        if hasEditLens { return "it is an editable text field" }
        if isSecure { return "it is marked .secure()" }
        if _cold?.positionedTextPayload != nil { return "it is a positionedText element" }
        if richSpans != nil { return "it has rich spans" }
        if plainText == nil { return "the element has no text" }
        if textReveal >= 0 { return "it has streaming .reveal(...)" }
        if advanceInRun != nil { return "it uses .advanceIn(...)" }
        if !textLinks.isEmpty { return "it has inline .link(...) spans" }
        if !textHelpRanges.isEmpty { return "it has .textHelp(...) ranges" }
        if !pillChips.isEmpty { return "it has inline .pill(...) chips" }
        if _cold?.isolates?.isEmpty == false { return "it has bidirectional .isolate(...) ranges" }
        if !spanRingsSpec.isEmpty { return "it has span border rings" }
        if !elStrikes.isEmpty { return "it has .strike(...) ranges" }
        if !textDecorations.isEmpty { return "it has text decorations" }
        if _cold?.spanBoxes?.isEmpty == false { return "it has .spanBox(...) ranges" }
        if !textStyle.noWrapRanges.isEmpty { return "it has .noWrapRange(...) ranges" }
        if !caseRangeOverrides.isEmpty { return "it has .textCaseRange(...) ranges" }
        if concealedOverride != nil { return "it has concealed ranges" }
        if replacementsOverride != nil { return "it has replacement ranges" }
        if !textStyle.spanStyles.isEmpty { return "it has .spanFamily(...) or .spanFeatures(...) ranges" }
        if textHighlights?.isEmpty == false { return "it has .textHighlight(...) ranges" }
        if _cold?.lineFills?.isEmpty == false { return "it has .lineFills(...)" }
        if !textStyle.paragraphBlocks.isEmpty { return "it has rich paragraph blocks" }
        if !uncopiedRanges.isEmpty { return "it has uncopied ranges" }
        if !a11yReplacements.isEmpty { return "it has accessibility replacement ranges" }
        if _cold?.trailingLastLine != nil { return "it has trailing content on the last line" }
        if hasLineWidgets { return "it has line widgets" }
        if !lineLayoutValues.isEmpty { return "it has per-line layout overrides" }
        if textStyle.textColumns.isActive { return "it has .textColumns(...)" }
        if hasTextPath { return "it has .textPath(...)" }
        return nil
    }

    var liveMeasurementText: String? {
        if let layout = _cold?.liveTextLayout, !layout.reflow { return layout.placeholder }
        return liveText?.get() ?? plainText
    }
}

internal extension El {
    var staticProjectionSource: String? {
        guard !hasEditLens, liveText == nil, !isSecure else { return nil }
        return plainText ?? richSpans?.map(\.text).joined()
    }

    var caseRangeOverrides: [(Range<Int>, TextCase)] {
        runtimeExtra(EditDisplayTransformKey.cases) as? [(Range<Int>, TextCase)] ?? []
    }

    var hasStaticRangeProjection: Bool {
        !caseRangeOverrides.isEmpty || concealedOverride != nil || replacementsOverride != nil
    }

    func staticTextProjection(_ source: String) -> TextCaseMapping? {
        guard !hasEditLens && !isSecure, textCaseValue != nil || hasStaticRangeProjection else { return nil }
        var projection = TextCaseMapping(
            source: source, defaultCase: textCaseValue, caseRanges: caseRangeOverrides,
            concealed: concealedOverride ?? [], replacements: replacementsOverride?.list ?? []
        )
        projection.sourceUncopied = uncopiedRanges
        return projection
    }

    mutating func clearRangeProjection() {
        guard _cold != nil else { return }
        if !a11yReplacements.isEmpty { runtimeExtras.removeValue(forKey: Self.a11yReplacementsKey) }
        guard hasStaticRangeProjection else { return }
        runtimeExtras.removeValue(forKey: EditDisplayTransformKey.cases)
        runtimeExtras.removeValue(forKey: EditDisplayTransformKey.concealed)
        runtimeExtras.removeValue(forKey: EditDisplayTransformKey.replacements)
    }

    mutating func remapRangeProjection(_ remap: (Range<Int>) -> Range<Int>) {
        if !a11yReplacements.isEmpty {
            runtimeExtras[Self.a11yReplacementsKey] = a11yReplacements.map { TextReplacement(remap($0.range), $0.text) }
        }
        if !caseRangeOverrides.isEmpty {
            runtimeExtras[EditDisplayTransformKey.cases] = caseRangeOverrides.map { (remap($0.0), $0.1) }
        }
        if let hidden = concealedOverride {
            runtimeExtras[EditDisplayTransformKey.concealed] = hidden.map(remap)
        }
        if var replacements = replacementsOverride {
            replacements.list = replacements.list.map { TextReplacement(remap($0.range), $0.text) }
            runtimeExtras[EditDisplayTransformKey.replacements] = replacements
        }
    }
}
