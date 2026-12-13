import Testing
@testable import Rune

@Suite("Paint-only highlight carets")
struct HighlightCaretTests {
    private let red = Color.srgb(1, 0, 0)
    private let green = Color.srgb(0, 1, 0)

    private struct Form {
        var edit = TextEdit("hello world")
        var masks = false
        var position = 2
        var width: Float = 2
        var rect: [Float]?
        var batch: HighlightLayoutBatch?
    }

    private func read(_ rt: Runtime<Form>, _ keys: [String], previous: String,
                      at t: Double, update: (inout Form) -> Void = { _ in }) throws -> HighlightLayoutBatch {
        rt.update(at: t) { s, tx in
            update(&s)
            tx.readLayout(keys[0]) { (s: inout Form, rect, tx) in
                s.rect = rect
                tx.liveOnly()
            }
            let query = HighlightLayoutQuery("vp", keys: keys).previousKey(previous)
            tx.readHighlightsAfterLayoutWith(query) { (s: inout Form, batch, tx) in
                s.batch = batch
                tx.liveOnly()
            }
        }
        _ = rt.renderFrame(at: t)
        return try #require(rt.state.batch)
    }

    @Test func dynamicHighlightsValidateScalarBoundariesWithoutExposingProtectedText() {
        var seen: [String] = []
        var moved = TextHighlight.caret(0, green)
        moved.byteRange = 1..<1
        #expect(moved.authoredRange == 1..<1)
        let root: El<Form> = col()
            .child(text("a🙂").textHighlight(.caret(0, green)))
            .child(text("private").secure())
            .child(col().secure().child(text("descendant")))
            .child(textInput(key: "field", \Form.edit))
            .child(liveText(LiveText("current")))
            .highlightTexts { content in
                seen.append(content)
                return [moved, .caret(5, green), .caret(2, red), .caret(6, red),
                        TextHighlight(2..<2, bg: red), TextHighlight(1..<4, bg: red),
                        TextHighlight(0..<6, bg: red), TextHighlight(1..<5, bg: green)]
            }
        #expect(seen == ["a🙂"])
        #expect(root.children[0].textHighlights?.map(\.byteRange) == [0..<0, 1..<1, 5..<5, 1..<5])
    }

