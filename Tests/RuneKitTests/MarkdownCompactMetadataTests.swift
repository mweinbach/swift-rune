import Testing
@testable import Rune
@testable import RuneKit

@Suite("Compact Markdown metadata and highlights")
struct MarkdownCompactMetadataTests {
    @Test func highlightOverridesAllocateOnlyWhenNeeded() {
        #expect(MemoryLayout<MarkdownHighlight>.stride <= 16)
        for value in [MarkdownHighlight(), .current()] {
            #expect(!value.hasOverrides)
            for width: Float in [0, -0.0, -1, .nan, .infinity] {
                let empty = value.ring(.white, width)
                let cleared = value.ring(.white, 2).ring(.black, width)
                for match in [empty, cleared] {
                    #expect(!match.hasOverrides)
                    #expect(match == value)
                    #expect(match.hashValue == value.hashValue)
                }
            }
        }
        let active = MarkdownHighlight.current()
        #expect(active != .match())
        let bg = active.bg(.white)
        #expect(bg.ring(.black, 1.5).ring(.black, 0) == bg)
        let zero = active.pad(0).radius(0).vpad(0)
        let negative = active.pad(-0.0).radius(-0.0).vpad(-0.0)
        #expect(zero == negative)
        #expect(zero.hashValue == negative.hashValue)
        let full = bg.fg(.black).pad(3).radius(4).vpad(1.5).key("match-0").ring(.white, 2)
        #expect(full.hasOverrides)
        #expect(full == MarkdownHighlight(bg: .white, fg: .black, ringColor: .white, ringWidth: 2,
                                          pad: 3, radius: 4, vpad: 1.5, current: true, key: "match-0"))
        var copy = full
        copy.key = "other"
        #expect(full.key == "match-0")
        #expect(copy != full)
        copy = bg
        copy.bg = nil
        #expect(!copy.hasOverrides)
        #expect(copy == active)
    }

    @Test func countSpillPreservesExactValuesAndRequiresOnlyOneAllocationPerTriple() {
        #expect(MarkdownPreBlock.inlineBytes <= 32)
        #expect(MemoryLayout<MarkdownPreItem>.stride <= 48)
        let digest = MarkdownDigest128(lo: 1, hi: 2)
        var spillBytes: Int?
        let counts: [(UInt32, UInt32, UInt32)] = [
            (0, 0, 0), (65_534, 65_534, 65_534), (65_534, 65_535, 65_536),
            (65_535, 0, 0), (0, 0, 65_535), (.max, 100_000, 70_000)
        ]
        for (src, diff, task) in counts {
            let block = MarkdownPreBlock(digest: digest, flags: 7, links: [], srcN: src,
                                         diffN: diff, taskN: task, dir: .rtl)
            let item = MarkdownPreItem(digest: digest, flags: 7, links: [], srcN: src,
                                       diffN: diff, taskN: task, dir: .rtl, inner: [])
            #expect([block.srcN, block.diffN, block.taskN] == [src, diff, task])
            #expect([item.srcN, item.diffN, item.taskN] == [src, diff, task])
            #expect(block.dir == .rtl && item.dir == .rtl)
            #expect(block.flags == 7 && item.flags == 7)
            if max(src, diff, task) < 65_535 {
                #expect(block.heapBytes() == 0)
                #expect(item.coldBytes == 0)
            } else {
                if spillBytes == nil { spillBytes = block.heapBytes() }
                #expect(block.heapBytes() > 0)
                #expect(block.heapBytes() == spillBytes)
                #expect(item.coldBytes == spillBytes)
            }
        }
    }

    @MainActor @Test func parserPopulatesSparseMetadataAndRendersItsSubtrees() throws {
        let source = """
        Plain paragraph.
        # Plain heading
        ```rust
        fn main() {}
        ```
        ```diff
        -old
        +new
        ```
        ---
        Paragraph with [link](https://example.com/a).
        > Quoted plain line.
        - Plain item
        - Item with [nested](https://example.com/b) and:
          ```txt
          code
          ```
        | Head | [Url](https://example.com/h) |
        | --- | --- |
        | Cell | [Row](https://example.com/r) |
        """
        let doc = MarkdownParser.parseDocument(source)
        let meta = MarkdownMemoMeta.precomputeBlocks(doc.blocks, maps: doc.maps)
        try #require(meta.count == 9)
        for plain in meta.prefix(5) {
            #expect(plain.heapBytes() == 0)
            #expect(plain.links.isEmpty && plain.items.isEmpty && plain.inner.isEmpty)
            #expect(plain.table == nil)
        }
        #expect(meta[2].srcN == 1)
        #expect(meta[3].diffN == 1)
        #expect(meta[5].links == ["https://example.com/a"])
        #expect(meta[5].heapBytes() > 0)
        let quote = meta[6]
        #expect(quote.inner.count == 1)
        #expect(quote.inner.first?.heapBytes() == 0)
        #expect(quote.heapBytes() > MarkdownPreBlock.allocationBytes)
        let list = meta[7]
        try #require(list.items.count == 2)
        #expect(list.items[0].coldBytes == 0)
        #expect(list.items[1].coldBytes > 0)
        #expect(list.srcN == 1 && list.taskN == 2)
        #expect(list.links == ["https://example.com/b"])
        #expect(list.heapBytes() > quote.heapBytes())
        #expect(meta[8].table?.rows.count == 1)
        #expect(meta[8].links.count == 2)
        #expect(meta[8].heapBytes() > MemoryLayout<MarkdownPreTable>.stride)

        let runtime = Runtime(state: source, viewport: Vec2(600, 800)) { text, _ in
            col().w(600).child(Markdown(text).render(.neutral(dark: true)))
        }
        _ = runtime.frame(at: 0)
        let visible = runtime.elements().compactMap(\.text).joined(separator: "\n")
        for needle in ["Plain paragraph.", "Plain heading", "Quoted plain line.", "Plain item", "Cell"] {
            #expect(visible.contains(needle))
        }
    }
}
