import Foundation

private struct FontDemandRun {
    let range: Range<Int>
    let names: [String]
    let weight: Float
    let italic: Bool
    let mono: Bool
    let hidden: Bool
}

private extension TextSystem {
    /// Use the same byte boundaries as span, script and emoji routing.
    /// A Latin-only interval must not fetch a configured emoji family.
    func demandRuns(_ text: String, style: TextStyle, spans: [TextSpan], pills: [PillChip]) -> [FontDemandRun] {
        let families = families()
        let typography = RunTypography(text: text, spans: spans, style: style)
        let languages = ParagraphLanguages(text, chosen: language)
        let scripts = ParagraphScriptFamilies(languages, system: self, style: style)
        let runs = scriptRuns(text, registered: scripts.registered)
        let fallbacks = onDemandFonts.fallbackFamilies
        let emoji = emojiFamily.map { FontFamily.namedCandidates(in: $0, singleLiteral: false) } ?? []
        let length = text.utf8.count
        var cuts = [0, length]
        for span in languages.overrides {
            cuts.append(span.bytes.lowerBound)
            cuts.append(span.bytes.upperBound)
        }
        var offset = 0
        for span in spans {
            let end = offset + span.text.utf8.count
            if span.monospace || span.weight != nil || span.italic || span.size != nil {
                cuts.append(offset)
                cuts.append(end)
            }
            offset = end
        }
        for span in typography.styles where span.spanFamily != nil {
            cuts.append(span.start)
            cuts.append(span.end)
        }
        for run in runs { cuts.append(run.range.lowerBound); cuts.append(run.range.upperBound) }
        let emojiRuns = emoji.isEmpty ? [] : emojiRanges(text)
        for range in emojiRuns {
            cuts.append(range.lowerBound)
            cuts.append(range.upperBound)
        }

        // Bare icon pills replace hidden source bytes. The family can still
        // be mentioned there, but those bytes do not need fallback glyphs.
        let hidden = pills.filter(\.isBare).map(\.range)
        for range in hidden {
            for index in [range.lowerBound, range.upperBound] where 0 < index && index < length {
                let i = text.utf8.index(text.utf8.startIndex, offsetBy: index)
                if text.utf8[i] & 0xC0 != 0x80 { cuts.append(index) }
            }
        }
        cuts.sort()
        var answer = [FontDemandRun]()
        var spanIndex = 0, spanEnd = spans.first?.text.utf8.count ?? 0
        var script = 0, emojiIndex = 0
        for (start, end) in zip(cuts, cuts.dropFirst()) where start < end && end <= length {
            while spanIndex < spans.count, start >= spanEnd {
                spanIndex += 1
                if spanIndex < spans.count { spanEnd += spans[spanIndex].text.utf8.count }
            }
            while script < runs.count && runs[script].range.upperBound <= start { script += 1 }
            while emojiIndex < emojiRuns.count && emojiRuns[emojiIndex].upperBound <= start { emojiIndex += 1 }
            let span = spanIndex < spans.count ? spans[spanIndex] : nil
            let selected = typography.at(start)?.spanFamily?.fontFamily ?? span?.fontFamily?.fontFamily
                ?? (span?.monospace == true ? .monospace : style.family)
            #if os(WASI) && RUNE_BROWSER_TEXT
            let stack = selected.browserStack(sans: families.sans, mono: families.mono)
            #else
            let stack = selected.stack(sans: families.sans, mono: families.mono)
            #endif
            var names = FontFamily.namedCandidates(in: stack, singleLiteral: false)
            if case .custom(let literal) = selected, !literal.utf8.contains(44),
               !literal.contains("\""), !literal.contains("'"), !names.contains(literal) {
                names.append(literal)
            }
            if script < runs.count, runs[script].range.contains(start), let extra = scripts.at(start)[runs[script].tag] {
                names.append(contentsOf: extra)
            }
            if emojiIndex < emojiRuns.count && emojiRuns[emojiIndex].contains(start) {
                names.append(contentsOf: emoji)
            }
            names.append(contentsOf: fallbacks)
            let skip = (span?.size ?? style.size) <= 0.002 || hidden.contains { $0.contains(start) }
            answer.append(FontDemandRun(range: start..<end, names: names, weight: span?.weight ?? style.weight,
                                        italic: style.italic || span?.italic == true,
                                        mono: selected.isMonospace, hidden: skip))
        }
        return answer
    }
}

extension TextSystem {
    func requestOnDemandFonts(_ text: String, style: TextStyle, spans: [TextSpan]?, pills: [PillChip]) {
        guard !text.isEmpty && onDemandFonts.hasIdle else { return }
        onDemandFonts.request { state in
            let available = state.rules.filter { state.slots[$0.slot].status == .idle }
            let named = available.filter { $0.font.family != nil }
            let fallbacks = available.filter { $0.font.family == nil }
            let runs = demandRuns(text, style: style, spans: spans ?? [], pills: pills)
            var selection = localFontSelection ?? LocalFontSelection()
            #if !os(WASI)
            // Unscoped systems load the built-ins through their native shaper.
            // Reuse their SFNT coverage for range tests, without replacing
            // a locally registered family or a downloaded subset.
            if !isIsolated, !fallbacks.isEmpty || named.contains(where: { !$0.font.unicodeRanges.isEmpty }) {
                let bundled = SharedFontSet.bundled.selection
                for (key, faces) in bundled.faces where selection.faces[key] == nil { selection.faces[key] = faces }
            }
            #endif
            var chosen = Set<Int>()
            var requested: [Int] = []
            func request(_ index: Int) {
                if chosen.insert(index).inserted { requested.append(index) }
            }
            func scalars(_ run: FontDemandRun) -> Substring.UnicodeScalarView {
                let start = text.utf8.index(text.utf8.startIndex, offsetBy: run.range.lowerBound)
                let end = text.utf8.index(start, offsetBy: run.range.count)
                return text[start..<end].unicodeScalars
            }
            if !named.isEmpty {
                for run in runs {
                    for rule in named where !chosen.contains(rule.slot) {
                        let font = rule.font
                        guard let family = font.family,
                              font.matchesWeight(run.weight), font.matchesItalic(run.italic),
                              run.names.contains(where: { LazyFont.sameFamily($0, family) }) else { continue }
                        if font.unicodeRanges.isEmpty {
                            request(rule.slot)
                            continue
                        }
                        let local = selection.coverage(families: [family], weight: run.weight, italic: run.italic)
                        if scalars(run).contains(where: { font.matchesChar($0) && !local.covers($0) }) {
                            request(rule.slot)
                        }
                    }
                }
            }
            // Only the selected weight and style can satisfy a missing glyph.
            // A different font with wider coverage in the same family does not.
            if !fallbacks.isEmpty {
                for run in runs where !run.hidden {
                    let active = fallbacks.filter { !chosen.contains($0.slot)
                        && $0.font.matchesWeight(run.weight) && $0.font.matchesItalic(run.italic) }
                    guard !active.isEmpty else { continue }
                    let faces = selection.coverage(families: run.names, weight: run.weight, italic: run.italic)
                    for scalar in scalars(run) {
                        guard active.contains(where: { !chosen.contains($0.slot) && $0.font.matchesChar(scalar) }),
                              !faces.covers(scalar), !onDemandPlatformCovers(scalar, mono: run.mono) else { continue }
                        for rule in active where rule.font.matchesChar(scalar) { request(rule.slot) }
                    }
                }
            }
            return requested
        }
    }
}
