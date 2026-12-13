import Testing
@testable import Rune

@MainActor
@Suite("Selectable document keyboard navigation")
struct CaretBrowseNavigationTests {
    struct Form {
        var edit = TextEdit("input")
    }

    @Test func groupsShareTheSelectionAndPaintWithoutRebuilding() throws {
        for native in [false, true] {
            let color = Color.srgb(0, 1, 0)
            let rt = Runtime(state: Form(), viewport: Vec2(360, 260), pixelScale: 1) { _, _ in
                col().itemsStart()
                    .child(el().key("before").size(60, 20).focusable())
                    .child(col().key("doc").itemsStart().selectionGroup().caretBrowsing()
                        .child(text("hello world foo").key("first").size(230, 24).selectable().caret(color))
                        .child(text("hi").key("short").size(230, 24).selectable())
                        .child(text("third paragraph here").key("last").size(230, 24).selectable()))
                    .child(textInput(key: "field", \Form.edit).size(200, 24))
            }
            rt.setKeyPlatform(.linux)
            rt.setTabVisitsControls(true)
            let ink = color.simd4(srgb: rt.srgbBlend)
            var time: Double = 0
            @discardableResult
            func frame() -> [SIMD4<Float>] {
                time += 0.001
                if native { return rt.renderFrame(at: time).instances.filter { $0.fill == ink }.map(\.rect) }
                return rt.frame(at: time).primitives.filter { $0.fill == ink }.map(\.rect)
            }
            @discardableResult
            func key(_ k: Key, shift: Bool = false, ctrl: Bool = false) -> [SIMD4<Float>] {
                time += 0.001
                let consumed = rt.keyDown(KeyEvent(key: k, mods: Mods(shift: shift, ctrl: ctrl)), at: time)
                #expect(consumed)
                return frame()
            }
            frame()
            #expect(rt.element(byKey: "doc")?.focusable == true)
            #expect(rt.element(byKey: "first")?.focusable == false)
            key(.tab)
            #expect(rt.focusedKey == "before")
            let bars = key(.tab)
            #expect(rt.focusedKey == "doc")
            let start = try #require(rt.element(byKey: "first")?.caret)
            #expect(start[2] == 1.5)
            #expect(bars.count == 1)
            let commitsBefore = rt.commitCount
            for _ in 0..<5 { key(.arrowRight) }
            let five = try #require(rt.element(byKey: "first")?.caret)
            #expect(five[0] > start[0])
            #expect(rt.textSelection()?.range == 5..<5)
            key(.end)
            #expect(rt.textSelection()?.range == 15..<15)
            let end = try #require(rt.element(byKey: "first")?.caret)
            key(.arrowDown)
            #expect(rt.element(byKey: "short")?.caret != nil)
            #expect(rt.textSelection()?.range == 2..<2)
            key(.arrowDown)
            let last = try #require(rt.element(byKey: "last")?.caret)
            #expect(abs(last[0] - end[0]) < 12)
            key(.home, ctrl: true)
            #expect(rt.textSelection()?.range == 0..<0)
            key(.arrowRight, ctrl: true)
            #expect((rt.textSelection()?.range.lowerBound ?? 0) >= 5)
            key(.home, ctrl: true)
            for _ in 0..<5 { key(.arrowRight, shift: true) }
            #expect(rt.selectedText() == "hello")
            #expect(rt.element(byKey: "first")?.caret != nil)
            #expect(frame().isEmpty)
            key(.arrowRight)
            #expect(rt.selectedText() == nil)
            #expect(rt.textSelection()?.range == 5..<5)
            for _ in 0..<5 { key(.arrowLeft, shift: true) }
            #expect(rt.selectedText() == "hello")
            key(.arrowLeft)
            #expect(rt.textSelection()?.range == 0..<0)
            key(.arrowDown, shift: true)
            key(.arrowDown, shift: true)
            key(.end, shift: true)
            let joined = "hello world foo\nhi\nthird paragraph here"
            #expect(rt.selectedText() == joined)
            key(.text("c"), ctrl: true)
            #expect(rt.copyRequest == joined)
            key(.arrowLeft)
            #expect(rt.selectedText() == nil)
            #expect(rt.element(byKey: "first")?.caret != nil)
            #expect(rt.textSelection()?.range == 0..<0)
            key(.text("a"), ctrl: true)
            #expect(rt.selectedText() == joined)
            #expect(rt.commitCount == commitsBefore)
            key(.tab)
            #expect(rt.focusedKey == "field")
            #expect(rt.element(byKey: "first")?.caret == nil)
        }
    }

