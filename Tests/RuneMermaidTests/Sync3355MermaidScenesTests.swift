import Testing
import Rune
@testable import RuneMermaid

/// Upstream d869c611b / 675da8c0a: bounded Mermaid burst replay (`MAX_HELD_LINES = 12`).
@Suite("Sync3355 Mermaid Scenes Burst Tests")
struct Sync3355MermaidScenesTests {
    @Test("MAX_HELD_LINES is 12")
    func maxHeldLinesIsTwelve() {
        #expect(MermaidScenes.maxHeldLines == 12)
    }

    @Test("a cold multiline burst caps builds and caches the line before")
    func aColdMultilineBurstCapsBuildsAndCachesTheLineBefore() {
        MermaidScenes.clearCache()
        let style = MermaidTheme.neutral(dark: true)
        var src = "flowchart TD\n"
        for i in 0..<30 {
            src += "  N\(i)[Node \(i)] --> N\(i + 1)[Node \(i + 1)]\n"
        }
        src += "  N30 --> Tail"
        #expect((try? MermaidScenes.tryGrowing(src, theme: style, hover: nil).get()) != nil)
        #expect(MermaidScenes.buildCount == 2, "cold 32-line burst must only build before + last, never replay all 32 lines")
        // Subsequent tokens arriving on the last line reuse the cached line before and cost 1 build.
        let before = MermaidScenes.buildCount
        src += " --> Extra"
        #expect((try? MermaidScenes.tryGrowing(src, theme: style, hover: nil).get()) != nil)
        #expect(MermaidScenes.buildCount - before == 1, "subsequent token on last line reuses cached prefix")
    }

    @Test("a small diagram within MAX_HELD_LINES replays every line")
    func aSmallDiagramReplaysEveryLine() {
        MermaidScenes.clearCache()
        let style = MermaidTheme.neutral(dark: true)
        var src = "flowchart TD\n"
        for i in 0..<5 {
            src += "  N\(i) --> N\(i + 1)\n"
        }
        src += "  N5 --> Tail"
        #expect((try? MermaidScenes.tryGrowing(src, theme: style, hover: nil).get()) != nil)
        #expect(MermaidScenes.buildCount == 7, "a 7-line cold diagram replays each line so it lays out deterministically")
    }
}
