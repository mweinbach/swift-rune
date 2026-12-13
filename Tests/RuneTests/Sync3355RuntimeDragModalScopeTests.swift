import Foundation
import XCTest
@testable import Rune

// Upstream e8ce021c5 `crates/rune/src/runtime/input/modal_scope_tests.rs` (+ c2cf59210 additions)
// and c2cf59210 `crates/rune/src/runtime/input/focus_routing_tests.rs` additions:
// `El.modalScope` host-container modal isolation, and a modal returning focus to nothing.

/// Drives a runtime at a fixed 16 ms frame step, as the upstream tests' `rt.frame(0.016)` loops.
private final class ModalScopeDriver<S> {
    let rt: Runtime<S>
    var t: Double = 0

    init(_ rt: Runtime<S>) { self.rt = rt }

    func frame(_ dt: Double = 0.016) {
        t += dt
        _ = rt.frame(at: t)
    }

    func frames(_ n: Int, _ dt: Double = 0.016) {
        for _ in 0..<n { frame(dt) }
    }

    func press(_ key: Key, shift: Bool = false) {
        _ = rt.keyDown(KeyEvent(key: key, mods: shift ? Mods(shift: true) : .none), at: t)
        frames(10)
    }

    func shiftTab() { press(.tab, shift: true) }

    func center(_ key: String, file: StaticString = #filePath, line: UInt = #line) -> Vec2 {
        guard let r = rt.element(byKey: key)?.rect else {
            XCTFail("element \(key) not found", file: file, line: line)
            return Vec2(-1, -1)
        }
        return Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
    }

    func click(_ key: String, file: StaticString = #filePath, line: UInt = #line) {
        let p = center(key, file: file, line: line)
        rt.pointerMove(to: p, at: t)
        frame()
        rt.pointerDown(at: p, at: t)
        frame()
        rt.pointerUp(at: p, at: t)
        frames(10)
    }

    func hover(_ key: String) {
        rt.pointerMove(to: center(key), at: t)
        frame()
    }

    func inert(_ key: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let e = rt.elements().first(where: { $0.key == key }) else {
            XCTFail("element \(key) missing", file: file, line: line)
            return false
        }
        return e.inert
    }

    var focusedKey: String? { rt.elements().first(where: { $0.focused })?.key }

    func update(_ body: @escaping (inout S, inout Tx) -> Void) {
        rt.update(at: t, body)
    }

    // MARK: Accessibility JSON (`a11y_json` / `find_a11y`)

    func a11yTree() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON().utf8))) as? [String: Any] ?? [:]
    }

    static func find(_ node: [String: Any], _ key: String) -> [String: Any]? {
        if node["key"] as? String == key { return node }
        for c in (node["children"] as? [[String: Any]]) ?? [] {
            if let hit = find(c, key) { return hit }
        }
        return nil
    }

    static func states(_ node: [String: Any]?) -> [String] { (node?["states"] as? [String]) ?? [] }
}

/// `button(key)` in the upstream tests.
private func scopeButton<S>(_ key: String) -> El<S> {
    el().key(key).size(120, 28).role(.button).label(key).focusable(true)
}

final class Sync3355RuntimeDragModalScopeTests: XCTestCase {

