import Rune
@testable import RuneKitMarkdownLargeBench
import Testing

@Suite("Markdown tab cache")
struct MarkdownTabCacheTests {
    @MainActor @Test func activeTabFlipReusesTheShapedGuideWithoutResting() {
        let guide = MarkdownLargeBenchFixture.generateGuideScaled(
            minBytes: 32_000, minCodeBlocks: 6, minTableRows: 16)
        let runtime = Runtime(
            state: MarkdownLargeBenchState(doc: guide), viewport: Vec2(900, 700),
            pixelScale: 1, systemDark: true, view: RuneKitMarkdownLargeBenchApp.view)
        _ = runtime.frame(at: 0)
        #expect(runtime.textSystem.cachedLayoutCount > 60)
        runtime.update { state, tx in
            tx.instant()
            state.doc = nil
        }
        _ = runtime.frame(at: 1 / 60)
        let before = runtime.textSystem.shapedCount
        runtime.update { state, tx in
            tx.instant()
            state.doc = guide
        }
        _ = runtime.frame(at: 2 / 60)
        #expect(runtime.textSystem.shapedCount == before)
        runtime.update { state, tx in
            tx.instant()
            state.doc = nil
        }
        _ = runtime.frame(at: 3 / 60)
        runtime.rest()
    }
}
