extension Array {
    /// Drop construction-time slack before a buffer is retained across frames.
    mutating func trimMemoCapacity() {
        guard capacity > count else { return }
        self = isEmpty ? [] : withUnsafeBufferPointer { Array($0) }
    }
}

extension El {
    /// The actual font epoch, inherited direction, language and smoothing
    /// are validated when a memoized label is borrowed for measurement.
    internal func staticMemoLabel(scale: Float) -> TextShapeKey? {
        guard plainText != nil || richSpans != nil, !isSecure, !hasEditLens,
              !hasPillPresentation, pillChips.isEmpty, inlineIcons.isEmpty,
              textCaseValue == nil, !hasStaticRangeProjection, spanRingsSpec.isEmpty,
              liveText == nil, advanceInRun == nil, !isTruncateFadeEnabled,
              textStyle.maxLines == 0, textStyle.wrap != .ellipsis else { return nil }
        let label = ElDisplayResolver.resolveText(el: self, rawText: plainText, isSecure: false)
        let text: String
        if plainText != nil, let spans = label.spans {
            text = spans.map(\.text).joined()
        } else {
            text = label.displayedText
        }
        guard !text.isEmpty else { return nil }
        return TextShapeKey(authText: text, spans: label.spans, pills: label.pills,
                            style: label.style, pixelScale: scale, fontEpoch: 0,
                            languageTag: nil, maxWidth: nil, pretty: label.pretty)
    }

    internal mutating func trimMemoText() {
        if let spans = _cold?.richSpans, spans.capacity > spans.count {
            var compact = spans
            compact.trimMemoCapacity()
            ensureCold().richSpans = compact
        }
        if var portal = _cold?.portalData, !portal.entries.isEmpty {
            portal.entries.trimMemoCapacity()
            for i in portal.entries.indices {
                portal.entries[i].content.sealMemo()
            }
            ensureCold().portalData = portal
        }
    }

    /// Seal the root before it escapes to the cache. Wrapping a memo as
    /// another memo shares its existing child buffer and retained payload.
    @discardableResult
    internal mutating func sealMemo() -> Bool {
        trimMemoText()
        let scale = MemoScope.current?.geometry.pixelScale ?? 1
        if let key = staticMemoLabel(scale: scale) {
            ensureCold().memoLabelKey = key
        } else if _cold?.memoLabelKey != nil {
            ensureCold().memoLabelKey = nil
        }
        if let sealed = memoLayoutChildren, sealed.matches(children) { return false }
        if children.isEmpty {
            if memoLayoutChildren != nil { memoLayoutChildren = nil }
            children.trimMemoCapacity()
        } else {
            let rootData = _cold
            let sealed = MemoLayoutChildren(scanning: &children, compact: true, rootData: rootData)
            memoLayoutChildren = sealed
        }
        return true
    }
}
