// runtime/paint/content/text/field_tests.rs
import RuneMotion
import Testing
@testable import Rune

@Suite("Text field visible paragraphs and placeholder flow")
struct FieldFlowParityTests {
    private struct Fields {
        var empty = TextEdit("")
        var filled: TextEdit
        var readOnly = false
    }

    private func spellRuntime(_ edit: TextEdit) -> Runtime<Fields> {
        let rt = Runtime(state: Fields(filled: edit), viewport: Vec2(320, 160), pixelScale: 1) { state, _ in
            col().readOnly(state.readOnly).sizeFull().child(
                textInput(key: "composer", \Fields.filled)
                    .size(304, 120).font(TextStyle(size: 14).lh(20))
                    .color(.black).spellcheck(true)
            )
        }
        rt.fieldSpelling.checker = SpellChecker(backend: CustomDictionarySpellChecker(words: ["line", "other", "and"]))
        return rt
    }

    @Test(arguments: [false, true])
    func emptyAndOffscreenBandsKeepSpellWatch(transformed: Bool) throws {
        var draft = TextEdit("Thiss first paragraph has mispelled wordss.\nSecond paragraph with anotherr typo.\nThird line of draft text.",
                             multiline: true)
        if transformed {
            draft.setConcealed([0..<6])
            draft.setReplacements([(12..<21, "é")])
        }
        let rt = spellRuntime(draft)
        _ = rt.renderFrame(at: 0)
        let box = try #require(rt.nodeTextLayouts.values.first(where: { $0.isInput })?.box)
        #expect(box.paragraphs != nil)
        let fields = rt.fieldSpelling
        fields.watch = nil
        func paint(_ top: Float, _ bottom: Float, at now: Double) -> Int {
            var count = 0
            fields.paint(edit: draft, focusedPath: "composer", now: now, box: box, system: rt.textSystem,
                         origin: .zero, scale: Vec2(1, 1), pixels: 1, clip: SIMD4(0, top, 300, bottom),
                         rotated: false) { _, _ in count += 1 }
            return count
        }
        for band: (Float, Float) in [(24, 24), (48, 12), (-500, -100), (5_000, 5_200)] {
            #expect(paint(band.0, band.1, at: 0.1) == 0)
            #expect(fields.watch == nil)
        }
        #expect(paint(0, 120, at: 0.2) > 0)
        let watch = try #require(fields.watch)
        #expect(paint(60, 20, at: 0.3) == 0)
        #expect(fields.watch == watch)
    }

    @Test(arguments: [false, true])
    func transformedMarksUseDisplayPositionsAndSkipReadOnly(native: Bool) throws {
        let original = "line and wrng\nother line"
        var changed = TextEdit("line secret and wrng\nother line", multiline: true)
        changed.setConcealed([5..<12])
        let plain = spellRuntime(TextEdit(original, multiline: true))
        let transformed = spellRuntime(changed)
        func marks(_ rt: Runtime<Fields>, _ t: Double) -> [SIMD4<Float>] {
            func red(_ fill: SIMD4<Float>) -> Bool { fill.x > 0.9 && fill.y < 0.5 && fill.z < 0.5 && fill.w > 0.9 }
            if native { return rt.renderFrame(at: t).instances.filter { red($0.fill) }.map(\.rect) }
            return rt.frame(at: t).primitives.filter { red($0.fill) }.map(\.rect)
        }
        let expected = marks(plain, 0)
        #expect(!expected.isEmpty)
        #expect(marks(transformed, 0) == expected)
        transformed.update { state, tx in
            state.readOnly = true
            tx.instant()
        }
        #expect(marks(transformed, 0.1).isEmpty)
    }

    private enum Lines { case wrapped, noWrap, single }
    private func pair(_ align: TextAlign, _ direction: Direction, _ lines: Lines, scale: Float,
                      focused: Bool = false, overflow: Bool = false) throws -> ClosedRange<Float> {
        let value = overflow ? "A very long placeholder string that overflows the single-line input box" : "Sample"
        let width: Float = overflow ? 120 : 240
        let pad: Float = overflow ? 8 : 12
        let fields = Fields(empty: TextEdit("", multiline: lines != .single),
                            filled: TextEdit(value, multiline: lines != .single))
        let rt = Runtime(state: fields, viewport: Vec2(300, 124), pixelScale: scale) { _, _ in
            func field(_ key: String, _ lens: WritableKeyPath<Fields, TextEdit>, _ y: Float) -> El<Fields> {
                let base = textInput(key: key, lens).absolute(x: 16, y: y)
                    .size(width, 40).pl(pad).pr(pad).font(TextStyle(size: 14).lh(20))
                    .dir(direction).textAlign(align).color(.black).placeholder(value, color: .black)
                switch lines {
                case .wrapped: return base
                case .noWrap: return base.nowrap()
                case .single: return base.singleLine()
                }
            }
            return el().sizeFull().child(field("empty", \.empty, 8)).child(field("filled", \.filled, 68))
        }
        func bounds(_ field: String, y: Float, time: Double) throws -> ClosedRange<Float> {
            if focused { rt.update { _, tx in tx.focus(field) } }
            let frame = rt.renderFrame(at: time)
            var lo = Float.infinity, hi = -Float.infinity
            for item in frame.instances where item.params.y == KIND_GLYPH {
                let cy = (item.rect.y + item.rect.w / 2) / scale
                guard cy >= y, cy < y + 40 else { continue }
                let left = max(item.rect.x, item.clip.x)
                let right = min(item.rect.x + item.rect.z, item.clip.z)
                guard left < right else { continue }
                lo = min(lo, left)
                hi = max(hi, right)
            }
            return try #require(lo < hi ? lo...hi : nil)
        }
        let empty = try bounds("empty", y: 8, time: 0)
        let filled = try bounds("filled", y: 68, time: 0.1)
        #expect(abs(empty.lowerBound - filled.lowerBound) <= 1)
        #expect(abs(empty.upperBound - filled.upperBound) <= 1)
        if overflow {
            #expect(empty.lowerBound >= (16 + pad) * scale - 0.5)
            #expect(empty.upperBound <= (16 + width - pad) * scale + 0.5)
        } else if align == .center {
            #expect(abs((empty.lowerBound + empty.upperBound) / 2 - (16 + width / 2) * scale) <= 3 * scale)
        }
        return empty
    }

    @Test(arguments: [Float(1), 2], [Direction.ltr, .rtl])
    func wrappedAndUnwrappedAlignment(scale: Float, direction: Direction) throws {
        for lines in [Lines.wrapped, .noWrap, .single] {
            for focused in lines == .single ? [false, true] : [false] {
                let starts = try [TextAlign.leading, .center, .trailing].map {
                    try pair($0, direction, lines, scale: scale, focused: focused).lowerBound
                }
                let sign: Float = direction == .ltr ? 1 : -1
                #expect((starts[1] - starts[0]) * sign > 20 * scale)
                #expect((starts[2] - starts[1]) * sign > 20 * scale)
            }
        }
    }

    @Test func overflowingPlaceholderAndEnteredTextClipAtPadding() throws {
        for direction in [Direction.ltr, .rtl] {
            for align in [TextAlign.leading, .center, .trailing] {
                _ = try pair(align, direction, .single, scale: 1, overflow: true)
            }
        }
    }
}