    // `scoped_modal_isolates_host_pointer_hover_and_keeps_outside_interactive`
    func testScopedModalIsolatesHostPointerHoverAndKeepsOutsideInteractive() {
        struct S {
            var modal = true
            var clickOutside = true
            var useTrap = false
            var outsideClicks = 0
            var hostClicks = 0
            var modalClicks = 0
            var rootClicks = 0
            var outsideHovered = false
            var hostHovered = false
        }
        func view(_ s: S) -> El<S> {
            var host: El<S> = col().key("host").size(300, 200)
                .child(scopeButton("host-btn")
                    .onClick { (st: inout S) in st.hostClicks += 1 }
                    .onHoverChange { st, on, _ in st.hostHovered = on })
            if s.modal {
                var drawer: El<S> = col().key("drawer").absolute(x: 140, y: 20).size(140, 120)
                    .role(.dialog).label("Hosted drawer")
                    .child(scopeButton("modal-btn").onClick { (st: inout S) in st.modalClicks += 1 })
                if s.useTrap {
                    // Upstream `modal_trap()`: modal with no Escape / outside dismissal.
                    drawer = drawer.modal(true).modalClickOutside(false).modalTrap().modalScope("host")
                } else {
                    drawer = drawer.modal(clickOutside: s.clickOutside) { $0.modal = false }.modalScope("host")
                }
                host = host.child(drawer)
            }
            return col().key("root").wFull().hFull().onClick { (st: inout S) in st.rootClicks += 1 }
                .child(scopeButton("outside-btn")
                    .onClick { (st: inout S) in st.outsideClicks += 1 }
                    .onHoverChange { st, on, _ in st.outsideHovered = on })
                .child(host)
        }
        let d = ModalScopeDriver(Runtime(state: S(), viewport: Vec2(400, 320), pixelScale: 1.0, systemDark: true) {
            (s: S, _: inout Cx<S>) -> El<S> in view(s)
        })
        d.frames(10)

        XCTAssertFalse(d.inert("outside-btn"), "control outside host must stay non-inert")
        XCTAssertTrue(d.inert("host-btn"), "sibling inside host must become inert")
        XCTAssertFalse(d.inert("modal-btn"), "control inside scoped modal must stay non-inert")

        // Hovering inside inert host must not trigger hover; hovering outside host must work.
        d.hover("host-btn")
        XCTAssertFalse(d.rt.state.hostHovered, "inert host sibling must not receive hover")
        d.hover("outside-btn")
        XCTAssertTrue(d.rt.state.outsideHovered, "control outside host must receive hover")

        // Clicking outside host fires its handler and leaves the scoped modal open.
        d.click("outside-btn")
        XCTAssertEqual(d.rt.state.outsideClicks, 1)
        XCTAssertTrue(d.rt.state.modal, "clicking outside host must not dismiss scoped modal")

        // Clicking inside scoped modal fires modal button.
        d.click("modal-btn")
        XCTAssertEqual(d.rt.state.modalClicks, 1)

        // With modal_trap(), clicking inside host backdrop is swallowed without piercing to root or host-btn.
        d.update { s, _ in s.useTrap = true }
        d.frames(5)
        d.click("host-btn")
        XCTAssertEqual(d.rt.state.hostClicks, 0, "inert host button must not fire")
        XCTAssertEqual(d.rt.state.rootClicks, 0, "host backdrop must not pierce through to root")
        XCTAssertTrue(d.rt.state.modal, "modal_trap keeps modal open on host backdrop click")
        d.click("outside-btn")
        XCTAssertEqual(d.rt.state.outsideClicks, 2, "outside host stays clickable even with modal_trap")

        // With click_outside == true, clicking inside host outside modal dismisses modal without firing host-btn.
        d.update { s, _ in s.useTrap = false; s.clickOutside = true }
        d.frames(5)
        d.click("host-btn")
        XCTAssertFalse(d.rt.state.modal, "clicking inside host backdrop dismisses scoped modal")
        XCTAssertEqual(d.rt.state.hostClicks, 0, "dismissing click must not activate inert host button")
        XCTAssertEqual(d.rt.state.rootClicks, 0, "dismissing click must not pierce to root")
        XCTAssertFalse(d.inert("host-btn"), "host button becomes interactive again after dismissal")
    }

