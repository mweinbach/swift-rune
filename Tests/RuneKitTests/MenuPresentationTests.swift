import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Menu presentation, submenu activation and popup fallback")
struct MenuPresentationTests {
    private struct App {
        var open = true
        var export = false
        var share = false
        var picked: [String] = []
    }

    private final class Driver {
        let rt: Runtime<App>
        var time: Double = 0

        init() {
            let count = Counter()
            rt = Runtime(state: App(), viewport: Vec2(640, 400)) { s, cx in
                count.value += 1
                let k = Kit.neutral(dark: false)
                var layer: [El<App>] = []
                let share = MenuItem<App>("Share").key("share").accessKey("h")
                    .submenu([.item(MenuItem("Mail").key("mail"))], open: s.share)
                    .onSubmenu { $0.share = $1 }
                let export = MenuItem<App>("Export").key("export").accessKey("e")
                    .submenu([.item(MenuItem("PDF").key("pdf"))], open: s.export)
                    .onSubmenu { $0.export = $1 }
                let readOnly = MenuItem<App>("Read only").key("read-only")
                    .submenu([.item(MenuItem("Locked"))], open: false)
                let menu = Menu<App>("file")
                    .trigger(el().key("open").size(72, 24).role(.button).focusable())
                    .label("File actions").open(s.open).showAccessKeys()
                    .item(MenuItem("Save & Close").key("save").accessKey("c")
                        .onSelect { $0.picked.append("save") })
                    .item(export).item(share)
                    .custom(el().key("custom").h(6))
                    .item(MenuItem("表示").key("show").accessKey("v"))
                    .item(readOnly)
                    .item(MenuItem("Disabled").key("off").disabled().onSelect { $0.picked.append("off") })
                    .onClose { $0.open = false }
                let trigger = menu.buildTrigger(kit: k)
                menu.buildOverlay(kit: k, layer: &layer, cx: cx)
                return RuneKit.root(col().sizeFull().p(12).child(trigger), layer)
            }
            counter = count
            rt.setFullKeyboardAccess(true)
            rt.setKeyboardCues(false)
            step()
        }

        private final class Counter { var value = 0 }
        private let counter: Counter
        var count: Int { counter.value }

        func step(_ elapsed: Double = 0.016) {
            time += elapsed
            rt.frame(at: time)
        }
        func info(_ key: String) -> ElementInfo? { rt.elements().first { $0.key == key && !$0.exiting } }
        func point(_ key: String) throws -> Vec2 {
            let r = try #require(info(key)?.rect)
            return Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
        }
        func click(_ key: String) throws {
            let position = try point(key)
            rt.pointerDown(at: position, at: time)
            rt.pointerUp(at: position, at: time)
            step()
        }
        func touch(_ key: String) throws {
            let position = try point(key)
            rt.touchDown(id: 11, at: position, time: time)
            time += 0.04
            rt.touchUp(id: 11, at: position, time: time)
            step()
        }
        func hover(_ key: String) throws {
            rt.pointerMove(to: try point(key), at: time)
            step(0.24)
            step()
        }
        func focus(_ key: String) {
            rt.update(at: time) { _, tx in tx.focus(key, ring: true) }
            step()
        }
        func key(_ key: Key) {
            _ = rt.keyDown(KeyEvent(key: key), at: time)
            step()
        }
    }

    @Test func accessKeyRangesAreUtf8AndNamesStayLiteral() {
        for (input, char, output, range) in [
            ("Save & Close", Character("c"), "Save & Close", 7..<8),
            ("Save As", "A", "Save As", 1..<2),
            ("Öffnen", "ö", "Öffnen", 0..<2),
            ("表示", "V", "表示(V)", 7..<8),
            ("表示(V)", "v", "表示(V)", 7..<8),
            ("Menu", "ß", "Menu(SS)", 5..<7),
        ] {
            let result = MenuAccessKey.underlined(input, key: char)
            #expect(result.0 == output)
            #expect(result.1 == range)
        }
        #expect(MenuAccessKey.character(KeyEvent(key: .text("é"))) == nil)
        #expect(MenuAccessKey.character(KeyEvent(key: .text("xy")), base: "X") == "X")
        let d = Driver()
        #expect(d.info("show")?.label == "表示")
        #expect(d.info("save")?.label == "Save & Close")
        #expect(d.info("open")?.expanded == true)
        #expect(d.info("custom")?.rect[3] == 6)
        #expect(d.rt.elements().contains { $0.text == "表示(V)" })
        #expect(d.rt.elements().contains { $0.text == "Save & Close" })
        d.focus("save")
        d.key(.text("v"))
        #expect(d.info("show")?.focused == true)
    }

    @Test func clickSwitchesSiblingAndNoOpReclickIsLiveOnly() throws {
        let d = Driver()
        try d.click("export")
        #expect(d.rt.state.export)
        #expect(d.info("export")?.focused == true)
        #expect(d.info("pdf") != nil)
        d.rt.checkLiveOnly(false)
        let count = d.count
        try d.click("export")
        #expect(d.rt.state.export)
        #expect(d.count == count)
        d.rt.checkLiveOnly(true)
        try d.click("share")
        #expect(!d.rt.state.export && d.rt.state.share)
        #expect(d.info("share")?.focused == true)
        try d.click("off")
        #expect(d.rt.state.picked.isEmpty)
        try d.click("save")
        #expect(d.rt.state.picked == ["save"])
        #expect(!d.rt.state.share)
    }

