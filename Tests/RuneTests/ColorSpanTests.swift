import Foundation
import Testing
@testable import Rune

@Suite("Paint-only UTF-8 ranges")
struct ColorSpanTests {
    let keyword = Color.rgba8(199, 146, 234)
    let identifier = Color.rgba8(130, 170, 255)
    let number = Color.rgba8(247, 140, 108)
    let updated = Color.rgba8(79, 214, 190)

    @Test func compactProofOverlapAndCopyOnWrite() throws {
        let colors = [ColorSpan(0, 6, keyword), ColorSpan(3, 8, identifier)]
        #expect(MemoryLayout<ColorSpan>.stride == 24)
        resetSpanProofStats()
        let proof = SpanProof.verifyColorSpans(colors)
        #expect(proof.isPaintOnly && !proof.isSortedDisjoint)
        #expect(resetSpanProofStats().classified == 2)
        let data = SharedSpans.fromColorShared(colors)
        #expect(data.isColorShared && data.proof.isPaintOnlyAndDisjoint)
        #expect(data.asSlice.isEmpty && data.count == 2)
        #expect(data.asColorSpans == [ColorSpan(0, 3, keyword), ColorSpan(3, 8, identifier)])
        #expect(data.color(at: 1) == keyword && data.color(at: 4) == identifier)
        #expect(data.color(at: 9) == nil && data.color(at: -1) == nil)
        #expect(data.color(in: 3..<8) == identifier && data.color(in: 1..<7) == nil)
        #expect(data.heapBytes == 48)
        let clip = data.clipRange(2..<6)
        #expect(clip.asColorShared == [ColorSpan(0, 1, keyword), ColorSpan(1, 4, identifier)])
        let runs = try #require(data.asColorSpans)
        let element: El<Int> = text("abcdefgh").colorSpansShared(runs)
        let shared = try #require(element.sharedSpans.asColorSpans)
        #expect(shared.withUnsafeBufferPointer { a in runs.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress } })
        #expect(element.richSpans == nil && element.sharedSpans.proof.isPaintOnlyAndDisjoint)
        var edited = element.sharedSpans
        edited[0] = edited[0].bold()
        #expect(edited.proof == .uncertified && !edited.isColorShared)
        #expect(element.sharedSpans[0].weight == nil && edited[0].weight == 700)
        #expect(data == SharedSpans(runs.map { $0.toSpan() }))
        #expect(Set([data, SharedSpans(data.intoVec())]).count == 1)
        #expect(SharedSpans.fromColorShared([ColorSpan(4, 1, keyword)]).isEmpty)
        let merged = flattenColorSpans([ColorSpan(4, 9, keyword), ColorSpan(0, 4, keyword), ColorSpan(5, 5, identifier)])
        #expect(merged == [ColorSpan(0, 9, keyword)])
    }

    @Test func precedenceAndProjection() throws {
        struct State { var edit: TextEdit }
        let content = "fn x\nשלום"
        let colors = [ColorSpan(0, 2, keyword), ColorSpan(5, content.utf8.count, identifier)]
        let label: El<State> = text(content).colorSpansShared(colors)
        let pill = label.pill(3..<4)
        #expect(!pill.sharedSpans.isColorShared && pill.sharedSpans[0].color == keyword)
        #expect(pill.sharedSpans == label.pill(3..<4).colorSpansShared(colors).sharedSpans)
        let split = label.dirByParagraph()
        try #require(split.children.count == 2)
        #expect(split.children[0].sharedSpans.asColorSpans == [ColorSpan(0, 2, keyword)])
        #expect(split.children[1].sharedSpans.asColorSpans == [ColorSpan(0, 8, identifier)])
        #expect(!split.sharedSpans.isColorShared)
        let input = textInput(key: "input", \State.edit).colorSpansShared(colors)
        #expect(input.inputDecorations == colors.map { $0.toSpan() })
        #expect(!input.sharedSpans.isColorShared)
        let cased: El<State> = text("ßA").colorSpansShared([ColorSpan(0, 2, keyword)]).textCase(.uppercase)
        let painted = ElDisplayResolver.resolveText(el: cased, rawText: cased.plainText, isSecure: false)
        #expect(painted.displayedText == "SSA")
        #expect(cased.displayedColors(painted) == [ColorSpan(0, 2, keyword)])
        let masked = ElDisplayResolver.resolveText(el: cased, rawText: cased.plainText, isSecure: true)
        #expect(cased.displayedColors(masked) == nil)
        #expect(!label.spans([RichSpan(0..<1).bold()]).sharedSpans.isColorShared)
        let certified: El<State> = richCertified("fn", CertifiedSpans([RichSpan(0..<2).color(keyword)]))
        #expect(certified.sharedSpans.proof.isPaintOnlyAndDisjoint)
    }

