import Foundation
import Rune
import RuneKit
import Testing

@MainActor
@Suite("Tooltip and hover card behavior")
struct HeadlessTooltipTests {
    @Test func cancelWarmSkipAndStaleWake() {
        var state = TooltipState.tooltip()
        func event(_ event: TooltipEvent) -> [TooltipEffect] { Array(state.step(event)) }
        #expect(event(.triggerEnter(now: 0)) == [.wakeAt(0.6)])
        #expect(!state.isOpen && state.nextDue == 0.6)
        #expect(event(.triggerLeave(now: 0.2)).isEmpty)
        #expect(state.phase == .closed && state.lastClosed == nil)
        #expect(event(.triggerEnter(now: 0.4)) == [.wakeAt(1)])
        #expect(event(.tick(now: 0.6)).isEmpty)
        #expect(event(.tick(now: 0.9995)) == [.opened])
        #expect(state.isOpen && state.nextDue == nil)
        #expect(event(.triggerLeave(now: 1.2)) == [.closed])
        #expect(state.lastClosed == 1.2)
        #expect(event(.triggerEnter(now: 1.4)) == [.opened])
        #expect(event(.press(now: 1.41)) == [.closed])
        #expect(state.lastClosed == nil)
        #expect(event(.triggerEnter(now: 2)) == [.wakeAt(2.6)])
        #expect(event(.escape(now: 2.2)).isEmpty && state.phase == .closed)
        #expect(event(.focus(now: 4)) == [.opened])
        #expect(event(.triggerLeave(now: 4.1)).isEmpty && state.isOpen)
        #expect(event(.blur(now: 4.2)) == [.closed])
        state.reset()
        #expect(state == .tooltip())
    }

    @Test func cardHoverBridgesTheGapAcrossResetAndInvalidTimes() {
        var state = TooltipState.hoverCard()
        func event(_ event: TooltipEvent) -> [TooltipEffect] { Array(state.step(event)) }
        #expect(event(.triggerEnter(now: .nan)).isEmpty && state.phase == .closed)
        #expect(event(.focus(now: 0)).isEmpty)
        #expect(event(.triggerEnter(now: 0)) == [.wakeAt(0.3)])
        #expect(event(.tick(now: .infinity)).isEmpty)
        #expect(event(.tick(now: 0.3)) == [.opened])
        #expect(event(.press(now: 1)).isEmpty && state.isOpen)
        #expect(event(.triggerLeave(now: 2)) == [.wakeAt(2.2)])
        #expect(state.isOpen && state.phase == .closing(due: 2.2))
        #expect(event(.contentEnter(now: 2.1)).isEmpty && state.phase == .open)
        #expect(event(.tick(now: 2.5)).isEmpty && state.isOpen)
        #expect(event(.contentLeave(now: 3)) == [.wakeAt(3.2)])
        #expect(event(.tick(now: 3.2)) == [.closed])
        state = TooltipState(openDelay: .infinity, closeDelay: 0.2).interactive(false)
        #expect(event(.triggerEnter(now: 0)) == [.opened])
        #expect(event(.triggerLeave(now: 1)) == [.wakeAt(1.2)])
        #expect(event(.contentEnter(now: 1.1)).isEmpty)
        #expect(event(.tick(now: 1.2)) == [.closed])
        state = state.openDelay(-1).closeDelay(.nan).skipDelay(.infinity)
        #expect(event(.triggerEnter(now: 2)) == [.opened])
        #expect(event(.triggerLeave(now: 3)) == [.closed])
    }

    private struct Model {
        var open = false
        var linked = false
        var over = false
        var focused = false
        var card = false
        var escapes = 0
    }
    private final class Driver<S> {
        let rt: Runtime<S>
        var now = 0.0
        init(_ rt: Runtime<S>) {
            self.rt = rt
            frame()
        }

        func step() -> Double { now += 0.016; return now }
        func frame() { _ = rt.frame(at: step()) }

