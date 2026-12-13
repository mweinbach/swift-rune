import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Markdown input transforms and exact authored positions")
struct MarkdownTransformTests {
    private typealias Edit = MarkdownInputEdit
    private typealias Transform = MarkdownInputTransform

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var inputs: [String] = []
        func record(_ input: String) { lock.withLock { inputs.append(input) } }
        var all: [String] { lock.withLock { inputs } }
    }

    @Test func identityAndValidationUseExactUtf8EvenForCanonicallyEquivalentStrings() throws {
        let source = "aébc"
        let noop = Transform { _ in [.delete(-1..<0), .insert(at: 2, "bad"), .delete(2..<3), .delete(4..<99),
                                     .init(1..<3, "é"), .insert(at: 1, "")] }
        #expect(noop.apply(source) == nil)
        #expect(Markdown(source).inputTransform(noop).document() == Markdown(source).document())
        let edit = Transform { _ in [.insert(at: 0, "!"), .init(1..<3, "e\u{301}"), .init(1..<4, "overlap"),
                                   .insert(at: 0, "?"), .delete(3..<4), .delete(4..<5)] }
        let applied = try #require(edit.apply(source))
        #expect(applied.text.utf8.elementsEqual("!?ae\u{301}".utf8))
        #expect(applied.edits == [.init(raw: 0..<0, output: 0..<2), .init(raw: 1..<3, output: 3..<6),
                                  .init(raw: 3..<5, output: 6..<6)])
        #expect(Edit(0..<1, "é") != Edit(0..<1, "e\u{301}"))
    }

    @Test func sourceMapsKeepReplacementsWholeAndSkipInsertedOnlyText() throws {
        let source = "hi é!"
        let transform = Transform { _ in [.init(3..<5, "ab"), .insert(at: 0, "BEFORE ")] }
        let md = Markdown(source).inputTransform(transform)
        #expect(md.plainText() == "BEFORE hi ab!")
        #expect(md.find("BEFORE").isEmpty)
        #expect(md.find("a") == [3..<5])
        #expect(md.find("hi") == [0..<2])
        #expect(md.find("!") == [5..<6])
        #expect(MarkdownRendered(source, dialect: .init(), transform: transform).find(source, "a") == [[3..<5]])
        #expect(Markdown.find(source, "a", transform: transform) == [[3..<5]])
        #expect(md.document() == MarkdownParser.parseDocument(source, transform: transform))
    }

    @Test func listTasksNestedQuotesAndHighlightsKeepRawByteOffsets() throws {
        let raw = "See ![cat](x) here.\n\n- [ ] buy milk\n\n> end"
        let rewrite = Transform { text in
            guard let pos = text.utf8.firstIndex(of: 33) else { return [] }
            let i = text.utf8.distance(from: text.utf8.startIndex, to: pos)
            return [.init(i..<(i + 9), "[image: cat]")]
        }
        let md = Markdown(raw).inputTransform(rewrite)
        let doc = md.document()
        #expect(md.find("cat") == [4..<13])
        #expect(md.find("here") == [14..<18])
        #expect(md.find("milk") == [31..<35])
        #expect(md.find("end") == [39..<42])
        #expect(doc.tasks.compactMap { $0?.markerOffset } == [23])
        #expect(doc.blockStarts == [0, 21, 37])
        guard case let .inline(map)? = doc.maps.first, case let .para(text)? = doc.blocks.first else {
            Issue.record("No paragraph")
            return
        }
        #expect(map.mapRanges([4..<13], in: text.text) == [4..<16])
    }

    @Test func cachedEditsRunOnTheChangedTailAndKeysInvalidateExactMatches() {
        let cache = MarkdownDocCache()
        let log = Log()
        func policy(_ tag: String) -> Transform {
            Transform { source in
                log.record(source)
                _ = cache.docCached("reentrant")
                return source.utf8.enumerated().compactMap { i, byte in
                    byte == 126 ? Edit(i..<(i + 1), tag) : nil
                }
            }.key(tag)
        }
        let raw = "stable ~\n\nsecond ~\n\nthird ~"
        for stream in [true, false] {
            cache.reset()
            func parse(_ text: String, _ revision: String) -> MarkdownParsedDoc {
                let transform = policy(revision)
                return stream ? cache.streamCached(text, dialect: .init(), transform: transform)
                              : cache.docCached(text, dialect: .init(), transform: transform)
            }
            let start = log.all.count
            let doc = parse(raw, "apple")
            #expect(doc == parse(raw, "apple"))
            #expect(log.all.count == start + 1)
            let grown = parse(raw + " and ~", "apple")
            #expect(cache.incrementalExtendCount == 1)
            #expect(log.all.last == "second ~\n\nthird ~ and ~")
            #expect(MarkdownPlain.render(grown).contains("third apple and apple"))
            #expect(MarkdownPlain.render(doc).contains("third apple"))
            #expect(!MarkdownPlain.render(doc).contains("and"))
            #expect(parse(raw, "orange") != doc)
            #expect(log.all.last == raw)
        }
    }

    @Test func transformedReferenceDefinitionReparsesEarlierLinks() throws {
        let t = Transform { input in
            guard input.hasSuffix("resolve") else { return [] }
            return [Edit((input.utf8.count - 7)..<input.utf8.count, "[foo]: /link")]
        }
        let cache = MarkdownDocCache()
        let raw = "[foo]\n\nstable\n\n"
        let old = cache.streamCached(raw, dialect: .init(), transform: t)
        let new = cache.streamCached(raw + "resolve", dialect: .init(), transform: t)
        guard case let .para(first)? = old.blocks.first, case let .para(last)? = new.blocks.first else {
            Issue.record("No reference paragraph")
            return
        }
        #expect(first.links.isEmpty)
        #expect(last.links.map(\.url) == ["/link"])
        #expect(cache.fullParseCount == 2)
        #expect(cache.incrementalExtendCount == 0)
    }

    @Test func appendingAcrossInsertedBoundariesAgreesWithFullDocument() {
        let t = Transform { raw in
            raw.utf8.enumerated().compactMap { pos, byte in
                byte == 64 ? Edit(pos..<(pos + 1), "**note**\n\n") : nil
            }
        }
        let raw = "lead\n\n@tail\n\n@last\n"
        let cache = MarkdownDocCache()
        for end in raw.indices {
            let prefix = String(raw[..<end])
            let result = cache.docCached(prefix, dialect: .init(), transform: t)
            #expect(result == MarkdownParser.parseDocument(prefix, transform: t))
        }
    }
}