    // `scoped_modal_traps_tab_inside_modal_allows_outside_click_focus_and_restores_on_dismiss`
    func testScopedModalTrapsTabAllowsOutsideClickFocusAndRestoresOnDismiss() {
        struct S { var modal = false; var outsideClicks = 0 }
        func view(_ s: S) -> El<S> {
            var host: El<S> = col().key("host").size(300, 200)
                .child(scopeButton("host-opener").onClick { (st: inout S) in st.modal = true })
                .child(scopeButton("host-other"))
            if s.modal {
                host = host.child(
                    col().key("drawer").absolute(x: 140, y: 10).size(150, 120)
                        .role(.dialog).label("Drawer")
                        .modal(clickOutside: true) { $0.modal = false }
                        .modalScope("host")
                        .child(scopeButton("modal-a"))
                        .child(scopeButton("modal-b"))
                )
            }
            return col().wFull().hFull()
                .child(scopeButton("outside-1").onClick { (st: inout S) in st.outsideClicks += 1 })
                .child(scopeButton("outside-2"))
                .child(host)
        }
        let d = ModalScopeDriver(Runtime(state: S(), viewport: Vec2(420, 320), pixelScale: 1.0, systemDark: true) {
            (s: S, _: inout Cx<S>) -> El<S> in view(s)
        })
        d.rt.setFullKeyboardAccess(true)
        d.frame()

        // Tab to host-opener and activate it with Space.
        d.press(.tab)
        XCTAssertEqual(d.focusedKey, "outside-1")
        d.press(.tab)
        XCTAssertEqual(d.focusedKey, "outside-2")
        d.press(.tab)
        XCTAssertEqual(d.focusedKey, "host-opener")
        d.press(.space)
        XCTAssertTrue(d.rt.state.modal)
        XCTAssertEqual(d.focusedKey, "modal-a", "opening scoped modal focuses its own first Tab stop")

        // Tab and Shift+Tab trap strictly inside the scoped modal.
        d.press(.tab)
        XCTAssertEqual(d.focusedKey, "modal-b")
        d.press(.tab)
        XCTAssertEqual(d.focusedKey, "modal-a", "Tab wraps within scoped modal")
        d.shiftTab()
        XCTAssertEqual(d.focusedKey, "modal-b", "Shift+Tab wraps within scoped modal")

        // Clicking a focusable button outside host moves focus there and keeps it across commits.
        d.click("outside-1")
        XCTAssertEqual(d.rt.state.outsideClicks, 1)
        XCTAssertEqual(d.focusedKey, "outside-1", "clicking outside host focuses it")
        XCTAssertTrue(d.rt.state.modal, "scoped modal stays open when outside host takes focus")

        // Pressing Escape while focused outside host must not unexpectedly close the scoped modal.
        d.press(.escape)
        XCTAssertTrue(d.rt.state.modal, "Escape while focused outside host does not dismiss scoped modal")

        // Tab from outside-1 moves to outside-2 and never lands on inert host-opener or host-other.
        d.press(.tab)
        XCTAssertEqual(d.focusedKey, "outside-2")

        // Click back into modal -> Tab traps again, and Escape dismisses and restores focus to host-opener.
        d.click("modal-a")
        XCTAssertEqual(d.focusedKey, "modal-a")
        d.press(.tab)
        XCTAssertEqual(d.focusedKey, "modal-b")
        d.press(.escape)
        XCTAssertFalse(d.rt.state.modal)
        XCTAssertEqual(d.focusedKey, "host-opener", "dismissing scoped modal restores host-local opener focus")
    }

    // `scoped_modal_a11y_tree_and_web_mirror_isolate_only_host`
    func testScopedModalA11yTreeIsolatesOnlyHost() {
        struct S { var modal = false }
        func view(_ s: S) -> El<S> {
            var host: El<S> = col().key("host").size(260, 180)
                .child(scopeButton("host-btn").child(text("Inside host")))
            if s.modal {
                host = host.child(
                    col().key("drawer").size(160, 100)
                        .role(.dialog).label("Hosted modal")
                        .modal(clickOutside: true) { $0.modal = false }
                        .modalScope("host")
                        .child(scopeButton("modal-btn").child(text("Inside modal")))
                )
            }
            return col().wFull().hFull()
                .child(scopeButton("outside-host").child(text("Outside host")))
                .child(host)
        }
        let d = ModalScopeDriver(Runtime(state: S(), viewport: Vec2(400, 300), pixelScale: 1.0, systemDark: true) {
            (s: S, _: inout Cx<S>) -> El<S> in view(s)
        })
        d.frame(0)
        d.frame(0)
        typealias D = ModalScopeDriver<S>

        let before = d.a11yTree()
        XCTAssertNotNil(D.find(before, "outside-host"))
        XCTAssertNotNil(D.find(before, "host-btn"))

        d.update { s, _ in s.modal = true }
        d.frame(0)
        d.frame(0)

        // Runtime-side records (`ElementA11yInput.modalMember`, the element-list projection).
        let infos = d.rt.elements()
        XCTAssertEqual(infos.first(where: { $0.key == "host-btn" })?.a11yInput?.modalMember, false,
                       "host sibling is outside the modal reach")
        XCTAssertEqual(infos.first(where: { $0.key == "outside-host" })?.a11yInput?.modalMember, true)
        XCTAssertEqual(infos.first(where: { $0.key == "modal-btn" })?.a11yInput?.modalMember, true)
        XCTAssertEqual(infos.first(where: { $0.key == "drawer" })?.a11yInput?.isModal, false,
                       "host-scoped dialog records no window-wide modal state")
        XCTAssertTrue(infos.first(where: { $0.key == "host" })?.modalAncestor ?? false,
                      "inert host holding the modal stays an accessibility container")
        XCTAssertTrue(d.rt.isScopedModalPath(infos.first(where: { $0.key == "drawer" })?.path ?? ""))
        XCTAssertNil(d.rt.activeModalPath, "a host-scoped modal is not the whole-window modal")
        XCTAssertNotNil(d.rt.a11yModalGatePath)
        XCTAssertFalse(d.rt.a11yModalMemberPaths.contains(infos.first(where: { $0.key == "host-btn" })?.path ?? "-"))

        let open = d.a11yTree()
        XCTAssertNotNil(D.find(open, "outside-host"), "outside-host stays in a11y tree")
        let drawer = D.find(open, "drawer")
        XCTAssertNotNil(drawer, "scoped dialog in a11y tree")
        XCTAssertEqual(drawer?["role"] as? String, "dialog")
        XCTAssertNotNil(D.find(open, "modal-btn"), "modal child in a11y tree")
        XCTAssertNil(D.find(open, "host-btn"), "host sibling hidden from a11y tree")
        XCTAssertFalse(D.states(drawer).contains("modal"), "host-scoped dialog must not set window-wide modal state")

        d.update { s, _ in s.modal = false }
        d.frame(0)
        d.frame(0)
        let closed = d.a11yTree()
        XCTAssertNotNil(D.find(closed, "host-btn"), "host sibling returns to a11y tree after close")
    }

