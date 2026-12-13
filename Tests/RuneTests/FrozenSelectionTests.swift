import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Stable displayed text while selecting")
struct FrozenSelectionTests {
    struct Model {
        var value = "1234"
        var enabled = true
        var secure = false
        var represented = true
        var ancestorSecure = false
        var optOut = false
        var memoized = false
        var slop: Float?
        var clicks = 0
        var edit = TextEdit("sample")
        let live = LiveText("1234")
        var reflow: Bool?
    }

    func runtime(_ model: Model = .init()) -> Runtime<Model> {
        let rt = Runtime(state: model, viewport: Vec2(440, 180), pixelScale: 1) { s, _ in
            var root: El<Model> = col().key("body").sizeFull().itemsStart().freezeWhileSelected(s.enabled)
            var counter: El<Model> = text(s.value).mono().h(28).selectable()
            if let reflow = s.reflow {
                counter = reflow ? counter.liveTextReflow(s.live) : counter.liveText(s.live)
            }
            if s.optOut { counter = counter.freezeWhileSelected(false) }
            if let slop = s.slop { counter = counter.onClick { $0.clicks += 1 }.clickSlop(slop) }
            if s.secure { counter = counter.secure().revealed() }
            if s.ancestorSecure { root = root.secure() }
            if s.represented {
                if s.memoized {
                    root = root.child(memo("counter-memo", deps: s.value) {
                        row().key("memo").itemsStart().child(counter.key("counter"))
                    })
                } else {
                    root = root.child(counter.key("counter"))
                }
            }
            return root.child(text(s.value).key("sibling").h(28).mono().selectable())
                .child(textInput(key: "edit", \Model.edit).w(160).h(40).selectable())
        }
        rt.setKeyPlatform(.linux)
        _ = rt.frame(at: 0)
        return rt
    }

    private func select(_ rt: Runtime<Model>) {
        rt.update { _, tx in tx.selectText("counter", range: 0..<2) }
        _ = rt.frame(at: 0.1)
        #expect(rt.selectedText() == "12")
    }

    @Test(arguments: [false, true]) func updatedSiblingCopyAccessAndRelease(memo: Bool) throws {
        var model = Model()
        model.memoized = memo
        let rt = runtime(model)
        select(rt)
        let w = try #require(rt.element(byKey: "counter")?.rect[2])
        #expect(rt.frozenSelectionTexts.count == 1)
        for word in ["I", "much longer text", "5678"] {
            rt.update { app, _ in app.value = word }
            _ = rt.frame(at: 0.2)
            #expect(rt.element(byKey: "counter")?.text == "1234")
            #expect(rt.element(byKey: "counter")?.rect[2] == w)
            #expect(rt.element(byKey: "sibling")?.text == word)
            #expect(rt.selectedText() == "12")
            #expect(rt.copySelectionContent()?.text == "12")
        }
        #expect(rt.keyDown(KeyEvent(key: .text("c"), mods: Mods(ctrl: true)), at: 0.3))
        #expect(rt.copyRequest == "12")
        #expect(rt.accessibilityJSON().contains("1234"))
        #expect(rt.accessibilityJSON().contains("5678"))
        rt.update { _, tx in tx.clearTextSelection() }
        _ = rt.frame(at: 0.4)
        #expect(rt.frozenSelectionTexts.isEmpty)
        #expect(rt.element(byKey: "counter")?.text == "5678")
        #expect(rt.selectedText() == nil)
    }

    @Test(arguments: [false, true]) func latchBeforeFirstMove(armed: Bool) throws {
        var model = Model()
        if armed { model.slop = 4 }
        let rt = runtime(model)
        let box = try #require(rt.element(byKey: "counter")?.rect)
        let a = Vec2(box[0] + 0.1, box[1] + 9)
        let b = Vec2(box[0] + box[2] / 2, a.y)
        rt.pointerMove(to: a, at: 0.01)
        rt.pointerDown(at: a, at: 0.02)
        #expect(rt.frozenSelectionTexts.count == 1)
        rt.update { app, _ in app.value = "5678" }
        _ = rt.frame(at: 0.03)
        #expect(rt.element(byKey: "counter")?.text == "1234")
        rt.pointerMove(to: b, at: 0.04)
        rt.pointerUp(at: b, at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.selectedText() == "12")
        #expect(rt.state.clicks == 0)
        rt.pointerDown(at: Vec2(390, 145), at: 0.07)
        rt.pointerUp(at: Vec2(390, 145), at: 0.08)
        _ = rt.frame(at: 0.09)
        #expect(rt.selectedText() == nil)
        #expect(rt.frozenSelectionTexts.isEmpty)
        #expect(rt.element(byKey: "counter")?.text == "5678")
    }

