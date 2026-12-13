import Testing
@testable import Rune

@Suite("Selection marks preserve exact UTF-8 ranges and snap visible line boxes", .serialized)
struct SelectionMarkByteTests {
    @Test func keysAndStoredQuotesAreByteExact() {
        let a = "a\u{301}\u{323}", b = "a\u{323}\u{301}"
        #expect(a == b && a.utf8.count == b.utf8.count)
        let first = SelectionMark.new(a, 0..<5, a)
        let second = SelectionMark.new(a, 0..<5, b)
        let other = SelectionMark.new(b, 0..<5, a)
        #expect(first != second && first != other)
        #expect(Set([first, second, other]).count == 3)
        #expect(first.matches(a))
        #expect(!first.matches(b))
        #expect(!SelectionMark.new("p", -2..<3, a).matches(a))
        #expect(!SelectionMark.new("p", 0..<Int.max, a).matches(a))
        #expect(!SelectionMark.new("p", 1..<2, "?").matches("🙂"))
        #expect(!SelectionMark.new("p", 0..<0, "").matches("🙂"))
    }

    @Test func splitsAndTrimsBreaksAtScalarBoundaries() {
        let quote = "😀\r\n\r\ncafé\r\r\n\nv\rx\r"
        let mark = SelectionMark.new("entry", 4..<(4 + quote.utf8.count), quote)
        var observed = [Range<Int>]()
        mark.forEachPaintRange { observed.append($0) }
        #expect(observed == [4..<8, 12..<17, 21..<24])
    }

    @Test func reapplyingMarksOnSeparateLinesPersistsWithoutAnInteractiveSelection() throws {
        let color = Color.rgba8(163, 85, 223)
        let runtime = Runtime(state: [SelectionMark](), viewport: Vec2(200, 100), pixelScale: 1.5) { marks, cx in
            cx.markTexts(marks.prefix(1))
            cx.markTexts(marks.dropFirst())
            return col().p(3.25).child(text("first\nlast").key("entry").selectionColor(color))
        }
        _ = runtime.frame(at: 0)
        let path = try #require(runtime.element(byKey: "entry")?.path)
        runtime.update { marks, _ in
            marks = [.new(path, 0..<6, "first\n"), .new(path, 6..<10, "last"),
                     .new(path, 6..<10, "lost"), .new("gone", 6..<10, "last")]
        }
        let reference = runtime.frame(at: 0.01)
        let target = color.simd4(srgb: reference.srgbBlend)
        let rects = reference.primitives.filter { $0.kind == .roundedRect && $0.fill == target }
        #expect(rects.count == 2)
        let native = runtime.renderFrame(at: 0.02)
        let shade = color.simd4(srgb: native.srgbBlend)
        let boxes = native.instances.filter { $0.params.y == KIND_RECT && $0.fill == shade }
        #expect(boxes.count == 2)
        for box in boxes {
            #expect(box.radii == .zero && box.rect.z > 0 && box.rect.w > 0)
            #expect(box.rect.rounded(.toNearestOrAwayFromZero) == box.rect)
        }
    }

    @Test func secureLabelsAndInputBindingsCannotMatchAuthoredQuotes() {
        let secure: El<Void> = text("secret").secure()
        #expect(secure.markableDisplayedText == nil)
    }
}