    // `nested_scoped_modals_independent_panes_and_enclosing_window_modal_precedence`
    func testNestedScopedModalsIndependentPanesAndEnclosingWindowModalPrecedence() {
        struct S {
            var paneAOuter = false
            var paneAInner = false
            var paneBModal = false
            var globalModal = false
            var wrapWindowModal = false
            var toolbarClicks = 0
            var winToolbarClicks = 0
        }
        func view(_ s: S) -> El<S> {
            var paneA: El<S> = col().key("pane-a").size(180, 160).child(scopeButton("a-bg"))
            if s.paneAOuter {
                var outer: El<S> = col().key("a-outer").size(160, 110)
                    .role(.dialog).label("Outer drawer")
                    .modal(clickOutside: true) { $0.paneAOuter = false }
                    .modalScope("pane-a")
                    .child(scopeButton("a-outer-btn"))
                if s.paneAInner {
                    outer = outer.child(
                        col().key("a-inner").size(120, 60)
                            .role(.dialog).label("Inner confirm")
                            .modal(clickOutside: true) { $0.paneAInner = false }
                            .modalScope("a-outer")
                            .child(scopeButton("a-inner-btn"))
                    )
                }
                paneA = paneA.child(outer)
            }
            var paneB: El<S> = col().key("pane-b").size(180, 160).child(scopeButton("b-bg"))
            if s.paneBModal {
                paneB = paneB.child(
                    col().key("b-drawer").absolute(x: 10, y: 35).size(150, 90)
                        .role(.dialog).label("Pane B drawer")
                        .modal(clickOutside: true) { $0.paneBModal = false }
                        .modalScope("pane-b")
                        .child(scopeButton("b-modal-btn"))
                )
            }
            var root: El<S> = col().wFull().hFull()
                .child(scopeButton("toolbar").onClick { (st: inout S) in st.toolbarClicks += 1 })
            if s.wrapWindowModal {
                root = root.child(
                    col().key("enclosing-win").size(400, 260)
                        .role(.dialog).label("Enclosing window modal")
                        .modal(clickOutside: true) { $0.wrapWindowModal = false }
                        .child(scopeButton("win-toolbar").onClick { (st: inout S) in st.winToolbarClicks += 1 })
                        .child(paneA)
                )
            } else {
                root = root.child(paneA).child(paneB)
            }
            if s.globalModal {
                root = root.child(
                    col().key("global-modal").absolute(x: 50, y: 50).size(200, 120)
                        .role(.dialog).label("Global modal")
                        .modal(clickOutside: true) { $0.globalModal = false }
                        .child(scopeButton("global-btn"))
                )
            }
            return root
        }
        let d = ModalScopeDriver(Runtime(state: S(), viewport: Vec2(420, 380), pixelScale: 1.0, systemDark: true) {
            (s: S, _: inout Cx<S>) -> El<S> in view(s)
        })
        d.frame()

        // 1. Nested scoped modals inside pane-a: inner isolates outer and a-bg while toolbar & pane-b stay live.
        d.update { _, tx in tx.focus("a-bg", ring: true) }
        d.frame()
        d.update { s, _ in s.paneAOuter = true }
        d.frames(5)
        XCTAssertEqual(d.focusedKey, "a-outer-btn")
        XCTAssertTrue(d.inert("a-bg"))
        XCTAssertFalse(d.inert("toolbar"))

        d.update { s, _ in s.paneAInner = true }
        d.frames(5)
        XCTAssertEqual(d.focusedKey, "a-inner-btn")
        XCTAssertTrue(d.inert("a-bg"))
        XCTAssertTrue(d.inert("a-outer-btn"), "outer drawer button inert behind inner scoped modal")
        XCTAssertFalse(d.inert("a-inner-btn"))
        XCTAssertFalse(d.inert("toolbar"), "toolbar outside pane-a stays live behind nested scoped modals")

        // Closing inner returns focus to outer; closing outer returns focus to a-bg.
        d.press(.escape)
        XCTAssertTrue(!d.rt.state.paneAInner && d.rt.state.paneAOuter)
        XCTAssertEqual(d.focusedKey, "a-outer-btn")
        d.press(.escape)
        XCTAssertFalse(d.rt.state.paneAOuter)
        XCTAssertEqual(d.focusedKey, "a-bg")

        // 2. Two independent panes with simultaneous scoped modals; closing pane A leaves pane B intact.
        d.update { s, _ in s.paneAOuter = true; s.paneBModal = true }
        d.frames(5)
        XCTAssertFalse(d.inert("toolbar"))
        XCTAssertTrue(d.inert("a-bg"))
        XCTAssertTrue(d.inert("b-bg"))
        XCTAssertFalse(d.inert("a-outer-btn"))
        XCTAssertFalse(d.inert("b-modal-btn"))
        d.click("a-outer-btn")
        d.press(.escape)
        XCTAssertTrue(!d.rt.state.paneAOuter && d.rt.state.paneBModal, "Escape in pane A closes only pane A's modal")
        XCTAssertFalse(d.inert("a-bg"))
        XCTAssertTrue(d.inert("b-bg"))

        // 3. Whole-window modal takes precedence over a sibling pane's scoped modal.
        d.update { s, _ in s.globalModal = true }
        d.frames(5)
        XCTAssertTrue(d.inert("toolbar"), "whole-window modal isolates toolbar")
        XCTAssertTrue(d.inert("b-modal-btn"), "whole-window modal isolates sibling scoped modal")
        XCTAssertFalse(d.inert("global-btn"))
        let tree = d.a11yTree()
        let g = ModalScopeDriver<S>.find(tree, "global-modal")
        XCTAssertNotNil(g, "global modal in a11y")
        XCTAssertTrue(ModalScopeDriver<S>.states(g).contains("modal"), "whole-window modal retains modal a11y state")

        // 4. Enclosing whole-window modal containing a host with a scoped drawer.
        d.update { s, _ in
            s.globalModal = false
            s.paneBModal = false
            s.wrapWindowModal = true
            s.paneAOuter = true
        }
        d.frames(5)
        XCTAssertTrue(d.inert("toolbar"), "enclosing whole-window modal blocks outside toolbar")
        XCTAssertFalse(d.inert("win-toolbar"), "sibling inside enclosing window modal outside host stays live")
        XCTAssertTrue(d.inert("a-bg"), "host background inside enclosing window modal is inert")
        XCTAssertFalse(d.inert("a-outer-btn"), "scoped drawer inside enclosing window modal is live")
        d.click("win-toolbar")
        XCTAssertEqual(d.rt.state.winToolbarClicks, 1)
        XCTAssertTrue(d.rt.state.wrapWindowModal && d.rt.state.paneAOuter)
    }

