import Testing
import Rune
@testable import RuneMermaid

@Suite("Mermaid Code Label Tests")
struct MermaidCodeTests {
    private func sliceBytes(_ text: String, _ range: Range<Int>) -> String {
        let utf8 = text.utf8
        let s = utf8.index(utf8.startIndex, offsetBy: range.lowerBound)
        let e = utf8.index(utf8.startIndex, offsetBy: range.upperBound)
        return String(decoding: utf8[s..<e], as: UTF8.self)
    }

    private func codeOf(_ s: String) -> [String] {
        let (text, code) = MermaidCode.split(s)
        return code.ranges.map { sliceBytes(text, $0) }
    }

    @Test("TypeScript steps read as code as a whole")
    func typescriptStepsReadAsCodeAsAWhole() {
        for s in [
            "tokens: readonly Token[]",
            "map((tok, i) => ...)",
            "past = tokens.slice(0, i + 1)",
            "scores = past.map(src => tok.isAmbiguous * src.isWater)",
            "weights = normalize(scores)",
            "delta = sum(weights[j] * past[j].isWater)",
            "{ ...tok, meansRiverEdge: tok.meansRiverEdge + delta }",
            "unavailableLayer",
            "fetch()",
        ] {
            let (text, code) = MermaidCode.split(s)
            #expect(code.whole, "\(s.debugDescription) reads as code")
            #expect(text == s)
        }
    }

    @Test("prose stays prose")
    func proseStaysProse() {
        for s in [
            "Event arrives",
            "Quiet for 25 s?",
            "Close stream",
            "location + project + worktree",
            "Retry (3x)",
            "Call fetch()",
            "x = 1",
            "e.g. later",
            "Version 2.5.1",
            "read / write",
            "iPhone and macOS",
            "and/or",
        ] {
            #expect(!MermaidCode.split(s).1.whole, "\(s.debugDescription) is prose")
        }
        #expect(MermaidCode.split("Event arrives").1.isEmpty)
        #expect(MermaidCode.split("Version 2.5.1").1.isEmpty)
        #expect(MermaidCode.split("iPhone and macOS").1.isEmpty)
    }

    @Test("paths and identifiers inside prose are code")
    func pathsAndIdentifiersInsideProseAreCode() {
        #expect(codeOf("environment.ts (available)") == ["environment.ts"])
        #expect(codeOf("local.ts + files.ts (stream, realpath)") == ["local.ts", "files.ts"])
        #expect(codeOf("host.ts ★") == ["host.ts"])
        #expect(codeOf("Call fetch()") == ["fetch()"])
        #expect(codeOf("GET /api/users") == ["/api/users"])
        #expect(MermaidCode.split("packages/core/src/environment").1.whole)
        #expect(MermaidCode.split("workerd.ts").1.whole)
    }

    @Test("backticks mark code and are taken out")
    func backticksMarkCodeAndAreTakenOut() {
        let (text, code) = MermaidCode.split("reads `config.toml` then `init()`")
        #expect(text == "reads config.toml then init()")
        #expect(code.ranges.map { sliceBytes(text, $0) } == ["config.toml", "init()"])
        #expect(!code.whole)

        let (t2, c2) = MermaidCode.split("`Plain words`")
        #expect(t2 == "Plain words")
        #expect(c2.whole)
        #expect(MermaidCode.split("one ` tick").0 == "one ` tick")
    }

    @Test("spans are mono with a pill only inside prose")
    func spansAreMonoWithAPillOnlyInsideProse() {
        let font = TextStyle(size: 13.0, weight: 400.0)
        let bg = Color.white.alpha(0.1)
        let (_, part) = MermaidCode.split("environment.ts (available)")
        let s = part.spans(font: font, pill: bg)
        #expect(s[0].monospace == true && s[0].background == bg && s[0].size == 12.0)

        let (_, whole) = MermaidCode.split("weights = normalize(scores)")
        #expect(whole.spans(font: font, pill: bg)[0].background == nil)
    }

    @Test("non-ASCII whitespace keeps valid UTF-8 span offsets")
    func nonAsciiWhitespaceKeepsValidUtf8SpanOffsets() {
        let (text, code) = MermaidCode.split("Billing\u{202F}API.ts")
        #expect(text == "Billing\u{202F}API.ts")
        #expect(code.ranges.map { sliceBytes(text, $0) } == ["API.ts"])
    }
}
