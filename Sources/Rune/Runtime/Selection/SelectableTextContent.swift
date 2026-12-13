/// Selection and shaping share displayed UTF-8 offsets. Copying translates both ends back
/// to the authored text, including a selection that ends inside an expanded letter.
internal struct SelectableTextContent {
    let displayed: String
    let source: TextCaseMapping?
    let uncopied: [Range<Int>]
}

internal extension El {
    var selectableAuthoredText: String? {
        isSelectable ? markableAuthoredText : nil
    }

    /// A view may still name a quote after disabling interactive selection.
    /// Fields and secure labels never participate in custom text highlights.
    var markableDisplayedText: String? {
        guard !isSecure, let raw = markableAuthoredText else { return nil }
        return staticTextProjection(raw)?.displayed ?? raw
    }

    private var markableAuthoredText: String? {
        guard !hasEditLens else { return nil }
        if let positioned = _cold?.positionedTextPayload { return positioned.text }
        return liveText?.get() ?? plainText ?? richSpans?.map(\.text).joined()
    }

    var selectableContent: SelectableTextContent? {
        guard let raw = selectableAuthoredText else { return nil }
        let source = staticTextProjection(raw)
        let uncopied = uncopiedRanges
        return SelectableTextContent(displayed: source?.displayed ?? raw, source: source,
            uncopied: source.map { map in uncopied.map { map.displayedRange(forSourceUTF8Range: $0) } } ?? uncopied)
    }
}