    @Test func touchAndAssistiveActionsOpenWithoutHover() throws {
        let d = Driver()
        try d.touch("share")
        #expect(d.rt.state.share)
        try d.touch("export")
        #expect(d.rt.state.export && !d.rt.state.share)
        #expect(d.rt.accessibilityAction("export", .collapse, at: d.time))
        d.step()
        #expect(!d.rt.state.export)
        #expect(d.info("export")?.focused == true)
        #expect(d.rt.accessibilityAction("share", .expand, at: d.time))
        d.step()
        #expect(d.rt.state.share)
        #expect(d.info("mail")?.focused == true)
        #expect(d.rt.accessibilityAction("share", .press, at: d.time))
        d.step()
        #expect(!d.rt.state.share)
        #expect(!d.rt.accessibilityAction("read-only", .press, at: d.time))
        #expect(!d.rt.accessibilityAction("off", .press, at: d.time))
    }

    @Test func keyboardWinsOverRestingCursorAndClosesSibling() throws {
        let d = Driver()
        try d.hover("export")
        #expect(d.rt.state.export)
        d.focus("share")
        d.key(.arrowRight)
        #expect(d.rt.state.share && !d.rt.state.export)
        #expect(d.info("mail")?.focused == true)
        d.step(0.5)
        #expect(d.rt.state.share && !d.rt.state.export)
        d.key(.escape)
        #expect(!d.rt.state.share && d.rt.state.open)
        d.key(.escape)
        #expect(!d.rt.state.open)
    }

    @Test func boundariesMaxWidthAndSplitBuild() throws {
        func bounds(_ boundary: String?, split: Bool, minimum: Float? = nil) throws -> [Float] {
            let rt = Runtime<Void>(state: (), viewport: Vec2(300, 300)) { _, cx in
                let k = Kit.neutral(dark: false)
                var layer: [El<Void>] = []
                var menu = Menu<Void>("m").open(true).maxWidth(112)
                    .trigger(el().size(40, 24)).gutter(0)
                if let minimum { menu = menu.minWidth(minimum).standard() }
                for i in 0..<6 { menu = menu.item(MenuItem("Very long label \(i)")) }
                if let boundary { menu = menu.boundary("pane").boundary(boundary) }
                let trigger: El<Void>
                if split {
                    trigger = menu.buildTrigger(kit: k)
                    menu.buildOverlay(kit: k, layer: &layer, cx: cx)
                } else {
                    trigger = menu.build(kit: k, layer: &layer, cx: cx)
                }
                let root: El<Void> = col().sizeFull()
                    .child(el().key("pane").absolute(x: 0, y: 0).size(300, 180))
                    .child(trigger.absolute(x: 36, y: 120))
                return RuneKit.root(root, layer)
            }
            rt.frame(at: 0)
            return try #require(rt.element(byKey: "m-menu")?.rect)
        }
        let unbounded = try bounds(nil, split: false)
        #expect(unbounded[2] == 112)
        #expect(unbounded[1] + unbounded[3] > 180.5)
        let bounded = try bounds("pane", split: false)
        #expect(bounded[1] >= -0.5 && bounded[1] + bounded[3] <= 180.5)
        #expect(try bounds("pane", split: true) == bounded)
        #expect(try bounds("", split: true) == unbounded)
        #expect(try bounds("missing", split: true) == unbounded)
        #expect(try bounds(nil, split: false, minimum: 170)[2] == 170)
    }

    @Test func fallbackForwardsNestedAccessKeysAndPerRequestPath() {
        let sub = PopupMenu().accessKey("s")
            .item(PopupMenuItem(id: "mail", title: "Mail").accessKey("m"))
        let popup = PopupMenu().item(PopupMenuItem(id: "copy", title: "Copy").accessKey("c"))
            .submenu("Share", sub)
        func request() -> PopupMenuRequest {
            PopupMenuRequest(
                menu: popup, anchor: .point(40, 40),
                point: PointerPress(window: Vec2(40, 40), local: Vec2(40, 40), elementSize: .zero),
                anchorRect: nil, minWidth: 160, positioned: nil
            )
        }
        let shown = request()
        let other = request()
        let rt = Runtime(state: App(), viewport: Vec2(560, 380)) { state, cx in
            var layer: [El<App>] = []
            if state.open {
                let menu = Menu<App>.fromPopupMenu("pm", request: shown) { s, picked, _ in
                    if let picked { s.picked.append(picked) }
                    s.open = false
                }
                menu.buildOverlay(kit: .neutral(dark: true), layer: &layer, cx: cx)
            }
            return RuneKit.root(el().sizeFull(), layer)
        }
        rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.focus("pm-item-copy", ring: true) }
        rt.frame(at: 0.02)
        #expect(rt.keyDown(KeyEvent(key: .text("s")), at: 0.03))
        rt.frame(at: 0.04)
        #expect(shown.submenuOpenPath == [1])
        #expect(other.submenuOpenPath.isEmpty)
        #expect(rt.element(byKey: "pm-item-mail")?.focused == true)
        #expect(rt.keyDown(KeyEvent(key: .text("m")), at: 0.05))
        rt.frame(at: 0.06)
        #expect(shown.submenuOpenPath.isEmpty)
        #expect(rt.state.picked == ["mail"])
        #expect(!rt.state.open)
    }
}
