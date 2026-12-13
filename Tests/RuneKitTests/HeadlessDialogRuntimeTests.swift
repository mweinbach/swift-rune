import Foundation
import Rune
import RuneKit
import Testing

@MainActor
@Suite("Unstyled dialog layers")
struct HeadlessDialogRuntimeTests {
    private struct App {
        var open = true
        var closes = 0
        var background = 0
        var selections = 0
        var locked = false
        var alert = false
        var nonModal = false
        var outside = true
        var disabled = false
        var shield = false
    }

    private final class Driver {
        let rt: Runtime<App>
        var time = 0.0

        init(_ app: App = .init()) {
            rt = Runtime(state: app, viewport: Vec2(600, 400), pixelScale: 1, systemDark: true) { model, _ in
                var layers: [El<App>] = []
                let open = Headless.Button<App>(text("Open").size(90, 34)).label("Open").onPress {
                    $0.open = true
                    $0.background += 1
                }.build().key("open-btn")
                let first = Headless.Button<App>(text("First").size(80, 28)).label("First").build().key("first")
                let second = Headless.Button<App>(text("Second").size(80, 28)).label("Second")
                    .onPress { $0.selections += 1 }.build().key("second")
                var panel: El<App> = col().size(260, 160)
                if model.shield { panel = panel.child(Headless.Dialog<App>.focusShield()) }
                if model.alert {
                    panel = panel.child(text("Erase workspace?").key("heading"))
                        .child(text("All unsaved changes will be lost.").key("description"))
                }
                panel = panel.child(row().child(first).child(second))
                let close = TxHandler { (state: inout App) in
                    state.closes += 1
                    state.open = false
                }
                if model.alert {
                    Headless.AlertDialog<App>("confirm").open(model.open)
                        .labelledBy("heading").describedBy("description").focusReturn("open-btn")
                        .content(panel).onCloseHandler(close).build(&layers)
                } else {
                    var dialog = Headless.Dialog<App>("confirm").open(model.open)
                        .label("Delete file?").description("This cannot be undone.").role("  ")
                        .focusReturn("open-btn").modal(!model.nonModal).content(panel)
                    if !model.locked { dialog = dialog.onCloseHandler(close) }
                    dialog.clickOutside(model.outside).closeDisabled(model.disabled).build(layer: &layers)
                }
                return root(col().wFull().hFull().child(open), layers)
            }
            settle()
        }

        func settle() {
            rt.frame(at: time)
            rt.settleAll()
            time += 1.0 / 60
            rt.frame(at: time)
        }
        func key(_ key: Key) {
            _ = rt.keyDown(.init(key: key), at: time)
            settle()
        }
        func click(_ point: Vec2) {
            rt.pointerDown(at: point, at: time)
            rt.pointerUp(at: point, at: time)
            settle()
        }
        func update(_ body: (inout App) -> Void) {
            rt.update(at: time) { app, _ in body(&app) }
            settle()
        }
        var focus: String? { rt.elements().first { $0.focused && !$0.exiting }?.key }
        func a11y(_ key: String) throws -> [String: Any]? {
            let data = Data(rt.accessibilityJSON(pretty: false).utf8)
            let node = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            func find(_ current: [String: Any]) -> [String: Any]? {
                if current["key"] as? String == key { return current }
                for child in current["children"] as? [[String: Any]] ?? [] {
                    if let result = find(child) { return result }
                }
                return nil
            }
            return find(node)
        }
    }

    @Test func closedDialogSkipsLazyContent() {
        var calls = 0
        var layer: [El<Void>] = []
        Headless.Dialog<Void>(key: "x").open(false).contentWith {
            calls += 1
            return el()
        }.build(&layer)
        #expect(layer.isEmpty && calls == 0)
        let panel = Headless.AlertDialog<Void>("y").open().contentWith {
            calls += 1
            return el()
        }.intoDialog()
        panel.build(&layer)
        #expect(layer.compactMap(\.keyId) == ["y-scrim", "y-layer"])
        #expect(calls == 1)
        #expect(layer.last?.children.first?.keyId == "y-dialog")
    }

