import RuneRef
import Testing
@testable import Rune

@MainActor
@Suite struct HangingIndentRuntimeTests {
    private let logs = "web    | First wrapped log line with enough words to spill across continuation lines cleanly.\nworker | Second wrapped log line with enough words to spill across continuation lines cleanly."
    private let mono = TextStyle(size: 14, lineHeight: 20, family: .monospace, wrap: .wrap, wrapAnywhere: true)

    @Test func memoAndByLineAdoptNewIndentsAndSettle() throws {
        let logs = self.logs, mono = self.mono
        let rt = Runtime(state: Float(0), viewport: Vec2(300, 500), pixelScale: 1) { indent, _ in
            let pieces: El<Float> = memo("pieces", deps: indent) {
                text(logs).w(240).font(mono).byLine().hangingIndent(indent)
            }
            let base: El<Float> = memo("base", deps: 1) {
                text(logs).w(240).font(mono)
            }
            return col().gap(8).child(pieces).child(base.hangingIndent(indent))
        }
        func box(_ key: String) throws -> TextLayoutBox {
            let node = try #require(rt.flatNodes.first { $0.key == key })
            return try #require(rt.nodeTextLayouts[node.nodeId]?.box)
        }
        for (index, indent) in [Float(0), 52, 0].enumerated() {
            let time = Double(index) / 60
            rt.state = indent
            rt.invalidate(at: time)
            _ = rt.frame(at: time)
            let pieces = try #require(try box("pieces").paragraphs)
            #expect(pieces.paragraphs.count == 2)
            let layouts = pieces.paragraphs.map(\.layout) + [try box("base")]
            for layout in layouts {
                let lines = layout.shaped.textTestLines
                #expect(lines.count >= 2)
                let continuation = try #require(lines.dropFirst().first)
                #expect(abs(continuation.originX - indent) < 0.5)
            }
        }
        for tick in 1...6 { _ = rt.frame(at: Double(tick) * 0.5) }
        #expect(!rt.isAnimating)
    }

    @Test func pixelsKeepTheContinuationMarginClearOnTheLeadingSide() throws {
        let arabic = "مرحبا بالعالم هذه رسالة عربية طويلة تلتف إلى السطر الثاني مع مسافة بادئة معلقة"
        for rtl in [false, true] {
            let body = rtl ? arabic : logs
            let style = rtl ? TextStyle(size: 14, lineHeight: 20, wrap: .wrap) : mono
            let rt = Runtime(state: (), viewport: Vec2(240, 250), pixelScale: 1) { _, _ in
                text(body).key("logs").size(240, 250).font(style).color(.white).bg(.black)
                    .dir(rtl ? .rtl : .ltr).hangingIndent(44)
            }
            let painted = try RuneRef.render(rt.frame(at: 0))
            let node = try #require(rt.flatNodes.first { $0.key == "logs" })
            let lines = try #require(rt.nodeTextLayouts[node.nodeId]?.box.shaped.textTestLines)
            #expect(lines.count >= 2)
            for line in lines {
                let startsParagraph = line.utf8Start == 0 || (!rtl && line.text.hasPrefix("worker"))
                var ink = 0
                let y = Int(line.originY.rounded())
                for j in (y + 1)..<(y + 19) where (0..<250).contains(j) {
                    for i in 0..<39 {
                        if painted.pixel(x: rtl ? 239 - i : i, y: j).x > 30 { ink += 1 }
                    }
                }
                if startsParagraph { #expect(ink > 15) }
                else { #expect(ink == 0) }
            }
        }
    }
}
