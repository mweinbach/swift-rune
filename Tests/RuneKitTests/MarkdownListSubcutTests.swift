import Rune
@testable import RuneKit
import Testing

@Suite("Incremental Markdown list parsing")
struct MarkdownListSubcutTests {
    private func compare(_ source: String, streaming: Bool, in cache: MarkdownDocCache) throws {
        let saved = cache.cachedWithMeta(source, dialect: .init(), streaming: streaming)
        let whole = streaming ? MarkdownTailStream.parseStreaming(source, dialect: .init())
                              : MarkdownParser.parseDocument(source)
        try #require(saved.doc == whole, "Mismatch for \(source.debugDescription), streaming \(streaming)")
        let fresh = MarkdownMemoMeta.precomputeBlocks(whole.blocks, maps: whole.maps)
        #expect(saved.meta.map(\.digest) == fresh.map(\.digest))
        #expect(saved.meta.map(\.flags) == fresh.map(\.flags))
        #expect(saved.meta.map(\.dir) == fresh.map(\.dir))
        #expect(saved.meta.map(\.links) == fresh.map(\.links))
        #expect(saved.meta.map { $0.items.map(\.digest) } == fresh.map { $0.items.map(\.digest) })
        // The cache tracks the retained buffers, whose capacity may differ
        // from those of a freshly allocated syntax tree.
        let bytes = MarkdownCacheBytes.suffix(saved.doc, saved.meta, blockIndex: 0, sourceIndex: 0)
        #expect(cache.cachedChildBytes(source, streaming: streaming) == bytes)
    }

    @Test func longListReparsesOnlyTheMutableSuffix() throws {
        var source = "# Long list\n\n"
        for i in 0..<220 {
            source += "- Item \(i) with **bold** and `code_\(i)`\n"
            if i.isMultiple(of: 10) {
                source += "  - Nested child \(i).a\n  - Nested child \(i).b\n"
            }
        }
        source += "\nClosing paragraph after list.\n"
        let cache = MarkdownDocCache()
        let bytes = Array(source.utf8)
        for start in stride(from: 0, to: bytes.count, by: 24) {
            _ = cache.streamCached(String(decoding: bytes.prefix(start + 24), as: UTF8.self))
        }
        #expect(cache.fullParseCount <= 4)
        #expect(cache.incrementalExtendCount > 200)
        #expect(cache.reparsedBytes < 20 * bytes.count)
        try compare(source, streaming: true, in: cache)
    }

    @Test(arguments: [false, true])
    func eachPrefixMatchesWholeParse(streaming: Bool) throws {
        for source in [
            "1. first\n2. second\n   - nested a\n   - nested b\n3. third\n1) split list\n\nAfter.\n",
            "- [x] done\n- [~] active\n- [ ] open\n  ```rs\n  let x = 1;\n  ```\n- [x] final\n",
            "- dash 1\n- dash 2\n* star 1\n* star 2\n",
            "- see [ref]\n- item two\n- item three\n\n[ref]: https://example.com\n",
            "- [x] forêt\n- [ ] 🫐\n  - [~] 嵌套\n- fin\n",
        ] {
            let cache = MarkdownDocCache()
            var prefix = ""
            for scalar in source.unicodeScalars {
                prefix.unicodeScalars.append(scalar)
                try compare(prefix, streaming: streaming, in: cache)
            }
        }
    }

    @Test func settledBlocksAndSettledItemsShareMetadata() throws {
        let cache = MarkdownDocCache()
        let source = "Intro paragraph.\n\n- item 0\n- item 1\n- item 2\n  open"
        let first = cache.streamCachedWithMeta(source)
        let next = cache.streamCachedWithMeta(source + " extended")
        try #require(first.meta.count == 2 && next.meta.count == 2)
        #expect(first.meta[0] === next.meta[0])
        try #require(first.meta[1].items.count == 3 && next.meta[1].items.count == 3)
        for i in 0..<2 {
            let prior = try #require(first.meta[1].items[i].inner.first)
            #expect(prior === next.meta[1].items[i].inner.first)
        }
        #expect(first.meta[1].items.last?.digest != next.meta[1].items.last?.digest)
        #expect(next.doc.cuts.contains { $0.listItems == 2 && $0.listTight })
    }

    @Test(arguments: [false, true])
    func transitionsRespectTheEnclosingListsTightness(streaming: Bool) throws {
        for (base, tail, nestedIndex) in [
            ("- alpha\n  2. nested\n- beta\n", "\n- gamma\n", 0),
            ("- alpha\n\n- beta\n", "- gamma\n  2. nested\n", 2),
        ] {
            let cache = MarkdownDocCache()
            try compare(base, streaming: streaming, in: cache)
            try compare(base + tail, streaming: streaming, in: cache)
            let full = cache.cachedWithMeta(base + tail, dialect: .init(), streaming: streaming)
            guard case let .list(_, items) = full.doc.blocks.first else {
                Issue.record("Expected a list")
                continue
            }
            try #require(items.count == 3)
            #expect(items[nestedIndex].contains { if case .list(2, _) = $0 { true } else { false } })
        }
    }

    @MainActor @Test(arguments: [false, true])
    func readOnlyTasksRebuildOnlyTheNewlySettledItem(withHandler: Bool) {
        struct State { var src: String }
        var source = ""
        for i in 0..<24 {
            let box = ["[x]", "[~]", "[ ]"][i % 3]
            source += "- \(box) Task item \(i)\n"
        }
        source += "- [ ] Streaming tail"
        let rt = Runtime(state: State(src: source), viewport: Vec2(640, 600)) { state, _ in
            var markdown = Markdown(state.src).streaming(true).key("tasks-md").view(for: State.self)
            if withHandler {
                markdown = markdown.onTask { _, _, _, _ in }.tasksReadOnly(true)
            }
            return col().wFull().child(markdown.render(.neutral(dark: true)))
        }
        _ = rt.frame(at: 0)
        Markdown.resetBlockBuilds()
        rt.update { state, _ in state.src += " more words" }
        _ = rt.frame(at: 1 / 60)
        #expect(Markdown.blockBuilds == 0)
        Markdown.resetBlockBuilds()
        rt.update { state, _ in state.src += "\n- [ ] Brand new item" }
        _ = rt.frame(at: 2 / 60)
        #expect(Markdown.blockBuilds == 1)
        #expect(rt.elements().contains { $0.text == "Brand new item" })
    }
}
