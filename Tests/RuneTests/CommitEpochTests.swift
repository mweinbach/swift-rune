import Testing
import RuneMotion
@testable import Rune

@Suite("Mounted layout and paint epochs")
struct CommitEpochTests {
    private func style(_ i: Int) -> Spring {
        Spring.smooth(duration: 0.25 + Float(i) / 512)
    }

    @Test func manyDistinctSpringsAndInsetsSurviveReorderingAndRest() throws {
        let rt = Runtime(state: false, viewport: Vec2(213, 140), pixelScale: 1) { flipped, _ in
            var list: [El<Bool>] = []
            for i in 0..<273 {
                let key = flipped ? 272 - i : i
                let cell: El<Bool> = el().key("cell-\(key)").size(100, 9)
                    .p(Float(key) / 128).animateLayout(style(key))
                    .hoverMotionWithin(style(key), style(key + 7))
                list.append(cell)
            }
            return col().key("scroll").sizeFull().scrollY().children(list)
        }
        for tick in 0..<3 {
            let now = Double(tick)
            rt.update(at: now) { state, tx in state = tick == 1; tx.instant() }
            _ = rt.frame(at: now)
            rt.rest(at: now)
            let rows = rt.flatNodes.dropFirst()
            #expect(rows.count == 273)
            for (i, item) in rows.enumerated() {
                let key = tick == 1 ? 272 - i : i
                #expect(item.el.layout.padding.left == Float(key) / 128)
                #expect(item.el.layoutAnim == LayoutAnim(spring: style(key)))
                let curves = try #require(item.el.hoverWithinCurves())
                #expect(curves.enter == Anim<Float>(curve: .spring(style(key))))
                #expect(curves.exit == Anim<Float>(curve: .spring(style(key + 7))))
            }
        }
    }

    @Test func aChangedMotionInkOrVisibilityCannotKeepTheOldPaint() {
        let rt = Runtime(state: false, viewport: Vec2(160, 220), pixelScale: 1) { changed, _ -> El<Bool> in
            let f: Float = changed ? 0.18 : 0.75
            let color: Color = changed ? .black : .white
            return col().sizeFull()
                .child(el().key("stable").size(60, 10).bg(.white))
                .child(el().key("motion").size(60, 10).animateLayout(Spring.smooth(duration: f)))
                .child(el().key("hover").size(60, 10).hoverMotionWithin(Spring.smooth(duration: f), style(3)))
                .child(text("box").key("ring").size(60, 15).spanRing(0..<3, color))
                .child(text("box").key("span").size(60, 15).spanBox(0..<3, SpanBox(bg: color)))
                .child(el().key("inherited").size(60, 15).hidden(changed))
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.02) { changed, _ in changed = true }
        _ = rt.frame(at: 0.02)
        let damage = rt.frameDamage()
        #expect(!damage.repainted.contains { $0.hasSuffix("stable") })
        for suffix in ["motion", "hover", "ring", "span", "inherited"] {
            #expect(damage.repainted.contains { $0.hasSuffix(suffix) }, "missing \(suffix)")
        }
    }

    @Test func aChangedLargeContentLabelRetiresOnlyItsOwnKeepRecord() {
        let rt = Runtime(state: false, viewport: Vec2(160, 80)) { changed, _ -> El<Bool> in
            col().sizeFull()
                .child(el().key("stable").size(60, 20).largeContent("open"))
                .child(el().key("change").size(60, 20).largeContent(changed ? "pause" : "play"))
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.02) { changed, _ in changed = true }
        _ = rt.frame(at: 0.02)
        let damage = rt.frameDamage()
        #expect(!damage.repainted.contains { $0.hasSuffix("stable") })
        #expect(damage.repainted.contains { $0.hasSuffix("change") })
        #if DEBUG
        let list: El<Bool> = col().virtualSelectionSkipEager(false)
        #expect(MemoDifference.first(list, list.virtualSelectionSkipEager(), state: false) != nil)
        #endif
    }

    @Test func promotingAPlainChildIntoAFieldWidgetInvalidatesItsHitRecord() {
        struct Form {
            var edit = TextEdit("first\nnext")
            var widget = false
        }
        let rt = Runtime(state: Form(), viewport: Vec2(210, 120), pixelScale: 1) { model, _ in
            let child: El<Form> = el().key("widget").wFull().h(14)
            let field = textInput(key: "field", \Form.edit).singleLine(false).size(180, 90)
            return model.widget ? field.lineWidget(at: 0, height: 14, child: child) : field.child(child)
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.03) { state, _ in state.widget = true }
        _ = rt.frame(at: 0.03)
        let damage = rt.frameDamage()
        #expect(damage.repainted.contains { $0.hasSuffix("field") })
        #expect(damage.repainted.contains { $0.hasSuffix("widget") })
    }
}
