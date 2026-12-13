import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Dictionary word lookup")
struct DictionaryLookupTests {
    private func words<S>(_ rt: Runtime<S>, _ key: String) throws -> [LookupWord] {
        let rect = try #require(rt.element(byKey: key)?.rect)
        var values: [LookupWord] = []
        let y = rect[1] + rect[3] / 2
        for x in stride(from: rect[0] + 0.5, to: rect[0] + rect[2], by: 1) {
            if let found = rt.wordAtPoint(x, y), values.last?.word != found.word {
                values.append(found)
            }
        }
        return values
    }

    @Test(arguments: [Float(1), 2])
    func selectableStaticAndStyledText(_ scale: Float) throws {
        let rt = Runtime(state: 0, viewport: Vec2(420, 220), pixelScale: scale) { _, _ in
            col().sizeFull().itemsStart().p(10)
                .child(text("hello wonderful world").key("msg").selectable().font(TextStyle(size: 16)))
                .child(rich([TextSpan("plain "), TextSpan("static", size: 22), TextSpan(" label")])
                    .key("label").font(TextStyle(size: 14)))
                .child(text("café,   naïve — Привет!").key("multi").font(TextStyle(size: 17)))
        }
        _ = rt.frame(at: 0)
        let a = try words(rt, "msg")
        #expect(a.map(\.word) == ["hello", "wonderful", "world"])
        #expect(a.allSatisfy { $0.fontSize == 16 })
        let rect = try #require(rt.element(byKey: "msg")?.rect)
        for word in a {
            #expect(word.baselineOrigin.y > rect[1])
            #expect(word.baselineOrigin.y <= rect[1] + rect[3] + 1)
        }
        #expect(a.map(\.baselineOrigin.x) == a.map(\.baselineOrigin.x).sorted())
        let b = try words(rt, "label")
        #expect(b.map(\.word) == ["plain", "static", "label"])
        #expect(b.map(\.fontSize) == [14, 22, 14])
        #expect(try words(rt, "multi").map(\.word) == ["café", "naïve", "Привет"])
        #expect(rt.selectedText() == nil)
        #expect(rt.wordAtPoint(10, 200) == nil)
    }

    @Test func skipsSecureAndCoveredTextEvenWhenRevealed() {
        struct Fields { var value = TextEdit("hidden value") }
        let rt = Runtime(state: Fields(), viewport: Vec2(360, 250), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(text("secret").key("password").secure().revealed().h(24))
                .child(text("nowhere").key("transparent").opacity(0).h(24))
                .child(col().secure().h(24).child(text("nested").key("nested")))
                .child(col().inert().h(24).child(text("inert").key("inert")))
                .child(textInput(key: "editor", \Fields.value).secure().revealed().size(360, 30))
                .child(col().size(360, 40)
                    .child(text("covered").key("covered").size(360, 40))
                    .child(el().absolute(x: 0, y: 0).size(360, 40).bg(.white)))
        }
        _ = rt.frame(at: 0)
        #expect(rt.wordAtPoint(-1, 10) == nil)
        #expect(rt.wordAtPoint(10, -5) == nil)
        #expect(rt.wordAtPoint(.nan, 10) == nil)
        #expect(rt.wordAtPoint(5, .infinity) == nil)
        #expect(rt.wordAtPoint(362, 10) == nil)
        for y in stride(from: 1, to: 248, by: 5) {
            for x in stride(from: 1, to: 358, by: 7) {
                if let found = rt.wordAtPoint(Float(x), Float(y)) {
                    Issue.record("Lookup leaked \(found.word) at \(x), \(y)")
                    return
                }
            }
        }
    }

    @Test func visibleFieldAndPlaceholder() throws {
        struct Fields {
            var value = TextEdit("read only")
            var empty = TextEdit("")
        }
        let rt = Runtime(state: Fields(), viewport: Vec2(400, 160), pixelScale: 1) { _, _ in
            col().sizeFull().itemsStart().p(8)
                .child(textInput(key: "editor", \Fields.value).wFull().h(24).font(TextStyle(size: 16)))
                .child(textInput(key: "empty", \Fields.empty).wFull().h(24).placeholder("placeholder"))
        }
        _ = rt.frame(at: 0)
        #expect(try words(rt, "editor").map(\.word) == ["read", "only"])
        #expect(try words(rt, "empty").isEmpty)
        #expect(rt.focusedKey == nil)
    }

    @Test func positionedGeometryAndZoom() throws {
        let str = "one two"
        let rects: [[Float]] = str.indices.enumerated().map { (i, _) in [Float(i * 10), 0, 10, 16] }
        let text = PositionedText.new(str, rects: rects).viewBox(70, 16)
        let rt = Runtime(state: text, viewport: Vec2(450, 200), pixelScale: 1) { page, cx in
            cx.zoom(2)
            return col().sizeFull().itemsStart().child(positionedText(page).key("page").size(140, 32))
        }
        _ = rt.frame(at: 0)
        let left = try #require(rt.wordAtPoint(12, 10))
        #expect(left.word == "one")
        #expect(abs(left.baselineOrigin.y - 25.6) < 0.01)
        #expect(left.fontSize == 32)
        #expect(rt.wordAtPoint(70, 10) == nil)
        #expect(rt.wordAtPoint(130, 10)?.word == "two")
        let found = try #require(rt.lookupInWindow(at: Vec2(260, 20)))
        #expect(found.word == "two")
        #expect(found.baselineOrigin.x == 160)
        #expect(found.fontSize == 64)
    }

    @Test func nativeBaselineAndShortcut() {
        let p = Vec2(9, 20)
        #expect(MacLookup.viewPoint(p, height: 150, flipped: true) == p)
        #expect(MacLookup.viewPoint(p, height: 150, flipped: false) == Vec2(9, 130))
        #expect(MacLookup.viewPoint(Vec2(.nan, .infinity), height: .nan, flipped: false) == .zero)
        #expect(MacLookup.effectiveFontSize(-1) == 0)
        #expect(MacLookup.effectiveFontSize(.nan) == 0)
        #expect(MacLookup.effectiveFontSize(16) == 16)
        let both = Mods(ctrl: true, cmd: true)
        for key: Key in [.command("d"), .text("D")] {
            #expect(MacLookup.isLookupChord(KeyEvent(key: key, mods: both), isRepeat: false))
            #expect(!MacLookup.isLookupChord(KeyEvent(key: key, mods: both), isRepeat: true))
        }
        for m in [Mods(ctrl: true), Mods(shift: true, ctrl: true, cmd: true), Mods(ctrl: true, alt: true, cmd: true)] {
            #expect(!MacLookup.isLookupChord(KeyEvent(key: .command("D"), mods: m), isRepeat: false))
        }
    }
}