    @Test func modalPrunesBackgroundWrapsFocusAndRestoresTrigger() throws {
        let d = Driver(.init(open: false))
        d.key(.tab)
        #expect(d.focus == "open-btn")
        d.update { $0.open = true }
        let panel = try #require(try d.a11y("confirm-dialog"))
        #expect(panel["role"] as? String == "dialog" && panel["name"] as? String == "Delete file?")
        #expect(panel["description"] as? String == "This cannot be undone.")
        #expect((panel["states"] as? [String])?.contains("modal") == true)
        #expect(try d.a11y("open-btn") == nil)
        #expect(try d.a11y("confirm-scrim") == nil)
        #expect(d.rt.presented("confirm-scrim") != nil)
        #expect(d.rt.presented("confirm-layer") != nil)
        #expect(d.focus == "first")
        d.key(.tab)
        #expect(d.focus == "second")
        d.key(.tab)
        #expect(d.focus == "first")
        d.key(.escape)
        #expect(!d.rt.state.open && d.rt.state.closes == 1)
        #expect(d.focus == "open-btn")
        d.update { $0.open = true }
        d.click(Vec2(10, 10))
        #expect(!d.rt.state.open && d.rt.state.closes == 2)
        #expect(d.rt.state.background == 0)
        d.update { $0.open = true; $0.outside = false }
        d.click(Vec2(10, 10))
        #expect(d.rt.state.open && d.rt.state.closes == 2)
        d.key(.escape)
        #expect(!d.rt.state.open && d.rt.state.closes == 3)
        d.update { $0.open = true; $0.disabled = true }
        d.click(Vec2(10, 10))
        d.key(.escape)
        #expect(d.rt.state.open && d.rt.state.closes == 3)
    }

    @Test func callbackFreeDialogTrapsFocusAndIgnoresDismissal() throws {
        let d = Driver(.init(locked: true))
        let panel = try #require(try d.a11y("confirm-dialog"))
        #expect((panel["states"] as? [String])?.contains("modal") == true)
        #expect(d.focus == "first")
        d.key(.escape)
        d.click(Vec2(5, 5))
        #expect(d.rt.state.open && d.rt.state.closes == 0 && d.rt.state.background == 0)
    }

    @Test func alertUsesReferencesAndDefaultsToExplicitDismissal() throws {
        let d = Driver(.init(alert: true))
        let panel = try #require(try d.a11y("confirm-dialog"))
        #expect(panel["role"] as? String == "alertdialog")
        #expect(panel["name"] as? String == "Erase workspace?")
        #expect(panel["description"] as? String == "All unsaved changes will be lost.")
        #expect((panel["states"] as? [String])?.contains("modal") == true)
        d.click(Vec2(5, 5))
        #expect(d.rt.state.open && d.rt.state.closes == 0)
        d.key(.escape)
        #expect(!d.rt.state.open && d.rt.state.closes == 1)
        #expect(d.focus == "open-btn")
    }

    @Test func nonModalLeavesBackgroundAccessibleAndAcceptsEscape() throws {
        let d = Driver(.init(nonModal: true))
        let panel = try #require(try d.a11y("confirm-dialog"))
        #expect((panel["states"] as? [String] ?? []).contains("modal") == false)
        #expect(try d.a11y("open-btn") != nil)
        #expect(d.rt.presented("confirm-scrim") == nil)
        d.click(Vec2(10, 10))
        #expect(d.rt.state.background == 1)
        d.rt.update(at: d.time) { _, tx in tx.focus("first") }
        d.settle()
        d.key(.escape)
        #expect(!d.rt.state.open && d.rt.state.closes == 1)
    }

    @Test func shieldPreservesLastButtonFocus() throws {
        let d = Driver(.init(locked: true, shield: true))
        #expect(d.focus == "first")
        d.key(.tab)
        #expect(d.focus == "second")
        let rect = try #require(d.rt.presented("confirm-dialog")).rect
        d.click(Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] - 20))
        #expect(d.focus == "second")
        #expect(d.rt.state.selections == 0)
    }

    @Test func erasedScrimClosesOnBothButtonsAndWrapsModal() {
        let close = TxHandler { (state: inout Int, _: inout Tx) in state += 1 }
        let rt = Runtime(state: 0, viewport: Vec2(280, 220), pixelScale: 1) { _, _ in scrimHandler("scrim", close) }
        rt.frame(at: 0)
        rt.pointerDown(at: Vec2(10, 10), button: .primary, at: 0.1)
        rt.pointerUp(at: Vec2(10, 10), button: .primary, at: 0.12)
        rt.frame(at: 0.2)
        #expect(rt.state == 1)
        rt.pointerDown(at: Vec2(10, 10), button: .secondary, at: 0.3)
        rt.pointerUp(at: Vec2(10, 10), button: .secondary, at: 0.32)
        rt.frame(at: 0.4)
        #expect(rt.state == 2)
        let pair: (El<Int>, Modal<Int>) = dismissalHandler("x", close)
        #expect(pair.0.keyId == "x" && pair.1(el()).isModal)
    }
}