    @Test(arguments: [Double(0), 0.7])
    func releaseClickCancellationAndFocusImmediatelyRestoreTheLatestText(_ step: Double) throws {
        let rt = Runtime(state: Model(), viewport: Vec2(360, 220), pixelScale: 1) { state, _ in
            let style = TextStyle(size: 14, weight: 400, lineHeight: 20)
            var root: El<Model> = col().key("root").size(360, 220).p(10).gap(8)
            if state.represented {
                root = root.child(text(state.value).key("counter").font(style)
                    .selfStart().selectable().freezeWhileSelected(state.enabled))
            }
            return root.child(text(state.value).key("sibling").font(style))
                .child(el().key("button").size(60, 24).focusable().label("Next"))
                .child(el().key("blank").size(200, 60))
        }
        var now: Double = 0
        func frame() { _ = rt.frame(at: now) }
        func value() -> String? { rt.element(byKey: "counter")?.text }
        func width() -> Float { rt.element(byKey: "counter")?.rect[2] ?? 0 }
        func update(_ text: String) {
            rt.update(at: now) { state, _ in state.value = text }
            frame()
        }
        func restored(_ expected: String?) {
            let count = rt.frozenSelectionTexts.count
            #expect(count == 0)
            #expect(value() == expected)
        }
        func press(drag: Bool) throws -> Vec2 {
            now += step
            let box = rt.element(byKey: "counter")?.rect
            let rect = try #require(box)
            let start = Vec2(rect[0] + 0.5, rect[1] + rect[3] / 2)
            rt.pointerMove(to: start, at: now)
            rt.pointerDown(at: start, at: now)
            if drag {
                let end = Vec2(rect[0] + rect[2] / 2, start.y)
                rt.pointerMove(to: end, at: now)
                rt.pointerUp(at: end, at: now)
            }
            return start
        }
        frame()
        let initial = width()
        _ = try press(drag: true)
        frame()
        update("1234567890")
        #expect(value() == "1234")
        #expect(abs(width() - initial) < 0.01)
        let button = rt.find("blank")
        let blank = try #require(button)
        rt.pointerMove(to: blank, at: now)
        rt.pointerDown(at: blank, at: now)
        rt.pointerUp(at: blank, at: now)
        frame()
        restored("1234567890")
        #expect(width() > initial + 10)

        for cancel in [false, true] {
            update("1234")
            let start = try press(drag: false)
            update("5678")
            #expect(value() == "1234")
            if cancel { rt.cancelPointer(at: now) }
            else { rt.pointerUp(at: start, at: now) }
            frame()
            restored("5678")
        }

        enum Cause: CaseIterable { case clear, tab, disable, unmount }
        for cause in Cause.allCases {
            rt.update(at: now) { state, _ in state.enabled = true; state.value = "1234" }
            frame()
            _ = try press(drag: true)
            update("5678")
            #expect(value() == "1234")
            switch cause {
            case .clear: rt.update(at: now) { _, tx in tx.clearTextSelection() }
            case .tab: _ = rt.keyDown(KeyEvent(key: .tab), at: now)
            case .disable: rt.update(at: now) { state, _ in state.enabled = false }
            case .unmount: rt.update(at: now) { state, _ in state.represented = false }
            }
            frame()
            let selection = rt.selectedText()
            #expect(selection == nil)
            restored(cause == .unmount ? nil : "5678")
        }
    }

    @Test(arguments: [false, true], [false, true])
    func releaseRestartsClicksOnlyForNewContent(live: Bool, replace: Bool) throws {
        let model = Model()
        let rt = Runtime(state: model, viewport: Vec2(180, 60), pixelScale: 1) { state, _ in
            var label: El<Model> = text(state.value).key("counter").size(100, 28)
                .color(state.clicks == 0 ? .black : .white).selectable().freezeWhileSelected()
            if live { label = label.liveText(state.live) }
            return col().sizeFull().child(label)
        }
        _ = rt.frame(at: 0)
        let bounds = rt.element(byKey: "counter")?.rect
        let box = try #require(bounds)
        let point = Vec2(box[0] + 1, box[1] + 9)
        rt.pointerMove(to: point, at: 0.01)
        rt.pointerDown(at: point, at: 0.02)
        if live {
            if replace { model.live.setInstant("5678") }
        } else {
            rt.update(at: 0.03) { state, _ in
                state.clicks = 1
                if replace { state.value = "5678" }
            }
        }
        _ = rt.frame(at: 0.04)
        rt.pointerUp(at: point, at: 0.05)
        _ = rt.frame(at: 0.06)
        rt.pointerDown(at: point, at: 0.07)
        rt.cancelPointer(at: 0.08)
        _ = rt.frame(at: 0.09)

        // Cancelling preserves a real double-click word selection. If the
        // text changed, the new press is a collapsed one and can unfreeze.
        let selected = rt.selectedText()
        let count = rt.frozenSelectionTexts.count
        #expect(selected == (replace ? nil : "1234"))
        #expect(count == (replace ? 0 : 1))
    }