    @Test func wrappedBlankAndRTLRowsRespectCaretAffinity() throws {
        let rtl = "مرحبا بالعالم"
        let style = TextStyle(size: 14)
        let rt = Runtime(state: Form(), viewport: Vec2(300, 260), pixelScale: 1) { _, _ in
            col().key("vp").size(300, 260).scrollY()
                .child(text("alpha omega").key("wrap").font(style).wrap().w(55)
                    .textHighlight(.caret(6, red).upstream().key("up"))
                    .textHighlight(.caret(6, green).downstream().key("down")))
                .child(text("line1\n\nline3").key("lines").font(style).w(200)
                    .textHighlight(.caret(6, green).key("blank")))
                .child(text(rtl).key("rtl").dir(.rtl).font(style).w(200)
                    .textHighlights([.caret(0, red).key("start"),
                        .caret("مرحبا".utf8.count, green).key("mid"),
                        .caret(rtl.utf8.count, red).key("end")]))
        }
        _ = rt.renderFrame(at: 0)
        let keys = ["up", "down", "blank", "start", "mid", "end"]
        let batch = try read(rt, keys, previous: "down", at: 0.01)
        let boxes = try batch.highlights.map { try #require($0).windowRect }
        #expect(boxes[0][0] > boxes[1][0] && boxes[1][1] > boxes[0][1] + 5)
        #expect(boxes[2][3] > 10)
        #expect(boxes[3][0] > boxes[4][0] && boxes[4][0] > boxes[5][0])
    }

    @Test func sanitizedBuildersPreserveAuthoredCoordinates() {
        let regular = TextHighlight(5..<5, bg: red)
        #expect(!regular.isCaret)
        #expect(regular.caretWidth(3).isCaret)
        let bar = TextHighlight.caret(5, red)
        #expect(bar.isCaret && bar.byteRange == 5..<5 && bar.authoredRange == 5..<5)
        #expect(bar.radius == 0 && bar.caretWidth == 2 && !bar.caretUpstream)
        let wide = bar.caretWidth(999).caretInset(9999).upstream()
        #expect(wide.caretWidth == 64 && wide.caretInset == 1024 && wide.caretUpstream)
        let low = bar.caretWidth(0).caretInset(-4).radius(.nan).downstream()
        #expect(low.caretWidth == 0.5 && low.caretInset == 0 && low.radius == 0 && !low.caretUpstream)
        #expect(bar.caretWidth(.nan).caretWidth == 2)
        #expect(!bar.withRange(5..<8).isCaret)
        #expect(bar.withRange(5..<8).authoredRange == 5..<8)
    }

    @Test func changingPositionDoesNotMoveGlyphsAndPaintMatchesReads() throws {
        for scale: Float in [1, 2] {
            let rt = Runtime(state: Form(), viewport: Vec2(230, 64), pixelScale: scale) { s, _ in
                col().size(230, 64).key("vp").scrollY().child(text("hello world")
                    .key("body").size(220, 32).font(TextStyle(size: 16).lh(22))
                    .textHighlight(.caret(s.position, red).caretWidth(s.width).radius(1).key("peer")))
            }
            let first = rt.renderFrame(at: 0)
            let start = try #require(first.instances.firstIndex(where: { $0.fill.x > 0.99 && $0.fill.y < 0.01 }))
            let glyphs = first.instances.indices.filter { first.instances[$0].params.y == KIND_GLYPH }
            #expect(start > (glyphs.last ?? 0) && !glyphs.isEmpty)
            let batch = try read(rt, ["peer"], previous: "peer", at: 0.1) { s in
                s.position = 8
                s.width = 1.4
            }
            let mark = try #require(batch.highlights[0])
            let moved = rt.renderFrame(at: 0.12)
            let bar = try #require(moved.instances.first(where: { $0.fill.x > 0.99 && $0.fill.y < 0.01 }))
            #expect(bar.rect.x > first.instances[start].rect.x)
            #expect(bar.rect.z == (1.4 * scale).rounded())
            #expect(mark.windowRect[2] == bar.rect.z / scale)
            #expect(mark.range == 8..<8 && batch.previousAnchor?.range == 2..<2)
            #expect(mark.lines.count == 1)
            // Synchronous layout reads see the previous commit, while the batch sees the new width.
            #expect(rt.state.rect?[2] == first.instances[start].rect.z / scale)
            rt.update(at: 0.12) { _, tx in
                tx.readLayout("peer") { (s: inout Form, rect, tx) in
                    s.rect = rect
                    tx.liveOnly()
                }
            }
            #expect(rt.state.rect?[2] == bar.rect.z / scale)
            #expect(moved.instances.filter { $0.params.y == KIND_GLYPH }.map(\.rect) == glyphs.map { first.instances[$0].rect })
            let snap = rt.frameSnapshot(at: 0.13).snapshot
            #expect(snap.fills("highlight").first?.shape.rect.z == bar.rect.z / scale)
            let exposed = try #require(rt.elements().first { $0.key == "peer" })
            #expect(exposed.text == nil && exposed.radius == 1)
        }
    }

    @Test func collapsedRangesEmptyStringsScalarBoundariesAndElision() throws {
        let rt = Runtime(state: Form(), viewport: Vec2(210, 110), pixelScale: 1) { _, _ in
            col().key("vp").size(210, 110).scrollY()
                .child(text("").size(190, 24).textHighlight(.caret(0, red).key("empty")))
                .child(text("a🙂b").size(190, 24).textHighlights([
                    .caret(1, green).key("lead"), .caret(2, red).key("mid"),
                    .caret(999, green).key("end"), TextHighlight(2..<2, bg: red, key: "ignored")
                ]))
                .child(text("abcdefghijklmno").size(38, 24).ellipsis()
                    .textHighlight(.caret(12, red).key("cut")))
        }
        _ = rt.renderFrame(at: 0)
        let batch = try read(rt, ["mid", "lead", "end", "empty", "ignored", "cut"], previous: "mid", at: 0.01)
        let mid = try #require(batch.highlights[0])
        let end = try #require(batch.highlights[2])
        #expect(mid.range == 2..<2 && batch.previousAnchor?.range == 2..<2)
        #expect(mid.viewportRect == batch.highlights[1]?.viewportRect)
        #expect(end.viewportRect[0] > mid.viewportRect[0])
        #expect(batch.highlights[3] != nil)
        #expect(batch.highlights[4] == nil && batch.highlights[5] == nil)
    }

    @Test func batchReportsModelOffsetsAcrossConcealmentAndIME() throws {
        let rt = Runtime(state: Form(), viewport: Vec2(300, 120), pixelScale: 2) { s, _ in
            let label: El<Form> = text("hello world").key("doc").size(280, 32)
                .textHighlight(.caret(2, red).key("static"))
            return col().key("vp").size(300, 120).scrollY()
                .child(textInput(key: "field", \Form.edit).size(280, 32).autofocus(true)
                    .textHighlights([.caret(2, red).key("inside"), .caret(0, green).key("lead"),
                        .caret(4, green).key("trail"), .caret(5, red).key("peer"),
                        TextHighlight(6..<11, bg: green, key: "word")]))
                .child(s.masks ? label.conceal([0..<4]) : label)
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.renderFrame(at: 0)
        let keys = ["inside", "lead", "trail", "static", "peer", "word"]
        let base = try read(rt, keys, previous: "peer", at: 0.01)
        let ime = try read(rt, keys, previous: "peer", at: 0.02) { s in
            s.edit.setCaret(0)
            _ = s.edit.applyIme(.preedit("WWW", cursorUTF8: 3..<3, clauses: []))
        }
        #expect(ime.matchedPrevious == 4 && ime.previousAnchor?.range == 5..<5)
        #expect(ime.highlights[4]?.range == 5..<5 && ime.highlights[5]?.range == 6..<11)
        for i in [4, 5] {
            let a = try #require(base.highlights[i])
            let b = try #require(ime.highlights[i])
            #expect(b.windowRect[0] > a.windowRect[0] + 10)
        }
        let hidden = try read(rt, keys, previous: "inside", at: 0.03) { s in
            _ = s.edit.applyIme(.preedit("", cursorUTF8: nil, clauses: []))
            s.edit.setConcealed([0..<4])
            s.masks = true
        }
        #expect(hidden.previousAnchor?.range == 2..<2 && hidden.matchedPrevious == 0)
        #expect(hidden.highlights[0]?.range == 2..<2 && hidden.highlights[3]?.range == 2..<2)
        #expect(hidden.highlights[0]?.windowRect == hidden.highlights[1]?.windowRect)
        #expect(hidden.highlights[0]?.windowRect == hidden.highlights[2]?.windowRect)
        let restored = try read(rt, keys, previous: "static", at: 0.04) { s in
            s.edit.setConcealed([])
            s.masks = false
        }
        #expect(restored.matchedPrevious == 3)
        let lead = try #require(restored.highlights[1])
        let mid = try #require(restored.highlights[0])
        #expect(mid.windowRect[0] > lead.windowRect[0])
    }
}
