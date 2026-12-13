import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Markdown links in rendered prose")
struct MarkdownTextLinksTests {
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []

        func add(_ text: String) { lock.withLock { values.append(text) } }

        func take() -> [String] {
            lock.withLock {
                defer { values.removeAll() }
                return values
            }
        }
    }

    private static func mentions(_ run: String, label: String = "Block 410, parcel 8") -> [MarkdownTextLink] {
        let bytes = Array(run.utf8)
        var output: [MarkdownTextLink] = []
        let patterns: [(String, String, String?)] = [
            ("@410/8", "parcel:410/8", label), ("#123", "issue:123", nil),
            ("FOO-42", "ticket:FOO-42", nil), ("@very-long-id", "short", "OK"),
        ]
        for (pattern, target, replacement) in patterns {
            for i in bytes.indices where bytes[i...].starts(with: pattern.utf8) {
                let link = Markdown.TextLink(i..<(i + pattern.utf8.count), target)
                output.append(replacement.map(link.text) ?? link)
            }
        }
        return output
    }

    private func text(_ inline: MarkdownInline, _ range: Range<Int>) -> String {
        String(decoding: Array(inline.text.utf8)[range], as: UTF8.self)
    }

    private func policy(_ key: Int = 1, calls: Calls? = nil) -> MarkdownTextLinks {
        Markdown("").textLinks(key) { run in
            calls?.add(run)
            return Self.mentions(run)
        }.textLinksWire!
    }

    @Test func existingLinksAutolinksAndCodeStayIntact() throws {
        let source = "See #123, FOO-42, `@123 #123`, [keep #123](https://example.com), "
            + "https://example.com/FOO-42 and **bold #123**."
        guard case let .para(inline) = Markdown(source).blocks().first else {
            Issue.record("Missing paragraph")
            return
        }
        let result = try #require(policy().link(inline))
        #expect(result.edits.isEmpty)
        let linked = result.inline
        #expect(linked.text == inline.text)
        #expect(linked.links.map(\.url) == [
            "issue:123", "ticket:FOO-42", "https://example.com", "https://example.com/FOO-42", "issue:123",
        ])
        let targets = linked.links.map { $0.start..<$0.end }
        #expect(targets.map { text(linked, $0) } == [
            "#123", "FOO-42", "keep #123", "https://example.com/FOO-42", "#123",
        ])
        #expect(linked.spans.filter { $0.style == .link }.map { $0.start..<$0.end } == targets)
    }

    @Test func emphasisDoesNotSplitRuns() throws {
        let source = "Check **see @410/8 now** and *@410*/8 and ~~@410/8~~."
        guard case let .para(inline) = Markdown(source).blocks().first else {
            Issue.record("Missing paragraph")
            return
        }
        let calls = Calls()
        let result = try #require(policy(calls: calls).link(inline))
        #expect(calls.take() == ["Check see @410/8 now and @410/8 and @410/8."])
        let linked = result.inline
        #expect(linked.text == "Check see Block 410, parcel 8 now and Block 410, parcel 8 and Block 410, parcel 8.")
        #expect(result.edits.count == 3)
        func labels(_ style: MarkdownInlineStyle) -> [String] {
            linked.spans.filter { $0.style == style }.map { text(linked, $0.start..<$0.end) }
        }
        #expect(labels(.strong) == ["see Block 410, parcel 8 now"])
        #expect(labels(.strike) == ["Block 410, parcel 8"])
        #expect(labels(.em) == [])
    }

    @Test func validatesRangesAndHandlesUnorderedAdjacentMatches() throws {
        let rule = Markdown("").textLinks(1) { run in
            [
                .init(-1..<0, "negative"), .init(0..<0, "empty"),
                .init(0..<(run.utf8.count + 1), "invalid"), .init(2..<4, "mid-char"),
                .init(7..<9, "empty-rep").text(""),
                .init(12..<17, "target:world").text("Earth"),
                .init(9..<11, "target:b"), .init(7..<9, "target:a").text("Alpha"),
                .init(7..<9, "duplicate"), .init(8..<10, "overlap"), .init(14..<17, "overlap"),
            ]
        }
        let linked = try #require(rule.textLinksWire?.link(.init(text: "héllo @a@b world"))?.inline)
        #expect(linked.text == "héllo Alpha@b Earth")
        #expect(linked.links.map(\.url) == ["target:a", "target:b", "target:world"])
        #expect(linked.links.map { text(linked, $0.start..<$0.end) } == ["Alpha", "@b", "Earth"])
    }

    @Test func imagesCodeAndMathAreExcluded() {
        let cache = MarkdownDocCache()
        for (source, expected) in [
            ("*![@410/8](pic.png)* and @410/8", "@410/8 and Block 410, parcel 8"),
            ("*@410/8* and @410/8", "Block 410, parcel 8 and Block 410, parcel 8"),
            ("Value $@410/8$ vs @410/8.", "Value $@410/8$ vs Block 410, parcel 8."),
        ] {
            let linked = cache.cachedWithMeta(source, dialect: .init(), streaming: false, textLinks: policy())
            guard case let .para(inline) = linked.doc.blocks.first else {
                Issue.record("Missing paragraph for \(source)")
                continue
            }
            #expect(inline.text == expected)
            #expect(inline.links.count == (source.hasPrefix("*@") ? 2 : 1))
        }
        let calls = Calls()
        _ = cache.cachedWithMeta("    @410/8\n\n    #123", dialect: .init(), streaming: false,
                                 textLinks: policy(19, calls: calls))
        #expect(calls.take().isEmpty)
    }

    @Test func replacementMapsPreserveHighlightsAtEverySourceOffset() {
        let cache = MarkdownDocCache()
        let source = "See @410/8, *@410*/8 and @very-long-id after."
        let linked = cache.cachedWithMeta(source, dialect: .init(), streaming: false, textLinks: policy())
        guard case let .para(inline) = linked.doc.blocks.first, case let .inline(map) = linked.doc.maps.first else {
            Issue.record("Missing map")
            return
        }
        #expect(inline.text == "See Block 410, parcel 8, Block 410, parcel 8 and OK after.")
        for (pattern, labels) in [("@410/8", ["Block 410, parcel 8", "Block 410, parcel 8"]),
                                  ("@very-long-id", ["OK"]), ("after", ["after"])] {
            let matches = MarkdownFind.find(source, pattern, .sensitive)
            let highlights = matches.flatMap { map.mapRanges($0, in: inline.text) }
            #expect(highlights.map { text(inline, $0) } == labels)
        }
        let reused = "See @410/8 end.\n\nSee @410/8 end."
        let doc = cache.cachedWithMeta(reused, dialect: .init(), streaming: false, textLinks: policy())
        let matches = MarkdownFind.find(reused, "@410/8", .sensitive)
        #expect(matches.count == 2)
        #expect(doc.meta[0].digest == doc.meta[1].digest)
        for index in matches.indices {
            guard case let .para(para) = doc.doc.blocks[index], case let .inline(mapping) = doc.doc.maps[index] else {
                Issue.record("Missing block")
                return
            }
            #expect(mapping.mapRanges(matches[index], in: para.text).map { text(para, $0) } == ["Block 410, parcel 8"])
            #expect(mapping.mapRanges(matches[1 - index], in: para.text).isEmpty)
        }
    }

    @Test func nestedProseAndTableRowsShareOnlyTheRenderedEdits() {
        let cache = MarkdownDocCache()
        let source = "> - @410/8\n> - second\n\nCol | B\n---|---\nA @410/8|ok\nA @410/8|ok"
        let calls = Calls()
        let doc = cache.cachedWithMeta(source, dialect: .init(), streaming: false, textLinks: policy(56, calls: calls))
        guard case let .quote(children) = doc.doc.blocks.first, case let .list(_, groups) = children.first,
              case let .para(first) = groups.first?.first, case let .table(table) = doc.doc.blocks.last else {
            Issue.record("Missing quote, list or table")
            return
        }
        #expect(first.text == "Block 410, parcel 8")
        #expect(table.rows.map { $0[0].text } == ["A Block 410, parcel 8", "A Block 410, parcel 8"])
        #expect(calls.take().filter { $0 == "A @410/8" }.count == 1)
        _ = cache.cachedWithMeta(source + "\nB @410/8|new", dialect: .init(), streaming: false,
                                 textLinks: policy(56, calls: calls))
        #expect(calls.take() == ["B @410/8", "new"])
    }

    @Test func policiesDoNotChangeTheSharedParse() {
        let cache = MarkdownDocCache()
        let source = "Unique text_links cache test: @410/8 and #123."
        let calls = Calls()
        let other = Markdown("").textLinks(42) { run in calls.add("other"); return [] }.textLinksWire
        for rule in [other, policy(42, calls: calls), policy(42, calls: calls), policy(43, calls: calls)] {
            _ = cache.cachedWithMeta(source, dialect: .init(), streaming: false, textLinks: rule)
        }
        #expect(calls.take() == ["other", source, source])
        let raw = cache.cachedWithMeta(source, dialect: .init(), streaming: false)
        guard case let .para(para) = raw.doc.blocks.first else { Issue.record("Missing paragraph"); return }
        #expect(para.text == source)
        #expect(para.links.isEmpty)
        #expect(MarkdownFind.find(source, "@410/8", .sensitive).count == 1)
    }

    @Test func streamingOnlyRelinksTheArrivingBlockUntilPolicyChanges() {
        struct App {
            var source = "Settled para with @410/8 here.\n\n"
                + "- Settled list item @410/8\n- Second settled item\n\n"
                + "| Col |\n| --- |\n| Settled cell @410/8 |\n\nTrailing open block "
            var revision = 1
        }
        let calls = Calls()
        let rt = Runtime<App>(state: App(), viewport: Vec2(520, 480)) { value, _ in
            let revision = value.revision
            return Markdown(value.source).streaming().textLinks(revision) { run in
                calls.add(run)
                return Self.mentions(run, label: "Parcel v\(revision)")
            }.onLink { (_: inout App, _: String, _: inout Tx) in }
                .onLinkKey(1).build(Kit.neutral(dark: false)).key("md")
        }
        _ = rt.frame(at: 0)
        #expect(!calls.take().isEmpty)
        rt.update(at: 1) { value, tx in tx.instant(); value.source += "with @410/8" }
        _ = rt.frame(at: 1)
        #expect(calls.take() == ["Trailing open block with @410/8"])
        rt.update(at: 2) { value, tx in tx.instant(); value.revision = 2 }
        _ = rt.frame(at: 2)
        let text = rt.elements().compactMap(\.text).joined(separator: "\n")
        #expect(text.contains("Parcel v2"))
        #expect(!text.contains("Parcel v1"))
    }
}