    @Test func graphemesDirChipsAndDisabledHosts() throws {
        let rt = Runtime(state: (), viewport: Vec2(420, 520), pixelScale: 2) { _, _ in
            col().itemsStart()
                .child(text("one two three four five six seven eight nine").key("wrap")
                    .w(122).wrap(.wrap).selectable().caretBrowsing())
                .child(text("مرحبا بالعالم").key("rtl").dir(.rtl).w(240).selectable().caretBrowsing())
                .child(text("a @chip b").key("pill").w(200).pill(2..<7).selectable().caretBrowsing())
                .child(text("e\u{301}👩🏾‍💻").key("marks").w(200).selectable().caretBrowsing())
                .child(text("locked").key("disabled").w(130).selectable().caretBrowsing().disabled(true))
                .child(text("inert").key("inert").w(130).selectable().caretBrowsing().inert())
        }
        rt.setKeyPlatform(.linux)
        rt.setTabVisitsControls(true)
        _ = rt.frame(at: 0)
        var t: Double = 0
        func key(_ key: Key, extend: Bool = false) {
            t += 0.01
            let taken = rt.keyDown(KeyEvent(key: key, mods: Mods(shift: extend)), at: t)
            #expect(taken)
            _ = rt.frame(at: t)
        }
        #expect(rt.element(byKey: "disabled")?.focusable == false)
        #expect(rt.element(byKey: "inert")?.focusable == false)
        key(.tab)
        let start = try #require(rt.element(byKey: "wrap")?.caret)
        key(.end)
        let end = try #require(rt.element(byKey: "wrap")?.caret)
        #expect(abs(start[1] - end[1]) < 2)
        #expect(end[0] > start[0])
        key(.arrowDown)
        let next = try #require(rt.element(byKey: "wrap")?.caret)
        #expect(next[1] > end[1] + 5)
        key(.tab)
        #expect(rt.focusedKey == "rtl")
        #expect(rt.textSelection()?.range == 0..<0)
        key(.arrowLeft)
        #expect((rt.textSelection()?.range.lowerBound ?? 0) > 0)
        key(.tab)
        #expect(rt.focusedKey == "pill")
        key(.arrowRight)
        key(.arrowRight)
        #expect(rt.textSelection()?.range == 2..<2)
        key(.arrowRight, extend: true)
        #expect(rt.selectedText() == "@chip")
        #expect(rt.textSelection()?.range == 2..<7)
        key(.arrowRight)
        key(.arrowLeft)
        #expect(rt.textSelection()?.range == 2..<2)
        key(.tab)
        #expect(rt.focusedKey == "marks")
        key(.arrowRight, extend: true)
        #expect(rt.selectedText() == "e\u{301}")
        #expect(rt.textSelection()?.range == 0..<3)
        key(.arrowRight, extend: true)
        #expect(rt.selectedText() == "e\u{301}👩🏾‍💻")
    }

    @Test func pageMovementRevealsTheActiveLine() throws {
        let rt = Runtime(state: (), viewport: Vec2(300, 180), pixelScale: 1) { _, _ in
            var document: El<Void> = col().key("doc").itemsStart().w(260).selectionGroup().caretBrowsing()
            for i in 0..<30 {
                document = document.child(text("Line \(i): caret navigation").key("l\(i)")
                    .size(240, 26).selectable())
            }
            return col().size(270, 100).key("viewport").scrollY().child(document)
        }
        rt.setKeyPlatform(.linux)
        _ = rt.frame(at: 0)
        let rect = try #require(rt.element(byKey: "l0")?.rect)
        let point = Vec2(rect[0] + 14, rect[1] + rect[3] * 0.5)
        rt.pointerDown(at: point, at: 0.01)
        rt.pointerUp(at: point, at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.focusedKey == "doc")
        #expect(rt.element(byKey: "l0")?.caret != nil)
        #expect(rt.keyDown(KeyEvent(key: .pageDown), at: 0.04))
        _ = rt.frame(at: 0.05)
        let page = try #require(rt.scrollOffsetF64(forKey: "viewport")?.y)
        #expect(page > 0)
        #expect(rt.keyDown(KeyEvent(key: .end, mods: Mods(shift: true, ctrl: true)), at: 0.06))
        _ = rt.frame(at: 0.07)
        let end = try #require(rt.scrollOffsetF64(forKey: "viewport")?.y)
        #expect(end > page)
        #expect(rt.element(byKey: "l29")?.caret != nil)
        #expect(rt.selectedText()?.contains("Line 29:") == true)
        #expect(rt.keyDown(KeyEvent(key: .pageUp), at: 0.08))
        _ = rt.frame(at: 0.09)
        #expect((rt.scrollOffsetF64(forKey: "viewport")?.y ?? end) < end)
    }
}
