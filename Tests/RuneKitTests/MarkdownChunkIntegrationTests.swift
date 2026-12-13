import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown chunk integration")
struct MarkdownChunkIntegrationTests {
    private let kit = Kit.neutral(dark: true)

    private static func lines(_ count: Int) -> [String] {
        (0..<count).map { "Line \(String(format: "%02d", $0)) with **bold**." }
    }

    @Test func mixedBlocksKeepFlatGeometryAndAppendTrailingContentOnce() throws {
        var source = ""
        for i in 0..<70 {
            switch i % 9 {
            case 0: source += "# Heading \(i)\n\n"
            case 1: source += "Paragraph \(i) with **bold**, *em*, and `inline_code`.\n\n"
            case 2: source += "## Subheading \(i)\n\n"
            case 3: source += "- item \(i)a\n- item \(i)b\n\n"
            case 4: source += "> quoted block \(i) text\n\n"
            case 5: source += "```rust\nlet x_\(i) = \(i);\n```\n\n"
            case 6: source += "---\n\n"
            case 7: source += "مرحبا بالعالم\n\n"
            default: source += "12345\n\n"
            }
        }
        source += "Final settled text line"
        let style = MarkdownStyle.fromKit(kit).proseWidth(520).proseCenter(true)
        func layout(streaming: Bool) -> [ElementInfo] {
            let rt = Runtime(state: source, viewport: Vec2(720, 6_000)) { source, _ in
                let child: El<String> = Markdown(source).streaming(streaming).selectable()
                    .trailingOnLastLine(6, text("Tail").key("last"))
                    .render(style).key("md")
                return col().w(720).child(child)
            }
            _ = rt.frame(at: 0)
            return rt.elements()
        }
        let flat = layout(streaming: false), chunked = layout(streaming: true)
        #expect(chunked.filter { $0.key == "last" }.count == 1)
        for key in (0...70).map({ "b\($0)" }) + ["last"] {
            let a = try #require(flat.first { $0.key == key }?.rect)
            let b = try #require(chunked.first { $0.key == key }?.rect)
            for axis in 0..<4 { #expect(abs(a[axis] - b[axis]) < 0.01, "\(key) [\(axis)]") }
        }
    }

    @Test func perLeafKeysInvalidateOnOptionChangesPrefixEditsAndLateReferences() {
        struct State {
            var source: String
            var dark = true
            var selectable = true
            var autolink = false
            var pad: Float = 3.5
            var reveal: Float = 0
        }
        let source = (["See [late-ref] here.", "Visit https://example.com today.", "Use `code` chip."]
            + Self.lines(61) + ["CURRENT: Hello"]).joined(separator: "\n\n")
        let rt = Runtime(state: State(source: source), viewport: Vec2(720, 3_200)) { s, _ in
            let style = MarkdownStyle.neutral(dark: s.dark).inlineCodePad(s.pad)
            let node: El<State> = Markdown(s.source).streaming().selectable(s.selectable)
                .autolink(s.autolink).reveal(s.reveal).onLinkKey("links")
                .onLink { _, _, _ in }.render(style)
            return col().w(680).child(node.key("md"))
        }
        _ = rt.frame(at: 0)
        var t: Double = 0
        @discardableResult func step(_ edit: (inout State) -> Void) -> Int {
            t += 1.0 / 60
            Markdown.resetBlockBuilds()
            rt.update(at: t) { state, tx in edit(&state); tx.instant() }
            _ = rt.frame(at: t)
            return Markdown.blockBuilds
        }
        func firstText() -> String? {
            rt.elements().first { $0.key == "b0" && !$0.exiting }?.text?
                .replacingOccurrences(of: "\u{2066}", with: "")
                .replacingOccurrences(of: "\u{2069}", with: "")
        }
        #expect(step { $0.source += " one" } == 0)
        #expect(step { $0.dark = false } >= 64)
        #expect(step { $0.selectable = false } >= 64)
        #expect(step { $0.autolink = true } >= 64)
        #expect(step { $0.pad = 8 } >= 64)
        #expect(step { $0.reveal = 0.15 } >= 64)
        #expect(step { $0.source += " two" } == 0)
        #expect(step { $0.source = $0.source.replacingOccurrences(of: "See ", with: "Updated ") } == 32)
        #expect(firstText() == "Updated [late-ref] here.")
        #expect(step { $0.source += "\n\n[late-ref]" } == 1)
        #expect(step { $0.source += ": https://example.org/new" } > 0)
        #expect(firstText() == "Updated late-ref here.")
        step { $0.source = "One\n\nTwo\n\nThree" }
        #expect(rt.elements().contains { $0.path.hasSuffix("/@md/@b0") })
        #expect(!rt.elements().contains { !$0.exiting && $0.key == "b3" })
    }

    @Test func identicalDocumentsAndCustomBlockNamesKeepIndependentPaths() {
        let source = Self.lines(71).joined(separator: "\n\n")
        let rt = Runtime(state: [source, source, source], viewport: Vec2(1_400, 3_500)) { values, _ in
            var root: El<[String]> = row().wFull()
            for (i, key) in ["left", "right", "named"].enumerated() {
                var md = Markdown(values[i]).streaming()
                if i == 2 { md = md.blockKeys([(offset: 0, key: "named-first")]) }
                root = root.child(col().w(450).child(md.build(kit).key(key)))
            }
            return root
        }
        _ = rt.frame(at: 0)
        Markdown.resetBlockBuilds()
        rt.update(at: 0.05) { values, tx in values[1] += " RIGHT"; tx.instant() }
        _ = rt.frame(at: 0.05)
        #expect(Markdown.blockBuilds == 0)
        let els = rt.elements().filter { !$0.exiting }
        #expect(els.first { $0.path.hasSuffix("/@left/@g0/@c2/@b70") }?.text == "Line 70 with bold.")
        #expect(els.first { $0.path.hasSuffix("/@right/@g0/@c2/@b70") }?.text == "Line 70 with bold. RIGHT")
        #expect(els.contains { $0.path.hasSuffix("/@named/@named-first") })
        #expect(els.contains { $0.path.hasSuffix("/@named/@b70") })
    }

    @Test func copySpansRenderedAndSourceRangesAcrossALeafBoundary() throws {
        let lines = Self.lines(70) + ["End line"]
        let source = lines.joined(separator: "\n\n")
        for copySource in [false, true] {
            let rt = Runtime(state: source, viewport: Vec2(600, 4_000)) { source, _ in
                col().wFull().child(Markdown(source).streaming().selectable().copySource(copySource)
                    .build(kit).key("md"))
            }
            _ = rt.frame(at: 0)
            let a = try #require(rt.elements().first { $0.key == "b30" }?.rect)
            let b = try #require(rt.elements().first { $0.key == "b34" }?.rect)
            let start = Vec2(a[0] + 1, a[1] + a[3] * 0.5)
            let end = Vec2(b[0] + b[2] - 1, b[1] + b[3] * 0.5)
            rt.pointerDown(at: start, at: 0.01)
            rt.pointerMove(to: end, at: 0.02)
            rt.pointerUp(at: end, at: 0.03)
            _ = rt.frame(at: 0.04)
            func copy(at t: Double) -> String? {
                _ = rt.keyDown(KeyEvent(key: .command("c"), mods: RuneKitTestKey.primaryMods()), at: t)
                _ = rt.frame(at: t)
                return rt.clipboard.text
            }
            let partial = try #require(copy(at: 0.05))
            rt.update(at: 0.06) { _, tx in tx.selectAllText("md") }
            _ = rt.frame(at: 0.06)
            let whole = try #require(copy(at: 0.07))
            if copySource {
                #expect(partial == lines[30...34].joined(separator: "\n\n"))
                #expect(whole == source)
            } else {
                for i in 30...34 { #expect(partial.contains("Line \(i) with bold.")) }
                #expect(whole.hasPrefix("Line 00 with bold."))
                #expect(whole.hasSuffix("End line"))
            }
        }
    }

    @Test func soleOwnerAppendReusesTheASTMapAndMetadataBuffers() {
        let cache = MarkdownDocCache(capacity: 8, budgetBytes: 4 << 20, frameGeneration: { 0 })
        var source = Self.lines(201).joined(separator: "\n\n")
        func addresses() -> [UInt] {
            let parsed = cache.cachedWithChunks(source, dialect: .init(autolink: false), streaming: true)
            func base<T>(_ array: [T]) -> UInt {
                array.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
            }
            return [base(parsed.doc.blocks), base(parsed.doc.maps), base(parsed.meta), base(parsed.chunks.leaves)]
        }
        let first = addresses()
        source += " first"
        let second = addresses()
        source += " second"
        let third = addresses()
        #expect(first == second)
        #expect(second == third)
    }

    @Test func streamingPrefixIndexSharesMetadataAndRecomputesOnlyChangedSuffix() throws {
        let cache = MarkdownDocCache()
        var source = AppendableSource(sourceID: 721, initial: Self.lines(65).joined(separator: "\n\n"))
        func document() -> MarkdownTextLinks.Document {
            cache.cachedWithChunks(source.asStr(), dialect: .init(), streaming: true, streamKey: source.streamKey())
        }
        let first = document()
        let prefix = try #require(first.meta.first)
        #expect(first.chunks.leaves.count == 2 && first.chunks.groups.isEmpty)
        #expect(first.chunks.heapBytes >= MemoryLayout<MarkdownChunkIndex.Summary>.stride * 2)
        source.append(" continuing")
        let next = document()
        #expect(next.meta.first === prefix)
        #expect(next.chunks.leaves == first.chunks.leaves)
        #expect(next.chunks.rootDirection(next.meta) == next.meta.first { $0.dir != nil }?.dir)
        source.append("\n\n" + Self.lines(32).joined(separator: "\n\n"))
        let appended = document()
        #expect(appended.chunks.leaves.count == 3)
        #expect(Array(appended.chunks.leaves.prefix(2)) == first.chunks.leaves)
        #expect(appended.meta.first === prefix)
        source.replace("```diff\n-old\n+new\n```\n\n" + Self.lines(32).joined(separator: "\n\n"))
        let replaced = document()
        #expect(replaced.chunks.leaves.count == 1)
        #expect(replaced.chunks.leaves.first?.diffCount == 1)
        #expect(replaced.chunks.leaves.first?.sourceCount == 0)
        #expect(replaced.meta.first !== prefix)
    }
}