extension MarkdownTextLinksTests {
    @Test func noChangeResultsDoNotPinParseBuffersAndReleasedOwnersAreSwept() throws {
        let cache = MarkdownLinkCache()
        let linker = policy()
        let owner = MarkdownDocumentGeneration()
        weak var probe: MarkdownPreBlock?
        do {
            let doc = MarkdownParser.parseDocument("No mentions anywhere.")
            let meta = MarkdownMemoMeta.precomputeBlocks(doc.blocks, maps: doc.maps)
            probe = meta.first
            let result = linker.apply(doc, meta, chunks: MarkdownChunkIndex(), generation: owner, cache: cache)
            #expect(result.doc == doc)
            #expect(result.meta.first === probe)
            guard case .unchanged = cache.get(owner, policy: linker.id) else {
                Issue.record("An unchanged parse should be a weak identity hit.")
                return
            }
        }
        #expect(probe == nil)
        #expect(cache.recentCount == 1)
        var generations = (0..<6).map { _ in MarkdownDocumentGeneration() }
        for generation in generations {
            cache.save(generation, policy: linker.id, result: .unchanged)
        }
        cache.trim()
        #expect(cache.recentCount == 4)
        #expect(cache.get(owner, policy: linker.id) == nil)
        #expect(cache.get(generations[0], policy: linker.id) == nil)
        #expect(cache.get(generations[5], policy: linker.id) != nil)
        generations.removeAll()
        cache.trim()
        #expect(cache.recentCount == 0)
        #expect(cache.recentCapacity == 0)
        cache.save(owner, policy: linker.id, result: .unchanged)
        cache.rest()
        #expect(cache.recentCapacity == 0)
    }

    @Test func missingTableRowMetadataIsRebuiltWhenLinksChange() throws {
        let source = "| Header |\n|---|\n| See @410/8 |\n"
        let doc = MarkdownParser.parseDocument(source)
        let meta = MarkdownMemoMeta.precomputeBlocks(doc.blocks, maps: doc.maps)
        let original = try #require(meta.first)
        let incomplete = MarkdownPreBlock(digest: original.digest, flags: original.flags,
                                          links: [], srcN: 0, taskN: 0, dir: nil)
        let cache = MarkdownLinkCache()
        let owner = MarkdownDocumentGeneration()
        let linker = policy(0x1347)
        let expected = linker.apply(doc, meta, chunks: .init(), generation: .init(), cache: .init())
        for _ in 0..<2 {
            let result = linker.apply(doc, [incomplete], chunks: .init(), generation: owner, cache: cache)
            #expect(result.doc == expected.doc)
            #expect(result.meta.first?.digest == expected.meta.first?.digest)
            #expect(result.meta.first?.table?.rows.count == 1)
            #expect(result.doc != doc)
        }
        guard case .changed = cache.get(owner, policy: linker.id) else {
            Issue.record("Changed documents should retain resolved rows by live generation.")
            return
        }
    }
}