        func press(_ key: Key, _ mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: step())
            frame()
        }
        func node(_ key: String) throws -> [String: Any] {
            func find(_ node: [String: Any]) -> [String: Any]? {
                if node["key"] as? String == key { return node }
                for child in node["children"] as? [[String: Any]] ?? [] {
                    if let hit = find(child) { return hit }
                }
                return nil
            }
            let tree = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON(pretty: false).utf8))
            return try #require(find((tree as? [String: Any]) ?? [:]), "Missing \(key)")
        }
    }

    @Test func tooltipAccessibilityHoverFocusAndEscape() throws {
        let d = Driver(Runtime(state: Model(), viewport: Vec2(400, 300), reducedMotion: true) { state, _ in
            var layer: [El<Model>] = []
            let button = Headless.Button<Model>(text("Save").size(80, 28)).label("Save").build().key("save-btn")
            let tip = Headless.Tooltip<Model>("save-tip").trigger(button).open(state.open)
                .placement(.top).gap(6).label("Saves changes to disk")
                .onTriggerHover { s, over, _ in s.over = over }
                .onTriggerFocus { s, focus, _ in s.focused = focus }
                .onContentHover { s, over, _ in s.card = over }
                .onEscape { s, _ in s.open = false; s.escapes += 1 }
                .describeTrigger(!state.linked).describedBy(state.linked)
                .contentWith { col().size(140, 24).child(text("Help").a11yHidden()) }
            let trigger = tip.build(&layer)
            return RuneKit.root(col().sizeFull().p(80).child(trigger), layer)
        })
        let rt = d.rt
        #expect(rt.element(byKey: "save-tip-tooltip") == nil)
        let point = try #require(rt.find("save-btn"))
        rt.pointerMove(to: point, at: d.step())
        d.frame()
        #expect(rt.state.over)
        d.press(.tab)
        #expect(rt.state.focused)
        rt.update(at: d.step()) { s, _ in s.open = true }
        d.frame()
        let node = try d.node("save-tip-tooltip")
        #expect(node["role"] as? String == "tooltip" && node["name"] as? String == "Saves changes to disk")
        var button = try d.node("save-btn")
        #expect(button["description"] as? String == "Saves changes to disk")
        let anchor = try #require(rt.element(byKey: "save-tip-trigger"))
        let floating = try #require(rt.element(byKey: "save-tip-tooltip"))
        #expect(abs(floating.rect[1] + floating.rect[3] + 6 - anchor.rect[1]) < 0.1)
        rt.update(at: d.step()) { s, _ in s.linked = true }
        d.frame()
        button = try d.node("save-btn")
        #expect(button["description"] as? String == "Saves changes to disk")
        let tip = try #require(rt.find("save-tip-tooltip"))
        rt.pointerMove(to: tip, at: d.step())
        d.frame()
        #expect(rt.state.card)
        d.press(.escape)
        #expect(!rt.state.open && rt.state.escapes == 1)
        #expect(rt.element(byKey: "save-tip-tooltip") == nil)
    }

    @Test func cardSurfaceRoleAndHandlers() throws {
        var open = false
        var layers: [El<Int>] = []
        let anchor = Headless.HoverCard<Int>("lazy").contentWith {
            open = true
            return el()
        }.build(&layers)
        #expect(!open && layers.isEmpty && anchor.keyId == "lazy-trigger")
        _ = Headless.HoverCard<Int>("blank").open().role(" ").label("\t").build(&layers)
        #expect(layers[0].role == .group && layers[0].a11yLabel == nil)
        let d = Driver(Runtime(state: Model(open: true), viewport: Vec2(430, 350), reducedMotion: true) { model, _ in
            var layer: [El<Model>] = []
            let trigger = Headless.HoverCard<Model>("file").open(model.open).role("dialog")
                .trigger(text("File").size(90, 30).key("name")).placement(.bottom).gap(9)
                .label("File preview").description("Source")
                .onHover { state, over in state.card = over }
                .onTriggerHoverTx { state, over, _ in state.over = over }
                .onEscapeHandler(TxHandler { (state: inout Model) in state.open = false; state.escapes += 1 })
                .content(col().size(170, 55)).build(layer: &layer)
            return RuneKit.root(col().sizeFull().p(60).child(trigger), layer)
        })
        let info = try d.node("file-card")
        #expect(info["role"] as? String == "dialog" && info["name"] as? String == "File preview")
        #expect(info["description"] as? String == "Source")
        let rt = d.rt
        rt.pointerMove(to: try #require(rt.find("name")), at: d.step())
        d.frame()
        #expect(rt.state.over)
        rt.pointerMove(to: try #require(rt.find("file-card")), at: d.step())
        d.frame()
        #expect(rt.state.card)
        d.press(.escape)
        #expect(!rt.state.open && rt.state.escapes == 1)
    }
}