    @Test(arguments: [false, true]) func latestLiveValueWinsOnRelease(reflow: Bool) throws {
        var model = Model()
        model.reflow = reflow
        let rt = runtime(model)
        select(rt)
        let before = try #require(rt.element(byKey: "counter")?.rect[2])
        model.live.set("different")
        _ = rt.frame(at: 0.2)
        model.live.setInstant("a much longer value")
        rt.update { app, _ in app.value = "updated" }
        _ = rt.frame(at: 0.3)
        #expect(rt.element(byKey: "counter")?.text == "1234")
        #expect(rt.element(byKey: "counter")?.rect[2] == before)
        #expect(rt.selectedText() == "12")
        rt.update { _, tx in tx.clearTextSelection() }
        _ = rt.frame(at: 0.4)
        _ = rt.frame(at: 1)
        let after = try #require(rt.element(byKey: "counter"))
        #expect(after.text == "a much longer value")
        #expect(after.rect[2] > before)
        #expect(rt.frozenSelectionTexts.isEmpty)
        model.live.set("fine")
        _ = rt.frame(at: 1.1)
        #expect(rt.element(byKey: "counter")?.text == "fine")
    }

    @Test func releaseLandsOnlyThePreviouslyFrozenLabelForOneCommit() throws {
        let rt = Runtime(state: "one", viewport: Vec2(440, 180), pixelScale: 1) { value, _ in
            col().size(440, 180).itemsStart().child(
                text(value).key("label").selectable().freezeWhileSelected()
                    .animateLayout(Spring.smooth(duration: 3)))
        }
        rt.setSystemReducedMotion(false)
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.selectText("label", range: 0..<2) }
        _ = rt.frame(at: 0.1)
        rt.update { value, _ in value = "Catch up to the current streaming label" }
        _ = rt.frame(at: 0.2)
        #expect(rt.element(byKey: "label")?.text == "one")
        rt.update { _, tx in tx.clearTextSelection() }
        _ = rt.frame(at: 0.3)
        let label = try #require(rt.flatNodes.first { $0.key == "label" })
        #expect(!rt.scene.store.isAnimating(label.nodeId, Props.FRAME))
        #expect(rt.selectionState.unfrozenIds.isEmpty)
        rt.update { value, _ in value = "short" }
        _ = rt.frame(at: 0.4)
        #expect(rt.scene.store.isAnimating(label.nodeId, Props.FRAME))
    }

    @Test func optOutSecureAncestorsAndUnmountPurgeFrozenContent() {
        for action in 0..<5 {
            let rt = runtime()
            select(rt)
            rt.update { s, _ in
                s.value = "updated"
                switch action {
                case 0: s.enabled = false
                case 1: s.secure = true
                case 2: s.ancestorSecure = true
                case 3: s.optOut = true
                default: s.represented = false
                }
            }
            _ = rt.frame(at: 0.3)
            #expect(rt.frozenSelectionTexts.isEmpty)
            #expect(rt.selectedText() == nil)
            #expect(!rt.accessibilityJSON().contains("1234"))
            #expect(rt.element(byKey: "counter")?.text != "1234")
        }
    }

    @Test func groupSpanRetainsInteriorLabelsOnlyWhileCovered() {
        let rt = Runtime<String>(state: "A", viewport: Vec2(300, 200), pixelScale: 1) { value, _ in
            let first: El<String> = text(value + "-first").key("a").selectable().h(30)
            let middle: El<String> = text(value + "-middle").key("mid").selectable().h(30)
            let last: El<String> = text(value + "-last").key("z").selectable().h(30)
            return col().key("group").sizeFull().selectionGroup().freezeWhileSelected()
                .child(first).child(middle).child(last)
        }
        _ = rt.frame(at: 0)
        rt.update { _, tx in tx.selectAllText("group") }
        _ = rt.frame(at: 0.1)
        #expect(rt.frozenSelectionTexts.count == 3)
        rt.update { value, _ in value = "B" }
        _ = rt.frame(at: 0.2)
        #expect(rt.selectedText() == "A-first\nA-middle\nA-last")
        rt.update { _, tx in tx.selectText("mid", range: 0..<4) }
        _ = rt.frame(at: 0.3)
        #expect(rt.frozenSelectionTexts.count == 1)
        #expect(rt.selectedText() == "A-mi")
        #expect(rt.element(byKey: "a")?.text == "B-first")
        #expect(rt.element(byKey: "z")?.text == "B-last")
    }
}