    // `window_wide_modal_fallback_and_portal_anchored_modal_scope`
    func testWindowWideModalFallbackAndPortalAnchoredModalScope() {
        enum Mode { case windowWide, emptyScope, missingScope, portalScoped }
        struct S { var mode: Mode; var open = true; var outsideClicks = 0 }
        func view(_ s: S) -> El<S> {
            var host: El<S> = col().key("host").size(240, 140).child(scopeButton("host-trigger"))
            var root: El<S> = col().wFull().hFull()
                .child(scopeButton("outside-btn").onClick { (st: inout S) in st.outsideClicks += 1 })
            if s.open && s.mode != .portalScoped {
                var m: El<S> = col().key("dlg").size(160, 80).role(.dialog).label("Dialog")
                    .modal(clickOutside: true) { $0.open = false }
                    .child(scopeButton("dlg-btn"))
                switch s.mode {
                case .windowWide: break
                case .emptyScope: m = m.modalScope("")
                case .missingScope: m = m.modalScope("does-not-exist")
                case .portalScoped: break
                }
                host = host.child(m)
            }
            root = root.child(host)
            if s.open && s.mode == .portalScoped {
                root = root.child(
                    col().key("portal-dlg").size(160, 80)
                        .above("host-trigger", gutter: 4)
                        .role(.dialog).label("Portal drawer")
                        .modal(clickOutside: true) { $0.open = false }
                        .modalScope("host")
                        .child(scopeButton("portal-btn"))
                )
            }
            return root
        }
        typealias D = ModalScopeDriver<S>

        // Window-wide, empty scope, and missing host key all isolate the entire window.
        for mode in [Mode.windowWide, .emptyScope, .missingScope] {
            let d = D(Runtime(state: S(mode: mode), viewport: Vec2(400, 300), pixelScale: 1.0, systemDark: true) {
                (s: S, _: inout Cx<S>) -> El<S> in view(s)
            })
            d.frames(5)
            XCTAssertTrue(d.inert("outside-btn"), "outside-btn must be inert for whole-window fallback (\(mode))")
            XCTAssertTrue(d.inert("host-trigger"))
            XCTAssertFalse(d.inert("dlg-btn"))
            let tree = d.a11yTree()
            XCTAssertNil(D.find(tree, "outside-btn"))
            XCTAssertTrue(D.states(D.find(tree, "dlg")).contains("modal"))
        }

        // Portal modal mounted as a root sibling resolves its host through its anchor chain.
        let d = D(Runtime(state: S(mode: .portalScoped), viewport: Vec2(400, 300), pixelScale: 1.0, systemDark: true) {
            (s: S, _: inout Cx<S>) -> El<S> in view(s)
        })
        d.frames(5)
        XCTAssertFalse(d.inert("outside-btn"), "portal scoped modal keeps outside-btn live")
        XCTAssertTrue(d.inert("host-trigger"), "portal scoped modal isolates host trigger")
        XCTAssertFalse(d.inert("portal-btn"), "portal scoped modal content stays live")
        d.click("outside-btn")
        XCTAssertEqual(d.rt.state.outsideClicks, 1)
        XCTAssertTrue(d.rt.state.open, "clicking outside host does not dismiss portal scoped modal")
    }

