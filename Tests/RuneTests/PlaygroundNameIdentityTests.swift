import Testing
@testable import Rune

@Suite("Playground UTF-8 story and variant identifiers")
struct PlaygroundNameIdentityTests {
    private let first = "Caf\u{e9}"
    private let second = "Cafe\u{301}"

    private func host() -> Playground<Int> {
        Playground<Int>().enabled(true)
            .variant(second, name: first) { $0 = 1 }
            .variant(second, name: second) { $0 = 2 }
            .story(PlaygroundStory(path: first, makeState: { 5 }) { _, _, _ in text("first").key("card") })
            .story(PlaygroundStory(path: second, makeState: { 6 }) { count, _, _ in text("second \(count)").key("card") })
    }

    @Test func pendingAttachmentsSelectionAndStageKeepEachSpelling() throws {
        let playground = host()
        #expect(playground.stories.map { $0.variants.count } == [0, 2])
        try playground.openAt(story: second, variant: second)
        let selected = try #require(playground.currentStory)
        #expect(selected.path.utf8.elementsEqual(second.utf8))
        var sample = 0
        let variant = try #require(playground.currentVariant)
        variant.apply(&sample)
        #expect(sample == 2)

        let runtime = App<Int>("Pages", size: Vec2(1_024, 720), init: { 0 }) { _, _ in el() }
            .playground(playground)
            .headlessRuntime(size: Vec2(1_024, 720), env: Env(systemDark: false, scale: 1))
        try runtime.openPlayground(at: second, variant: second)
        #expect(runtime.playgroundElement("card")?.text == "second 2")
        try runtime.openPlayground(at: first)
        #expect(runtime.playgroundElement("card")?.text == "first")
    }

    @Test func matrixAndModuleReplacementChooseOnlyNamedPaths() {
        let playground = host()
        let cells = playground.evaluateVisualMatrix(
            initialState: { 8 }, axes: .init(themes: [false], renderPixels: false), storyPaths: [second])
        #expect(!cells.isEmpty)
        #expect(cells.allSatisfy { $0.storyPath.utf8.elementsEqual(second.utf8) })
        playground.page(first + "/Child") { _, _ in el() }
        playground.page(second + "/Child") { _, _ in el() }
        playground.replaceStories(prefix: second, with: [])
        let expected = [first, first + "/Child"].map { Array($0.utf8) }
        #expect(playground.stories.map { Array($0.path.utf8) } == expected)
        #expect(playground.liveSpec.orderedPages.map { Array($0.path.utf8) } == expected)
        #expect(playground.findStory(named: "CAFÉ") != nil)
    }
}