    @Test func emptyPaintRangesRequireExplicitCarets() {
        struct State { var edit: TextEdit }
        let empty = TextHighlight(1..<1, bg: identifier)
        let caret = TextHighlight.caret(1, keyword)
        let range = TextHighlight(0..<1, bg: number)
        let fields: [El<State>] = [text("abc"), textInput(key: "field", \State.edit)]
        for view in fields {
            #expect(view.textHighlight(empty).textHighlights == nil)
            #expect(view.textHighlights([empty, empty]).textHighlights == nil)
            let marks = view.textHighlight(range).textHighlights([empty, caret, empty]).textHighlights
            #expect(marks?.map(\.byteRange) == [0..<1, 1..<1])
            #expect(marks?.last?.isCaret == true)
        }
    }

    @Test func cursorAndRangeLookupsHandleSparseAndReverseText() {
        let colors = [ColorSpan(0, 3, keyword), ColorSpan(7, 11, number), ColorSpan(14, 19, identifier)]
        let compact = TextSpanInkMap.compact(colors)
        let rich = TextSpanInkMap(ranges: colors.map { ($0.byteRange, $0.color) })
        var cursor = 0
        for byte in [0, 1, 3, 7, 8, 9, 13, 17, 19, 38, 18, 5, 2, 9, 3, 0] {
            #expect(compact.color(at: byte, cursor: &cursor) == rich.color(at: byte))
            #expect(compact.color(at: byte) == rich.color(at: byte))
        }
        for start in 0..<23 {
            for end in start..<24 {
                let range = start..<end
                #expect(compact.colors(in: range).map(\.value) == rich.colors(in: range).map(\.value))
                #if os(Linux)
                #expect(compact.varies(in: range) == rich.varies(in: range))
                #endif
            }
        }
    }

    private final class CountingMeasurer: TextMeasurer, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var calls: Int { lock.withLock { count } }
        func layout(_ request: TextMeasureRequest) -> MeasuredText? {
            lock.withLock { count += 1 }
            return nil
        }
    }

    @Test func compactRunsBypassThePlainTextProvider() {
        func calls(_ kind: Int) -> Int {
            let counter = CountingMeasurer()
            let system = TextSystem.withConfig(FontConfig().measurer(counter))
            let rt = Runtime(state: keyword, viewport: Vec2(200, 60), pixelScale: 1, textSystem: system) { color, _ in
                let span = ColorSpan(0, 2, color)
                let el: El<Color>
                switch kind {
                case 0: el = text("fn main()")
                case 1: el = rich("fn main()", [span.toSpan()])
                case 2: el = richCertified("fn main()", CertifiedSpans([span.toSpan()]))
                default: el = text("fn main()").colorSpansShared([span])
                }
                return col().size(200, 60).child(el.key("t").wFull())
            }
            _ = rt.frame(at: 0)
            return counter.calls
        }
        #expect(calls(0) > 0)
        for kind in 1...3 { #expect(calls(kind) == 0) }
    }

    @Test(arguments: [true, false])
    func nativeAndSnapshotColorsMatchRichEvenAfterPaletteSwap(byLine: Bool) {
        let content = "fn add(x: i32) -> i32 {\n    x + 42\n}"
        let colors = [ColorSpan(0, 2, keyword), ColorSpan(3, 6, identifier), ColorSpan(32, 34, number)]
        func runtime(compact: Bool) -> Runtime<[ColorSpan]> {
            Runtime(state: colors, viewport: Vec2(320, 120), pixelScale: 1) { runs, _ in
                let label: El<[ColorSpan]> = compact
                    ? text(content).colorSpansShared(runs)
                    : rich(content, runs.map { $0.toSpan() })
                let style = TextStyle(size: 14).mono().lh(20)
                return col().size(320, 120).child(label.key("code").font(style).byLine(byLine).wFull())
            }
        }
        func signature(_ system: Runtime<[ColorSpan]>, _ time: Double) -> [SIMD4<Float>] {
            system.renderFrame(at: time).instances.flatMap { [$0.rect, $0.fill, $0.params] }
        }
        let full = runtime(compact: false), compact = runtime(compact: true)
        let before = signature(compact, 0)
        #expect(!before.isEmpty)
        #expect(before == signature(full, 0))
        for system in [compact, full] {
            system.update(at: 0.015) { state, _ in state[0].color = updated }
        }
        let after = signature(compact, 0.016)
        #expect(before != after)
        #expect(after == signature(full, 0.016))
        let snapshot = compact.frameSnapshot(at: 0.017).snapshot
        #expect(snapshot.textRuns("code").contains { $0.color == updated })
        let reference = compact.frame(at: 0.018)
        let oracle = full.frame(at: 0.018)
        #expect(reference.primitives.map(\.fill) == oracle.primitives.map(\.fill))
        #expect(reference.primitives.map(\.rect) == oracle.primitives.map(\.rect))
    }
}
