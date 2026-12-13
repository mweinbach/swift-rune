import Rune
import Testing
@testable import RuneKit

@Suite("Incremental Markdown code overflow")
struct MarkdownOverflowTests {
    private typealias Cache = MarkdownCodeOverflowCache

    private func overflows(
        _ text: String, width: Float = 260, scale: Float = 1, digest: MarkdownDigest128? = nil
    ) -> Bool {
        Cache.codeOverflowsAt(code: text, digest: digest, font: TextStyle(size: 13).mono(),
                              textWidth: width, inset: 0, padX: 12, scale: scale)
    }

    private func withinRuntime(_ check: () -> Void) {
        let rt = Runtime(state: 0, viewport: Vec2(100, 100)) { _, _ in col() }
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { _, _ in check() }
    }

    @Test func deltaScansMatchFreshScansAcrossGrowthReplacementTruncationAndRest() {
        let wide = "let wide = \"\(String(repeating: "a", count: 60))\";"
        let stable = "let a = 1;\nlet b = 2;\nlet c = 3;\nlet d = 4;\n"
        let steps = [
            "let a = 1;\n",
            "let a = 1;\nlet b = 2;",
            "let a = 1;\nlet b = 2;\nlet c = 3;",
            stable, stable + wide, stable + "let short = 5;",
            stable + wide + "\nlet tail = 1;", stable + wide + "\nlet tail = 1;\nlet more = 2;",
            stable + "let wide = \"x\";\nlet tail = 1;\nlet more = 2;",
            "let a = 1;\nlet b = 2;\n", "short\r\n\(wide)\r\nend", "short\r\nshort2\r\(wide)",
        ]
        withinRuntime {
            let fresh = steps.map { text in
                Cache.rest()
                return overflows(text)
            }
            #expect(fresh == [false, false, false, false, true, false, true, true, false, false, true, true])
            Cache.rest()
            for (i, source) in steps.enumerated() {
                #expect(overflows(source) == fresh[i], "step \(i)")
                if i <= 4 {
                    #expect(Cache.entryCount == 1)
                    #expect(Cache.streamCount == 1)
                }
                if i == 7 {
                    let before = Cache.entryCount
                    #expect(overflows(source))
                    #expect(Cache.entryCount == before)
                }
            }
            for i in 0..<5 { _ = overflows("// block \(i)\nlet v = \(i);\n") }
            #expect(Cache.streamCount == 4)
            Cache.rest()
            #expect(Cache.entryCount == 0 && Cache.streamCount == 0)
        }
    }

    @Test func equalSentinelsWithDifferentMiddleAndDifferentWidthsNeverReuseBadAnswers() {
        withinRuntime {
            let pad = String(repeating: "// Δδ\n", count: 10)
            let short = String(repeating: "a\n", count: 40)
            let wide = String(repeating: "a", count: 79) + "\n"
            let a = pad + short + pad
            let b = pad + wide + pad
            #expect(a.utf8.count == b.utf8.count)
            #expect(!overflows(a))
            #expect(overflows(b))
            #expect(!overflows(a + "let x"))
            #expect(overflows(b + "let x"))
            #expect(!overflows(b + "let x", width: 1200))
            #expect(overflows(b, scale: 2))
            #expect(Cache.streamCount == 4)
        }
    }

    @Test func suppliedFrameDigestsAndDigestFreeFramesShareThePrefix() {
        withinRuntime {
            let stable = "let x = 123\n"
            #expect(!overflows(stable, digest: .init(lo: 0, hi: 1)))
            let text = stable + String(repeating: "x", count: 80) + "\n"
            #expect(overflows(text, digest: .init(lo: 1, hi: 1)))
            #expect(Cache.entryCount == 1)
            #expect(overflows(text))
            #expect(Cache.entryCount == 1)
            #expect(overflows(text, digest: .init(lo: 1, hi: 1)))
            #expect(Cache.entryCount == 2)
            #expect(!overflows(stable))
            #expect(!overflows("\r\n\r\n", width: 0))
            #expect(overflows("x", width: 0))
        }
    }

    @Test func hashMatchesEveryUnalignedSplitAndResumesAfterPartialWords() {
        var text = "🇵🇹\r\nlet veryLongLine = 1;\n⌘var x = 2\nnext"
        text.withUTF8 { bytes in
            var reference = MarkdownOverflowPrefixes.PrefixHash()
            reference.update(bytes, bytes.indices)
            for first in 0...bytes.count {
                for second in first...bytes.count {
                    var hash = MarkdownOverflowPrefixes.PrefixHash()
                    hash.update(bytes, 0..<first)
                    hash.update(bytes, first..<second)
                    hash.update(bytes, second..<bytes.count)
                    #expect(hash.finish() == reference.finish())
                }
            }
        }
    }
}