    // `scoped_modal_wheel_isolates_host_and_keeps_outside_scrolling`
    func testScopedModalWheelIsolatesHostAndKeepsOutsideScrolling() {
        struct S { var open = true; var wheelOutside = false }
        func view(_ s: S) -> El<S> {
            var host: El<S> = col().key("host").absolute(x: 200, y: 0).size(200, 240)
                .child(col().key("host-scroll").size(200, 240).scrollXY().child(el().size(200, 800)))
            if s.open {
                host = host.child(
                    col().key("drawer").absolute(x: 100, y: 20).size(90, 120)
                        .role(.dialog).label("Drawer")
                        .modal(clickOutside: true) { $0.open = false }
                        .modalWheelOutside(s.wheelOutside)
                        .modalScope("host")
                )
            }
            return col().key("root").wFull().hFull()
                .child(col().key("outside-scroll").absolute(x: 0, y: 0).size(180, 240).scrollXY()
                    .child(el().size(180, 800)))
                .child(host)
        }
        let d = ModalScopeDriver(Runtime(state: S(), viewport: Vec2(420, 260), pixelScale: 1.0, systemDark: true) {
            (s: S, _: inout Cx<S>) -> El<S> in view(s)
        })
        d.frame(0)
        func wheel(_ x: Float, _ y: Float, _ dy: Float) {
            d.rt.wheel(WheelEvent(dy: dy, x: x, y: y), at: Vec2(x, y), now: d.t)
            d.frames(60)
        }

        // Wheel outside host scrolls outside-scroll while scoped modal stays open.
        wheel(60, 80, -40)
        XCTAssertTrue(d.rt.state.open, "wheeling outside host must not dismiss scoped modal")
        XCTAssertEqual(d.rt.scrollOffset(forKey: "outside-scroll").y, 40, accuracy: 0.5)

        // Wheel inside host (outside drawer) is blocked while modal_wheel_outside is false.
        wheel(240, 80, -50)
        XCTAssertTrue(d.rt.state.open)
        XCTAssertEqual(d.rt.scrollOffset(forKey: "host-scroll").y, 0, accuracy: 0.001, "inert host scroller must not scroll")

        // With modal_wheel_outside(true), wheel inside host dismisses scoped modal and reposts scroll.
        d.update { s, _ in s.wheelOutside = true }
        d.frame()
        wheel(240, 80, -50)
        XCTAssertFalse(d.rt.state.open, "wheel inside host dismisses modal_wheel_outside scoped modal")
        XCTAssertEqual(d.rt.scrollOffset(forKey: "host-scroll").y, 50, accuracy: 0.5, "reposted wheel scrolls host scroller")
    }

