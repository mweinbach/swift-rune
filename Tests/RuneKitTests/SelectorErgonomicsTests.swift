import Testing
@testable import Rune
@testable import RuneKit

@Suite("Select ergonomics and floating boundaries")
struct SelectorErgonomicsTests {
    private let kit = Kit.neutral(dark: true)

    private func mounted(_ width: Float = 360, _ height: Float = 340,
                         _ body: @escaping (inout [El<Int>]) -> El<Int>) -> Runtime<Int> {
        let rt = Runtime(state: 0, viewport: Vec2(width, height)) { _, _ in
            var layer: [El<Int>] = []
            let content = body(&layer)
            return root(content, layer)
        }
        rt.frame(at: 0)
        rt.settleAll()
        rt.frame(at: 1)
        return rt
    }

    @Test func openFieldCompositesHoverOntoItsBase() throws {
        let kit = Kit.neutral(dark: true)
        let rt = mounted { _ in
            Select<Int>("pick", options: ["Alpha"]).current("Alpha")
                .appearance(.field).open().trigger(kit: kit).key("field")
        }
        let field = try #require(rt.element(byKey: "field"))
        #expect(field.fill == over(kit.c.hover, kit.c.bgBase))
    }

    @Test func selectConfinesOverlaysInEitherBuildOrderAndSupportsSeparateLayers() throws {
        func panel(_ boundary: String?, placementFirst: Bool = false,
                   clear: Bool = false, split: Bool = false) throws -> [Float] {
            let rt = mounted { layer in
                let basic = Select<Int>("pick", options: ["Alpha", "Beta", "Gamma"]).current("Alpha").open()
                var pick = basic
                if placementFirst { pick = pick.placement(.bottomStart) }
                if let boundary { pick = pick.boundary(boundary) }
                if !placementFirst { pick = pick.placement(.bottomStart) }
                if clear { pick = pick.boundary("") }
                let trigger: El<Int>
                if split {
                    trigger = basic.buildTrigger(kit)
                    pick.buildOverlay(kit, &layer)
                } else {
                    trigger = pick.build(kit: kit, layer: &layer)
                }
                let pane = col().key("pane").wFull().h(180).pt(120).pl(20).child(trigger)
                return col().wFull().hFull().child(pane)
            }
            return try #require(rt.element(byKey: "pick-content")).rect
        }

        let unbounded = try panel(nil)
        #expect(unbounded[1] + unbounded[3] > 180.5)
        let bounded = try panel("pane")
        #expect(bounded[1] >= -0.5)
        #expect(bounded[1] + bounded[3] <= 180.5)
        #expect(bounded[1] < 120)
        #expect(try panel("pane", placementFirst: true) == bounded)
        #expect(try panel("pane", split: true) == bounded)
        #expect(try panel("pane", clear: true) == unbounded)
        #expect(try panel("missing") == unbounded)
    }

    @Test func selectHeightCanGrowShrinkAndReset() throws {
        func height(_ values: [Float], split: Bool = false) throws -> Float {
            let rt = mounted(400, 600) { layer in
                let options = (0..<40).map { "Option \($0)" }
                let basic = Select<Int>("tall", options: options).current("Option 0").open()
                let pick = values.reduce(basic) { $0.maxHeight($1) }
                let trigger: El<Int>
                if split {
                    trigger = basic.buildTrigger(kit)
                    pick.buildOverlay(kit, &layer)
                } else {
                    trigger = pick.build(kit: kit, layer: &layer)
                }
                return col().wFull().hFull().p(16).child(trigger)
            }
            let rect = try #require(rt.element(byKey: "tall-content")).rect
            #expect(rect[0].isFinite && rect[1].isFinite && rect[2].isFinite && rect[3].isFinite)
            return rect[3]
        }
        let normal = try height([])
        #expect(abs(normal - Select<Int>.listboxMaxHeight) < 0.5)
        #expect(abs(try height([340]) - 340) < 0.5)
        #expect(abs(try height([340], split: true) - 340) < 0.5)
        #expect(abs(try height([96]) - 96) < 0.5)
        for invalid: Float in [0, -1, .nan, .infinity, -.infinity] {
            #expect(try height([340, invalid]) == normal)
        }
    }

