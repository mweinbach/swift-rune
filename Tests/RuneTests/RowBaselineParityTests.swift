import Testing
@testable import Rune
import RuneMotion

@Suite("First-line baselines in flex rows")
struct RowBaselineParityTests {
    private let big = TextStyle(size: 22, weight: 600)
    private let small = TextStyle(size: 12, weight: 400)

    /// Derive the painted baseline from line metrics, independently of Taffy's result.
    private func painted<S>(_ rt: Runtime<S>, _ key: String) throws -> Float {
        let info = try #require(rt.element(byKey: key))
        let index = try #require(rt.nodeByPath[info.path])
        let node = rt.flatNodes[index]
        let box = try #require(rt.nodeTextLayouts[node.nodeId]?.box)
        let first = try #require(box.shaped.lineBaselinesPx.first)
        let point = info.rect[1] + (rt.textInsets(node).top + first / box.pixelScale) * info.scale
        let baseline = try #require(info.baseline)
        #expect(abs(point - baseline) <= 0.02, "inspected baseline for \(key) = \(baseline), painted = \(point)")
        return point
    }

    private func aligned<S>(_ rt: Runtime<S>, _ keys: [String]) throws {
        let title = try painted(rt, keys[0])
        for key in keys.dropFirst() {
            let value = try painted(rt, key)
            #expect(abs(title - value) <= 0.25, "\(keys[0]) = \(title), \(key) = \(value)")
        }
    }

    @Test(arguments: [Float(1), 2], [false, true])
    func nestedAndCenteredChips(_ scale: Float, _ native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(600, 220), pixelScale: scale) { _, _ in
            let chip: El<Void> = row().key("chip").h(30).px(8).itemsCenter()
                .child(text("Chip").key("chipText").font(small))
            let nested: El<Void> = row().key("nested").py(4)
                .child(text("Nested").key("nestedText").font(small))
            let title: El<Void> = row().itemsBaseline().gap(8)
                .child(text("Title").key("title").font(big))
                .child(text("Word").key("word").font(small))
                .child(chip).child(nested)
            let tall: El<Void> = row().itemsBaseline().gap(8)
                .child(text("Title").key("tallTitle").font(big))
                .child(row().key("tall").h(72).itemsCenter()
                    .child(text("Chip").key("tallText").font(small)))
            let center: El<Void> = row().itemsCenter().gap(8)
                .child(text("Title").key("centerTitle").font(big))
                .child(text("Word").key("centerWord").font(small))
            return col().size(600, 220).p(8).gap(10).children([title, tall, center])
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        try aligned(rt, ["title", "word", "chipText", "nestedText"])
        let title = try painted(rt, "title")
        for key in ["chip", "nested"] {
            let baseline = try #require(rt.element(byKey: key)?.baseline)
            #expect(abs(title - baseline) <= 0.02)
        }
        try aligned(rt, ["tallTitle", "tallText"])
        let titleY = try #require(rt.element(byKey: "tallTitle")?.rect[1])
        let chipY = try #require(rt.element(byKey: "tall")?.rect[1])
        #expect(titleY > chipY)
        let centerTitle = try painted(rt, "centerTitle")
        let centerWord = try painted(rt, "centerWord")
        #expect(abs(centerTitle - centerWord) > 0.5)
    }

