import Testing
@testable import Rune

@Suite("Inline children follow changing UTF-8 anchors without rebuilding the view", .serialized)
struct LiveInlinePlacementTests {
    private final class Model {
        let tabular = LiveText("100.00  bar")
        let trailing = LiveText("99% ")
        let leading = LiveText(" 00:00")
        let truncate = LiveText("ok ")
        let utf8 = LiveText("abcd")
        var builds = 0
        var clicks = 0
    }

    private func view(_ state: Model, _ cx: inout Cx<Model>) -> El<Model> {
        state.builds += 1
        let slot = InlineBox(width: 32, height: 16, align: .textCenter)
        let body = TextStyle(size: 14, weight: 400, lineHeight: 20)
        let tabular = body.features("'tnum' 1")
        func chip(_ id: String) -> El<Model> {
            row().key(id).bg(.black).center()
                .role(.button).label(id).focusable(true)
                .onPress { $0.clicks += 1 }
                .child(text("u").font(TextStyle(size: 10, weight: 500)))
        }
        let first: El<Model> = text("000.00  bar").key("tab-line").size(220, 24)
            .font(tabular).liveText(state.tabular).inline(at: 7, slot: slot, child: chip("tab-chip"))
        let second: El<Model> = memo("trail-line", 1) {
            text("99% ").size(220, 24).font(body)
                .inline(at: 4, slot: slot, child: chip("trail-chip")).liveText(state.trailing)
        }
        let third: El<Model> = text(" 00:00").key("lead-line").size(220, 24)
            .font(body).inline(at: 0, slot: slot, child: chip("lead-chip")).liveText(state.leading)
        let fourth: El<Model> = text("ok ").key("trunc-line").size(90, 24)
            .font(body).truncate().liveText(state.truncate).inline(at: 3, slot: slot, child: chip("trunc-chip"))
        let fifth: El<Model> = text("abcd").key("utf8-line").size(220, 24)
            .font(body).liveText(state.utf8).inline(at: 1, slot: slot, child: chip("utf8-chip"))
        return col().sizeFull().p(12).gap(8).itemsStart().children([first, second, third, fourth, fifth])
    }

    @Test func offsetsFollowTrailingEdgesAndStayAttachedAcrossTruncation() throws {
        let model = Model()
        let app = Runtime(state: model, viewport: Vec2(360, 260), pixelScale: 1, view: view)
        _ = app.renderFrame(at: 0)
        let builds = model.builds
        let commits = app.commitCount
        let cache = app.textSystem.cachedLayoutCount
        let original = try #require(app.element(byKey: "trail-chip")?.rect)
        let leading = try #require(app.element(byKey: "lead-chip")?.rect)
        #expect(app.element(byKey: "tab-line")?.text == "100.00  bar")
        #expect(original[2] == 32)
        let bare = app.textSystem.shape(text: "99% ", style: TextStyle(size: 14, weight: 400, lineHeight: 20),
            maxWidth: 220, pixelScale: 1, emitGlyphs: false, bypassCache: true)
        let end = app.textSystem.caretRect(in: bare, utf8Offset: 4, pixelScale: 1)
        let lineX = try #require(app.element(byKey: "trail-line")?.rect[0])
        #expect(abs(original[0] - lineX - end.x) < 1)
        model.tabular.set("234.56  bar")
        model.trailing.set("1000% ")
        model.leading.set(" 1:23:45")
        model.truncate.set("a very long live string that overflows ninety points ")
        model.utf8.set("éa")
        _ = app.renderFrame(at: 1.0 / 60)
        #expect(app.commitCount == commits && model.builds == builds)
        #expect(app.textSystem.cachedLayoutCount == cache)
        #expect(app.element(byKey: "tab-line")?.text == "234.56  bar")
        let tab = try #require(app.element(byKey: "tab-chip")?.rect)
        #expect(tab[0] > 42 && tab[2] == 32)
        let longer = try #require(app.element(byKey: "trail-chip")?.rect)
        #expect(longer[0] > original[0] + 2)
        #expect(app.element(byKey: "lead-chip")?.rect[0] == leading[0])
        #expect((app.element(byKey: "trunc-chip")?.rect[2] ?? 0) == 0)
        #expect(!app.accessibilityJSON().contains("trunc-chip"))
        let line = try #require(app.element(byKey: "utf8-line")?.rect)
        let next = try #require(app.element(byKey: "utf8-chip")?.rect)
        #expect(abs(next[0] - line[0]) < 1 && next[2] == 32)
        let click = Vec2(longer[0] + longer[2] / 2, longer[1] + longer[3] / 2)
        app.pointerDown(at: click, at: 0.020)
        app.pointerUp(at: click, at: 0.021)
        _ = app.renderFrame(at: 0.025)
        #expect(model.clicks == 1)
        model.trailing.set("5% ")
        model.truncate.set("ok ")
        model.utf8.set("ascii")
        _ = app.renderFrame(at: 0.05)
        let shorter = try #require(app.element(byKey: "trail-chip")?.rect)
        #expect(shorter[0] < original[0] - 2)
        #expect(app.element(byKey: "trunc-chip")?.rect[2] == 32)
        #expect((app.element(byKey: "utf8-chip")?.rect[0] ?? 0) > line[0] + 1)
        app.update { state, _ in state.clicks += 1 }
        _ = app.renderFrame(at: 0.075)
        #expect(app.element(byKey: "trail-chip")?.rect == shorter)
    }

    #if !canImport(CoreText)
    @Test func adjacentTerminalSlotsMeetTheCaretOnEachWritingEdge() throws {
        for content in ["Hello", "אבג", "عربى", "hi あ!", ""] {
            let font = TextStyle(size: 18, weight: 400, lineHeight: 24)
            let offset = content.utf8.count
            let rt = Runtime(state: (), viewport: Vec2(400, 40), pixelScale: 2) { _, _ in
                text(content).font(font).sizeFull()
                    .inline(at: offset, slot: InlineBox(width: 16, height: 20), child: el().key("first"))
                    .inline(at: offset, slot: InlineBox(width: 12, height: 20), child: el().key("second"))
            }
            _ = rt.renderFrame(at: 0)
            let shape = rt.textSystem.shape(text: content, style: font, maxWidth: 400, pixelScale: 2, emitGlyphs: false)
            let end = rt.textSystem.caretRect(in: shape, utf8Offset: offset, pixelScale: 2)
            let first = try #require(rt.element(byKey: "first")?.rect)
            let second = try #require(rt.element(byKey: "second")?.rect)
            #expect(first[2] == 16 && second[2] == 12)
            #expect(abs(first[0] + first[2] - second[0]) < 0.01)
            // Native RTL runs align right. The scalar fallback lays out left to right.
            let edge = end.x > 200 ? second[0] + second[2] : first[0]
            #expect(abs(edge - end.x) < 0.5)
        }
    }
    #endif

    @Test func bothBuilderOrdersUseTheOriginalPlaceholderForTrailingOffsets() throws {
        let live = LiveText("ø")
        let slot = InlineBox(width: 10, height: 10)
        let before: El<Void> = text("template").inline(at: 8, slot: slot, child: el()).liveText(live)
        let after: El<Void> = text("template").liveText(live).inline(at: 8, slot: slot, child: el())
        for value in ["ø", "", "e\u{301}", "a much longer label"] {
            live.set(value)
            for element in [before, after] {
                let sample = ElDisplayResolver.resolveText(el: element, rawText: live.get(), isSecure: false)
                #expect(sample.style.inlineBoxSpacers.first?.offset == value.utf8.count)
            }
        }
    }
}