    @Test func helpBelongsToTheTriggerIncludingDisabledAndSeparateBuilds() {
        let rt = mounted { layer in
            let pick = { (key: String) in Select<Int>(key, options: ["A", "B"]).current("A") }
            return col().wFull().hFull().gap(4)
                .child(pick("plain").build(kit: kit, layer: &layer))
                .child(pick("inline").label("Model").help("Choose a model").build(kit: kit, layer: &layer))
                .child(pick("field").appearance(.field).help("Choose a theme").build(kit: kit, layer: &layer))
                .child(pick("disabled").disabled().help("Syncing").build(kit: kit, layer: &layer))
                .child(pick("split").help("Split tip").buildTrigger(kit))
                .child(pick("blank").help("Tip").help(" \t\n").buildTrigger(kit))
        }
        for (key, tip) in [("inline", "Choose a model"), ("field", "Choose a theme"),
                           ("disabled", "Syncing"), ("split", "Split tip")] {
            #expect(rt.element(byKey: triggerKey(key))?.help == tip)
        }
        for key in ["plain", "blank"] {
            #expect(rt.element(byKey: triggerKey(key))?.help == nil)
        }
    }

    @Test func selectedFillDoesNotMaskTheActiveOptionOrDependOnTextScale() throws {
        let chosen = Color(r: 0.2, g: 0.3, b: 0.4, a: 1)
        func pick(_ fill: Color?, current: String = "beta", highlighted: String? = nil) -> Runtime<Int> {
            var custom = kit
            var metrics = custom.popupRowMetrics()
            metrics.selectedFill = fill
            custom.metrics.popupRow = metrics
            #expect(custom.withTextScale(1.25).popupRowMetrics().selectedFill == fill)
            return mounted { layer in
                let items = [SelectOption("alpha", "Alpha"), SelectOption("beta", "Beta"),
                             SelectOption("legacy", "Legacy").disabled()]
                let node = Select<Int>.options("pick", items).current(current).highlighted(highlighted)
                    .open().build(kit: custom, layer: &layer)
                return col().wFull().hFull().p(16).child(node)
            }
        }
        #expect(kit.popupRowMetrics().selectedFill == nil)
        #expect(pick(nil).element(byKey: "pick-option-beta")?.fill == .transparent)
        let active = pick(chosen)
        #expect(active.element(byKey: "pick-option-alpha")?.fill == .transparent)
        let selected = try #require(active.element(byKey: "pick-option-beta"))
        #expect(selected.fill == chosen)
        #expect(selected.effectiveFill == chosen)
        let highlighted = pick(chosen, highlighted: "beta")
        #expect(highlighted.element(byKey: "pick-option-beta")?.fill == kit.c.hover)
        #expect(pick(chosen, current: "legacy").element(byKey: "pick-option-legacy")?.fill == chosen)
    }

    @Test(arguments: [true, false])
    func popoverAndHoverCardFlipInsideThePaneAfterPlacementChanges(styled: Bool) throws {
        func panels(_ key: String, clear: Bool = false) throws -> [[Float]] {
            let rt = mounted(800, 600) { layer in
                let p: El<Int>, c: El<Int>
                if styled {
                    var pop = Popover<Int>("pop").trigger(el().size(80, 30)).open(true).width(220)
                        .child(col().size(180, 40)).boundary(key)
                    var card = HoverCard<Int>("card").trigger(el().size(80, 30)).open(true).width(220)
                        .child(col().size(180, 40)).boundary(key)
                    if clear { pop = pop.boundary(""); card = card.boundary("") }
                    p = pop.placement(.rightStart).gutter(8).build(kit: kit, layer: &layer)
                    c = card.placement(.rightStart).gutter(8).build(kit: kit, layer: &layer)
                } else {
                    var pop = Headless.Popover<Int>("pop").trigger(el().size(80, 30)).open(true)
                        .content(col().size(220, 40)).boundary(key)
                    var card = Headless.HoverCard<Int>("card").trigger(el().size(80, 30)).open(true)
                        .content(col().size(220, 40)).boundary(key)
                    if clear { pop = pop.boundary(""); card = card.boundary("") }
                    p = pop.placement(.rightStart).gap(8).build(layer: &layer)
                    c = card.placement(.rightStart).gap(8).build(layer: &layer)
                }
                let pane = el().key("pane").absolute(x: 100, y: 0).size(400, 600)
                    .child(el().absolute(x: 300, y: 80).w(80).child(p))
                    .child(el().absolute(x: 300, y: 200).w(80).child(c))
                return el().size(800, 600).child(pane)
                    .child(el().key("drawer").absolute(x: 500, y: 0).size(300, 600))
            }
            return try [contentKey("pop"), hoverCardKey("card")].map { key in
                try #require(rt.element(byKey: key)).rect
            }
        }
        let normal = try panels("")
        for rect in normal { #expect(rect[0] > 479) }
        for rect in try panels("pane") {
            #expect(rect[0] >= 99.5)
            #expect(rect[0] + rect[2] <= 400.5)
        }
        #expect(try panels("pane", clear: true) == normal)
        #expect(try panels("missing") == normal)
    }
}
