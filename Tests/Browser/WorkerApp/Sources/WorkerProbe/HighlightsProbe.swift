#if os(WASI) && RUNE_BROWSER_ASSETS
import RuneHighlights

private let highlightedRust = "/* note */\nfn main() { let α = \"🎉\"; }\n"
@MainActor private var pendingGuest: HighlightSession?
nonisolated(unsafe) private var lexerWakes = 0

@MainActor @_cdecl("rune_lexer_probe")
public func runeLexerProbe(_ operation: Int32) -> Int32 {
    let lex = Highlighter()
    switch operation {
    case 0:
        guard lex.highlight(highlightedRust, language: .plain).isEmpty,
              !lex.highlight(highlightedRust, language: .auto).isEmpty,
              lex.heapBytes == 0, webReadyGeneration() == 0 else { return -1 }
        setWebWaker { lexerWakes += 1 }
        return 1
    case 1:
        let fallback = lex.highlight(highlightedRust, language: .auto)
        let first = lex.highlightChecked(highlightedRust, language: .rust)
        guard first.provisional, first.tokens == fallback else { return -2 }
        var session = HighlightSession(.rust, highlightedRust)
        session.flush()
        guard session.stamp.lexerDigest.hasSuffix(":auto-fallback"),
              session.docTokensInLines(0..<session.lineCount) == fallback else { return -3 }
        pendingGuest = session
        return 2
    case 2:
        guard webReadyGeneration() > 0 else { return 0 }
        guard webReadyGeneration() == UInt64(lexerWakes), var session = pendingGuest else { return -4 }
        let examples = [
            highlightedRust,
            "/* note */\nfn other() { let α = \"🎉\"; }\n",
            "// note */\nfn other() { let α = \"🎉\"; }\n",
            "/* text\nopen",
            "/* text\nmore */\nfn",
        ]
        // Submit each distinct input, then read the same inputs again to
        // distinguish a pending response from a completed cache hit.
        var pending = false
        for input in examples {
            let checked = lex.highlightChecked(input, language: .rust)
            if checked.provisional {
                guard checked.tokens == lex.highlight(input, language: .auto) else { return -13 }
                pending = true
            }
        }
        if pending { return 0 }
        guard lex.heapBytes == 0 else { return -14 }
        setWebHighlightsURL("  highlights.wasm\n")
        setWebHighlightsURL("\t")
        guard !lex.highlightChecked(highlightedRust, language: .rust).provisional else { return -15 }
        session.flush()
        guard session.phase == .ready, session.stamp.lexerDigest == HighlightSession.lexerDigest,
              session.revision == 1 else { return -5 }
        let dedicated = lex.highlight(highlightedRust, language: .rust)
        guard !dedicated.isEmpty, dedicated != lex.highlight(highlightedRust, language: .auto),
              session.docTokensInLines(0..<session.lineCount) == dedicated else { return -6 }
        let original = session
        do {
            try session.applyEdit(.fromLineBytes(.init(1, 3), .init(1, 7), "other"))
            session.flush()
            guard session.text == "/* note */\nfn other() { let α = \"🎉\"; }\n",
                  original.text == highlightedRust,
                  session.docTokensInLines(0..<session.lineCount) == lex.highlight(session.text, language: .rust)
            else { return -7 }
            guard session.freezeIfReady(), session.text.hasPrefix("/* note */") else { return -8 }
            try session.applyByteEdit(0..<2, "//")
            session.flush()
            guard !session.isCompact, session.docTokensInLines(0..<session.lineCount)
                  == lex.highlight(session.text, language: .rust) else { return -9 }
            var stream = HighlightStream(language: .rust)
            for input in ["/* text\nopen", "/* text\nmore */\nfn", highlightedRust] {
                guard stream.highlight(input) == lex.highlight(input, language: .rust) else { return -10 }
            }
            pendingGuest = nil
            return 3
        } catch { return -11 }
    case 6: return Int32(clamping: lexerWakes)
    default: return -12
    }
}
#endif
