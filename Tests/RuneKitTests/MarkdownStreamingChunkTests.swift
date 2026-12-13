import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Streaming Markdown chunk index")
struct MarkdownStreamingChunkTests {
    private static func paragraphs(_ count: Int) -> String {
        (0..<count).map { "P\($0): Check **Markdown** and keep the original content.\n\n" }.joined() + "CURRENT: hello"
    }

    private func render(_ count: Int) -> Runtime<String> {
        let kit = Kit.neutral(dark: true)
        let runtime = Runtime(state: Self.paragraphs(count), viewport: Vec2(1_100, 760)) { source, _ in
            let md: El<String> = Markdown(source).streaming().autolink(false).selectable()
                .reveal(0).build(kit).key("md")
            return col().key("viewport").wFull().hFull().scroll(.stickBottom()).child(md)
        }
        _ = runtime.frame(at: 0)
        return runtime
    }

    private func append(_ runtime: Runtime<String>, _ tail: String, at t: Double) {
        Markdown.resetBlockBuilds()
        Markdown.resetMemoLookups()
        runtime.update(at: t) { source, tx in source += tail; tx.instant() }
        _ = runtime.frame(at: t)
    }

    @Test func appendsNeedOneLookupPerSettledGroupLeafAndRemainingBlock() throws {
        for (settled, lookups) in [(512, 16), (2_048, 2), (1_057, 3)] {
            let runtime = render(settled)
            append(runtime, " Z01", at: 1.0 / 60)
            let builds = Markdown.blockBuilds
            let actual = Markdown.memoLookups
            #expect(builds == 0)
            #expect(actual == lookups)
            let tail = try #require(runtime.elements().first { $0.key == "b\(settled)" && !$0.exiting })
            #expect(tail.text == "CURRENT: hello Z01")
        }
    }

    @Test func crossingChunkBoundariesKeepsStableBlockPaths() throws {
        let runtime = render(63)
        func path(_ i: Int) throws -> String {
            try #require(runtime.elements().first { $0.key == "b\(i)" && !$0.exiting }?.path)
        }
        let b0 = try path(0), b32 = try path(32)
        #expect(b0.hasSuffix("/@md/@g0/@c0/@b0"))
        #expect(b32.hasSuffix("/@md/@g0/@c1/@b32"))
        append(runtime, "\n\nAnother paragraph", at: 0.1)
        #expect(try path(0) == b0)
        #expect(try path(32) == b32)
        #expect(try path(64).hasSuffix("/@md/@g0/@c2/@b64"))
        append(runtime, " token", at: 0.2)
        #expect(Markdown.blockBuilds == 0)
        #expect(Markdown.memoLookups == 2)
        runtime.update(at: 0.3) { text, tx in text = Self.paragraphs(1023); tx.instant() }
        _ = runtime.frame(at: 0.3)
        let b1022 = try path(1022)
        append(runtime, "\n\nNew group", at: 0.4)
        #expect(try path(0) == b0)
        #expect(try path(1022) == b1022)
        #expect(try path(1024).hasSuffix("/@md/@g1/@c0/@b1024"))
        append(runtime, " token", at: 0.5)
        #expect(Markdown.blockBuilds == 0)
        #expect(Markdown.memoLookups == 1)
    }
}