    // `scoped_modal_returning_focus_to_nothing_does_not_leak_to_behind_controls` (c2cf59210)
    func testScopedModalReturningFocusToNothingDoesNotLeakToBehindControls() {
        struct S { var open = false; var field = TextEdit("") }
        func view(_ s: S) -> El<S> {
            var pane: El<S> = col().key("pane").size(220, 200).child(scopeButton("pane-behind"))
            if s.open {
                pane = pane.child(
                    col().key("drawer").absolute(x: 20, y: 20).size(180, 100)
                        .modal(clickOutside: true) { $0.open = false }
                        .modalScope("pane")
                        .child(textInput(key: "drawer-field", \S.field).size(160, 28))
                )
            }
            return col().wFull().hFull().child(scopeButton("outside")).child(pane)
        }
        let d = ModalScopeDriver(Runtime(state: S(), viewport: Vec2(420, 240), pixelScale: 1.0, systemDark: true) {
            (s: S, _: inout Cx<S>) -> El<S> in view(s)
        })
        d.rt.setTabVisitsControls(true)
        d.frame(0)
        d.update { s, tx in s.open = true; tx.focusWhenShown("drawer-field", ring: true) }
        d.frames(30, 1.0 / 60.0)
        XCTAssertEqual(d.focusedKey, "drawer-field")
        _ = d.rt.keyDown(KeyEvent(key: .escape), at: d.t)
        d.frame(1.0 / 60.0)
        XCTAssertFalse(d.rt.state.open)
        for _ in 0..<60 {
            d.update { _, _ in }
            d.frame(1.0 / 60.0)
        }
        XCTAssertFalse(d.rt.hasFocus(), "scoped modal returning focus to nothing must stay unfocused across commits")
    }

    func testScopedModalGatesKeyLayerOnlyInsideHost() {
        struct S {
            var outsideLayer = false
            var drawerLayer = false
            var log: [String] = []
        }
        let rt = Runtime(state: S(), viewport: Vec2(360, 260), pixelScale: 1) { state, _ in
            func layer(_ name: String) -> El<S> {
                col().key(name).size(80, 30).keyLayer { st, event, _ in
                    guard event.key == .arrowDown else { return false }
                    st.log.append(name)
                    return true
                }
            }
            var root: El<S> = col().sizeFull()
            if state.outsideLayer { root = root.child(layer("outside-layer")) }
            var drawer: El<S> = col().key("drawer").size(160, 100)
                .modal(clickOutside: true) { _ in }
                .modalScope("host")
                .child(scopeButton("modal-btn").onKey { st, event, _ in
                    guard event.key == .arrowDown else { return false }
                    st.log.append("modal-btn")
                    return true
                })
            if state.drawerLayer { drawer = drawer.child(layer("modal-layer")) }
            return root.child(col().key("host").size(260, 180).child(layer("host-layer")).child(drawer))
        }
        let driver = ModalScopeDriver(rt)
        driver.frame()
        driver.press(.arrowDown)
        XCTAssertEqual(rt.state.log, ["modal-btn"])
        rt.update { state, _ in state.outsideLayer = true }
        driver.frame()
        driver.press(.arrowDown)
        XCTAssertEqual(rt.state.log.last, "outside-layer")
        rt.update { state, _ in state.drawerLayer = true }
        driver.frame()
        driver.press(.arrowDown)
        XCTAssertEqual(rt.state.log.last, "modal-layer")
    }
}