    @Test func alignedInputsRichTextAndLiveContent() throws {
        struct Model {
            var single = TextEdit("hello")
            var multi = TextEdit("first\nsecond", multiline: true)
            var empty = TextEdit()
            var live = LiveText("000")
        }
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(640, 120), pixelScale: 1) { state, _ in
            let single: El<Model> = textInput(key: "single", \Model.single).font(small)
                .singleLine().size(90, 32).px(6).alignY(.center)
            let multi: El<Model> = textInput(key: "multi", \Model.multi).font(small)
                .w(90).py(4).border(1, .white).borderLayout()
            let empty: El<Model> = textInput(key: "empty", \Model.empty).font(small).singleLine().w(60)
            let richLabel: El<Model> = rich([TextSpan("Big", size: 20), TextSpan("small")]).key("rich").font(small)
            return row().size(640, 120).p(8).gap(8).itemsBaseline()
                .child(text("Title").key("title").font(big))
                .children([richLabel, single, multi, empty])
                .child(text("000").key("live").font(small).liveText(state.live))
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.live.set("999"))
        _ = rt.frame(at: 0.016)
        rt.setViewport(Vec2(620, 120))
        _ = rt.frame(at: 0.032)
        try aligned(rt, ["title", "rich", "single", "multi", "empty", "live"])
    }

    @Test(arguments: [false, true])
    func verticalAlignmentChangesInvalidateLayout(_ native: Bool) throws {
        let rt = Runtime<Align>(state: .start, viewport: Vec2(400, 120), pixelScale: 2) { align, _ in
            row().size(400, 120).p(8).gap(8).itemsBaseline()
                .child(text("Title").key("title").font(big))
                .child(text("Padded").key("padded").font(small).pt(7).pb(3).border(2, .white).borderLayout())
                .child(text("Boxed").key("boxed").font(small).h(48).alignY(align))
        }
        var ys: [Float] = []
        for alignment in [Align.start, .center, .end] {
            rt.update { s, tx in s = alignment; tx.instant() }
            if native { _ = rt.renderFrame(at: 0.01) } else { _ = rt.frame(at: 0.01) }
            try aligned(rt, ["title", "padded", "boxed"])
            ys.append(try #require(rt.element(byKey: "title")?.rect[1]))
        }
        #expect(ys[0] < ys[1] && ys[1] < ys[2])
    }

    @Test(arguments: [Float(1), 2])
    func truncatedAndFullHaveSameBaseline(_ scale: Float) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(480, 80), pixelScale: scale) { _, _ in
            row().size(480, 80).p(8).itemsBaseline().gap(12)
                .child(text("A long text label").key("full").font(big))
                .child(text("A long text label").key("cut").font(big).w(60).truncate())
        }
        _ = rt.frame(at: 0)
        try aligned(rt, ["full", "cut"])
        #expect(rt.element(byKey: "cut")?.textCut == true)
    }

    @Test func settersAndPerChildOverrides() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(480, 240), pixelScale: 1) { _, _ in
            var setters: El<Void> = row().gap(8)
            setters.setItemsBaseline()
            var little: El<Void> = text("Small").key("little").font(small)
            little.setSelfBaseline()
            let a: El<Void> = row().itemsStart().gap(8)
                .child(text("Big").key("a").font(big).selfBaseline())
                .child(text("Small").key("b").font(small).selfBaseline())
                .child(text("Top").key("c").font(small))
            let b: El<Void> = row().itemsBaseline().gap(8)
                .child(text("Big").key("d").font(big))
                .child(text("Small").key("e").font(small).selfStart().selfAuto())
                .child(text("Top").key("f").font(small).selfStart())
            return col().size(480, 240).p(8).gap(12).child(a).child(b)
                .child(setters.child(text("Big").key("large").font(big)).child(little))
        }
        _ = rt.frame(at: 0)
        try aligned(rt, ["a", "b"])
        try aligned(rt, ["d", "e"])
        try aligned(rt, ["large", "little"])
        for (top, baseline) in [("c", "b"), ("f", "e")] {
            let topY = try #require(rt.element(byKey: top)?.rect[1])
            let baseY = try #require(rt.element(byKey: baseline)?.rect[1])
            #expect(topY < baseY)
        }
    }

    @Test func emptyBoxesUseBottomAndOmitLeafBaseline() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(480, 80)) { _, _ in
            row().itemsBaseline().gap(6)
                .child(el().key("short").size(24, 14))
                .child(el().key("tall").size(24, 38))
        }
        _ = rt.frame(at: 0)
        let a = try #require(rt.element(byKey: "short"))
        let b = try #require(rt.element(byKey: "tall"))
        #expect(a.baseline == nil && b.baseline == nil)
        #expect(a.rect[1] + a.rect[3] == b.rect[1] + b.rect[3])
    }

    @Test func scriptsAndSecureFields() throws {
        struct Model { var secret = TextEdit("hunter2") }
        var state = Model()
        state.secret.isSecure = true
        let rt = Runtime<Model>(state: state, viewport: Vec2(560, 200)) { _, cx in
            let scale = cx.systemTextScale()
            let style = TextStyle(size: 13 * scale, weight: 500)
            let row1: El<Model> = row().itemsBaseline().gap(8)
                .child(text("Title").key("latin").font(TextStyle(size: 20 * scale, weight: 600)))
                .child(text("日本語").key("cjk").font(style))
                .child(text("العربية").key("arabic").font(style))
            let row2: El<Model> = row().itemsBaseline().gap(8)
                .child(text("secret-value").key("label").font(style).secure())
                .child(textInput(key: "input", \Model.secret).font(style).singleLine().w(80))
            return col().size(560, 200).p(8).gap(12).children([row1, row2])
        }
        for scale in [Float(1), 1.3, 1.6] {
            rt.setSystemTextScale(scale)
            rt.settleAll()
            _ = rt.frame(at: Double(scale))
            try aligned(rt, ["latin", "cjk", "arabic"])
            for key in ["label", "input"] {
                let info = try #require(rt.element(byKey: key))
                #expect(info.secure && info.baseline == nil)
            }
        }
    }
}