final class Sync3355RuntimeDragModalFocusReturnTests: XCTestCase {
    // `modal_returning_focus_to_nothing_stays_unfocused_across_later_commits` (c2cf59210)
    func testModalReturningFocusToNothingStaysUnfocusedAcrossLaterCommits() {
        struct Sheet { var open = false; var clicks = 0; var field = TextEdit("") }
        func view(_ s: Sheet) -> El<Sheet> {
            var root: El<Sheet> = col().size(300, 200)
                .child(scopeButton("behind").onClick { (st: inout Sheet) in st.clicks += 1 })
            if s.open {
                root = root.child(
                    col().key("sheet").absolute(x: 80, y: 0).size(180, 100)
                        .modal(clickOutside: true) { $0.open = false }
                        .child(textInput(key: "entry", \Sheet.field).size(160, 28))
                )
            }
            return root
        }
        for viaEscape in [true, false] {
            let d = ModalScopeDriver(Runtime(state: Sheet(), viewport: Vec2(300, 200), pixelScale: 1.0, systemDark: true) {
                (s: Sheet, _: inout Cx<Sheet>) -> El<Sheet> in view(s)
            })
            d.rt.setTabVisitsControls(true)
            d.frame(0)
            d.update { s, tx in s.open = true; tx.focusWhenShown("entry", ring: true) }
            d.frames(30, 1.0 / 60.0)
            XCTAssertEqual(d.focusedKey, "entry")
            if viaEscape {
                _ = d.rt.keyDown(KeyEvent(key: .escape), at: d.t)
            } else {
                d.update { s, _ in s.open = false }
            }
            d.frame(1.0 / 60.0)
            XCTAssertFalse(d.rt.state.open)
            for _ in 0..<60 {
                d.update { _, _ in }
                d.frame(1.0 / 60.0)
            }
            XCTAssertFalse(d.rt.hasFocus(), "closing modal (viaEscape: \(viaEscape)) must not hand focus to a behind control")
            d.press(.space)
            XCTAssertEqual(d.rt.state.clicks, 0, "Space after modal returns focus to nothing must not press behind control")
            d.press(.tab)
            XCTAssertEqual(d.focusedKey, "behind", "Tab still reaches controls after modal closes")
        }
    }

    // `modal_returning_focus_to_gone_opener_stays_unfocused_across_later_commits` (c2cf59210)
    func testModalReturningFocusToGoneOpenerStaysUnfocusedAcrossLaterCommits() {
        enum Gone { case disabled, removed }
        struct Sheet { var open = false; var gone = false; var mode: Gone; var field = TextEdit("") }
        func view(_ s: Sheet) -> El<Sheet> {
            var root: El<Sheet> = col().size(300, 200).child(scopeButton("behind"))
            if !(s.gone && s.mode == .removed) {
                root = root.child(scopeButton("opener").disabled(s.gone && s.mode == .disabled)
                    .onClick { st, tx in st.open = true; tx.focusWhenShown("entry", ring: true) })
            }
            if s.open {
                root = root.child(
                    col().key("sheet").absolute(x: 80, y: 0).size(180, 100)
                        .modal(clickOutside: true) { st in st.gone = true; st.open = false }
                        .child(textInput(key: "entry", \Sheet.field).size(160, 28))
                )
            }
            return root
        }
        for mode in [Gone.disabled, .removed] {
            let d = ModalScopeDriver(Runtime(state: Sheet(mode: mode), viewport: Vec2(300, 200), pixelScale: 1.0, systemDark: true) {
                (s: Sheet, _: inout Cx<Sheet>) -> El<Sheet> in view(s)
            })
            d.rt.setTabVisitsControls(true)
            d.frame(0)
            d.press(.tab)
            d.press(.tab)
            XCTAssertEqual(d.focusedKey, "opener")
            d.press(.space)
            d.frames(30, 1.0 / 60.0)
            XCTAssertEqual(d.focusedKey, "entry")
            _ = d.rt.keyDown(KeyEvent(key: .escape), at: d.t)
            d.frame(1.0 / 60.0)
            XCTAssertFalse(d.rt.state.open)
            for _ in 0..<60 {
                d.update { _, _ in }
                d.frame(1.0 / 60.0)
            }
            XCTAssertFalse(d.rt.hasFocus(), "closing modal with \(mode) opener must not rescue focus onto behind control")
        }
    }
}
