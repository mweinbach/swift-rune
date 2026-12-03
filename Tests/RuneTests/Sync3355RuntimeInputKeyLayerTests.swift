import XCTest
@testable import Rune

/// Port of upstream `crates/rune/src/runtime/input/key_layer_tests.rs` (`1e4bd1e79`):
/// `El.keyLayer` / `El.keyLayerUp` keyboard layers for open popups.
final class Sync3355RuntimeInputKeyLayerTests: XCTestCase {
    private var clock: Double = 0

    private func tick() -> Double {
        clock += 0.016
        return clock
    }

    private func frame<S>(_ rt: Runtime<S>) {
        _ = rt.renderFrame(at: tick())
    }

    private func press<S>(_ rt: Runtime<S>, _ key: Key) {
        _ = rt.keyDown(KeyEvent(key: key), at: tick())
        frame(rt)
    }

    private func release<S>(_ rt: Runtime<S>, _ key: Key) -> Bool {
        let took = rt.keyUp(KeyEvent(key: key), at: tick())
        frame(rt)
        return took
    }

    private func focus<S>(_ rt: Runtime<S>, _ key: String) {
        rt.update(at: tick()) { _, tx in tx.focus(key) }
        frame(rt)
    }

    private func scrollY<S>(_ rt: Runtime<S>, _ key: String) -> Float {
        guard let path = rt.element(byKey: key)?.path else { return 0 }
        return rt.scrollOffsets[path]?.y ?? 0
    }

    // MARK: - autocomplete_popup_claims_nav_keys_while_focused_input_keeps_typing

    func testAutocompletePopupClaimsNavKeysWhileFocusedInputKeepsTyping() {
        struct S {
            var edit = TextEdit("")
            var open = true
            var selected = 0
            var picked: Int? = nil
            var submits = 0
            var previews: [Key] = []
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200)) { s, _ in
            var root: El<S> = col()
                .key("root")
                .size(300, 200)
                .onKeyPreview { s, ev, _ in
                    s.previews.append(ev.key)
                    return false
                }
                .child(
                    textInput(key: "query", \S.edit)
                        .size(200, 32)
                        .singleLine()
                        .onSubmit { s, _, _ in s.submits += 1 }
                )
            if s.open {
                root = root.child(
                    col()
                        .key("popup")
                        .absolute(x: 0, y: 36)
                        .size(200, 80)
                        .keyLayer { s, ev, _ in
                            switch ev.key {
                            case .arrowDown:
                                s.selected = min(s.selected + 1, 2)
                                return true
                            case .arrowUp:
                                s.selected = max(s.selected - 1, 0)
                                return true
                            case .enter:
                                s.picked = s.selected
                                s.open = false
                                return true
                            case .escape:
                                s.open = false
                                return true
                            default:
                                return false
                            }
                        }
                )
            }
            return root
        }
        frame(rt)
        focus(rt, "query")

        // key_layer does not make the popup focusable, nor opt into key-up routing.
        let popupIdx = rt.flatNodes.firstIndex { $0.key == "popup" }
        XCTAssertNotNil(popupIdx)
        if let popupIdx { XCTAssertFalse(rt.canFocusIndex(popupIdx), "key_layer must not make an element focusable") }
        XCTAssertFalse(rt.wantsKeyUp, "key_layer alone must not opt into key-up routing")

        // Typing falls through to the focused text field while the popup stays open.
        press(rt, .text("a"))
        press(rt, .text("b"))
        XCTAssertEqual(rt.state.edit.text, "ab")
        XCTAssertEqual(rt.focusedKey, "query")
        XCTAssertEqual(rt.state.previews, [.text("a"), .text("b")])

        // Navigation keys are claimed by the popup before preview and field editing.
        press(rt, .arrowDown)
        press(rt, .arrowDown)
        press(rt, .arrowUp)
        XCTAssertEqual(rt.state.selected, 1)
        XCTAssertEqual(rt.state.edit.text, "ab")
        XCTAssertEqual(rt.focusedKey, "query")
        XCTAssertEqual(rt.state.previews.count, 2, "claimed keys must not reach background onKeyPreview")

        // Escape closes the popup without blurring the focused text field.
        press(rt, .escape)
        XCTAssertFalse(rt.state.open)
        XCTAssertEqual(rt.focusedKey, "query", "Escape claimed by keyLayer must not blur input")

        // Reopen and press Enter: the popup claims Enter without firing the field's onSubmit.
        rt.update(at: tick()) { s, _ in s.open = true }
        frame(rt)
        press(rt, .enter)
        XCTAssertEqual(rt.state.picked, 1)
        XCTAssertEqual(rt.state.submits, 0, "claimed Enter must not submit background text field")
        XCTAssertEqual(rt.focusedKey, "query")
    }

    // MARK: - blocking_menu_layer_blocks_background_button_tab_preview_default_and_scroll

    func testBlockingMenuLayerBlocksBackgroundButtonTabPreviewDefaultAndScroll() {
        struct S {
            var open = true
            var menuKeys: [Key] = []
            var openerPresses = 0
            var defaultPresses = 0
            var previewHits = 0
            var onKeyHits = 0
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 240)) { s, _ in
            var scroller: El<S> = col().key("scroller").size(200, 80).scrollY()
            for i in 0..<10 {
                scroller = scroller.child(text("row \(i)").size(200, 30))
            }
            var root: El<S> = col()
                .key("root")
                .size(300, 240)
                .onKeyPreview { s, _, _ in
                    s.previewHits += 1
                    return false
                }
                .onKey { s, _, _ in
                    s.onKeyHits += 1
                    return false
                }
                .child(
                    el().key("opener")
                        .size(100, 30)
                        .role(.button)
                        .focusable(true)
                        .pressOnReturn()
                        .onClick { s in s.openerPresses += 1 }
                )
                .child(
                    el().key("other")
                        .size(100, 30)
                        .role(.button)
                        .focusable(true)
                        .defaultButton()
                        .onClick { s in s.defaultPresses += 1 }
                )
                .child(scroller)
            if s.open {
                root = root.child(
                    col()
                        .key("menu")
                        .absolute(x: 0, y: 36)
                        .size(160, 100)
                        .keyLayer { s, ev, _ in
                            s.menuKeys.append(ev.key)
                            if ev.key == .escape { s.open = false }
                            return true
                        }
                )
            }
            return root
        }
        frame(rt)
        focus(rt, "opener")

        let keys: [Key] = [.arrowDown, .text(" "), .enter, .tab, .pageDown, .escape]
        for k in keys { press(rt, k) }

        XCTAssertEqual(rt.state.menuKeys, keys)
        XCTAssertFalse(rt.state.open)
        XCTAssertEqual(rt.state.openerPresses, 0, "blocking layer must prevent Space/Return on focused button")
        XCTAssertEqual(rt.state.defaultPresses, 0, "blocking layer must prevent defaultButton activation")
        XCTAssertEqual(rt.state.previewHits, 0, "blocking layer must run before onKeyPreview")
        XCTAssertEqual(rt.state.onKeyHits, 0, "blocking layer must run before onKey")
        XCTAssertEqual(rt.focusedKey, "opener", "blocking layer must block Tab focus movement")
        XCTAssertEqual(scrollY(rt, "scroller"), 0, "blocking layer must block PageDown scroll")
    }

    // MARK: - stacked_popups_last_mounted_wins_and_falls_back_when_closed

    func testStackedPopupsLastMountedWinsAndFallsBackWhenClosed() {
        struct S {
            var secondOpen = true
            var secondClaims = true
            var log: [String] = []
            var edit = TextEdit("")
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200)) { s, _ in
            var root: El<S> = col()
                .size(300, 200)
                .child(textInput(key: "field", \S.edit).size(160, 30).singleLine())
                .child(
                    col()
                        .key("first")
                        .size(120, 40)
                        .keyLayer { s, _, _ in
                            s.log.append("first")
                            return true
                        }
                )
            if s.secondOpen {
                root = root.child(
                    col()
                        .key("second")
                        .size(120, 40)
                        .keyLayer { s, _, _ in
                            s.log.append("second")
                            return s.secondClaims
                        }
                )
            }
            return root
        }
        frame(rt)
        focus(rt, "field")

        // Topmost (last in tree order) layer wins.
        press(rt, .arrowDown)
        XCTAssertEqual(rt.state.log, ["second"])

        // Even when the active layer declines, the underlying layer does NOT run; at most one layer
        // is active, so the key falls through to the focused field.
        rt.update(at: tick()) { s, _ in s.secondClaims = false }
        frame(rt)
        press(rt, .text("z"))
        XCTAssertEqual(rt.state.log, ["second", "second"])
        XCTAssertEqual(rt.state.edit.text, "z")

        // Once the top layer unmounts, the first layer becomes active.
        rt.update(at: tick()) { s, _ in s.secondOpen = false }
        frame(rt)
        press(rt, .arrowDown)
        XCTAssertEqual(rt.state.log, ["second", "second", "first"])
    }

    // MARK: - exiting_inert_and_behind_modal_layers_are_ignored

    func testExitingInertAndBehindModalLayersAreIgnored() {
        struct S {
            var showExiting = true
            var inertLayer = false
            var modalOpen = false
            var modalInnerLayer = false
            var log: [String] = []
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200)) { s, _ in
            var root: El<S> = col().key("root").size(300, 200).child(
                el().key("base")
                    .size(100, 30)
                    .focusable(true)
                    .onKey { s, _, _ in
                        s.log.append("base")
                        return true
                    }
            )
            var bgLayer: El<S> = col()
                .key("bg-layer")
                .size(100, 40)
                .keyLayer { s, _, _ in
                    s.log.append("bg-layer")
                    return true
                }
            if s.inertLayer { bgLayer = bgLayer.inert() }
            root = root.child(bgLayer)
            if s.showExiting {
                root = root.child(
                    col()
                        .key("exiting-layer")
                        .size(100, 40)
                        .transition(.opacity)
                        .keyLayer { s, _, _ in
                            s.log.append("exiting-layer")
                            return true
                        }
                )
            }
            if s.modalOpen {
                var modal: El<S> = col()
                    .key("modal")
                    .absolute(x: 40, y: 40)
                    .size(180, 120)
                    .modal(clickOutside: false) { s in
                        s.log.append("modal-dismiss")
                        s.modalOpen = false
                    }
                    .child(
                        el().key("modal-btn")
                            .size(80, 30)
                            .focusable(true)
                            .onKey { s, ev, _ in
                                if ev.key == .arrowDown {
                                    s.log.append("modal-btn")
                                    return true
                                }
                                return false
                            }
                    )
                if s.modalInnerLayer {
                    modal = modal.child(
                        col()
                            .key("modal-layer")
                            .size(100, 40)
                            .keyLayer { s, ev, _ in
                                s.log.append("modal-layer")
                                if ev.key == .escape { s.modalInnerLayer = false }
                                return true
                            }
                    )
                }
                root = root.child(modal)
            }
            return root
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0) { _, tx in tx.focus("base") }
        _ = rt.renderFrame(at: 0)

        // The mounted exiting-layer is active initially.
        _ = rt.keyDown(KeyEvent(key: .arrowDown), at: 0)
        _ = rt.renderFrame(at: 0)
        XCTAssertEqual(rt.state.log, ["exiting-layer"])

        // Begin its exit: still in the tree mid-fade, it must be ignored so bg-layer wins.
        rt.update(at: 0.016) { s, _ in s.showExiting = false }
        _ = rt.renderFrame(at: 0.016)
        XCTAssertTrue(
            rt.elements().contains { $0.key == "exiting-layer" && $0.exiting },
            "exiting-layer should still be fading out"
        )
        _ = rt.keyDown(KeyEvent(key: .arrowDown), at: 0.032)
        _ = rt.renderFrame(at: 0.032)
        XCTAssertEqual(rt.state.log, ["exiting-layer", "bg-layer"])

        // An inert layer is ignored: the key falls through to the focused base element.
        rt.update(at: 1.0) { s, _ in s.inertLayer = true }
        _ = rt.renderFrame(at: 1.0)
        _ = rt.keyDown(KeyEvent(key: .arrowDown), at: 1.0)
        _ = rt.renderFrame(at: 1.0)
        XCTAssertEqual(rt.state.log, ["exiting-layer", "bg-layer", "base"])

        // Re-enable bg-layer and open a modal: bg-layer is behind it, so modal-btn hears Down.
        // (Focus is moved onto modal-btn explicitly; upstream lands there on open.)
        rt.update(at: 1.1) { s, _ in
            s.inertLayer = false
            s.modalOpen = true
        }
        _ = rt.renderFrame(at: 1.1)
        rt.update(at: 1.2) { _, tx in tx.focus("modal-btn") }
        _ = rt.renderFrame(at: 1.2)
        _ = rt.keyDown(KeyEvent(key: .arrowDown), at: 1.3)
        _ = rt.renderFrame(at: 1.3)
        XCTAssertEqual(rt.state.log.last, "modal-btn", "layer behind a modal must be inactive")

        // A key layer INSIDE the modal is active; its Escape closes the inner popup without
        // dismissing the modal.
        rt.update(at: 1.4) { s, _ in s.modalInnerLayer = true }
        _ = rt.renderFrame(at: 1.4)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 1.5)
        _ = rt.renderFrame(at: 1.5)
        XCTAssertEqual(rt.state.log.last, "modal-layer")
        XCTAssertTrue(rt.state.modalOpen, "inner keyLayer Escape must not dismiss enclosing modal")
        XCTAssertFalse(rt.state.modalInnerLayer)
    }

    // MARK: - focus_inside_layer_runs_inner_routing_with_key_layer_at_boundary

    func testFocusInsideLayerRunsInnerRoutingWithKeyLayerAtBoundary() {
        struct S {
            var edit = TextEdit("")
            var layerDefault = false
            var declineF2 = false
            var log: [String] = []
        }
        let app = App<S>(title: "KeyLayer", size: Vec2(320, 240), state: S()) { s, _ in
            var inner: El<S> = col()
                .key("popup")
                .size(220, 140)
                .keyLayer { s, ev, _ in
                    if ev.key == .f(2) && s.declineF2 {
                        s.log.append("layer-declined-f2")
                        return false
                    }
                    s.log.append("layer")
                    return true
                }
                .onKeyPreview { s, _, _ in
                    s.log.append("inner-preview")
                    return false
                }
                .onKey { s, _, _ in
                    s.log.append("inner-on-key")
                    return false
                }
                .child(textInput(key: "popup-input", \S.edit).size(180, 30).singleLine())
                .child(
                    el().key("popup-btn")
                        .size(100, 30)
                        .role(.button)
                        .focusable(true)
                        .onClick { s in s.log.append("popup-btn-press") }
                )
            if s.layerDefault {
                inner = inner.child(
                    el().key("popup-default")
                        .size(80, 30)
                        .role(.button)
                        .focusable(true)
                        .defaultButton()
                        .onClick { s in s.log.append("popup-default") }
                )
            }
            return col()
                .key("outer")
                .size(320, 240)
                .onKeyPreview { s, _, _ in
                    s.log.append("outer-preview")
                    return false
                }
                .onKey { s, _, _ in
                    s.log.append("outer-on-key")
                    return true
                }
                .onEscape { s, _ in s.log.append("outer-escape") }
                .child(
                    el().key("bg-default")
                        .size(80, 30)
                        .role(.button)
                        .focusable(true)
                        .defaultButton()
                        .onClick { s in s.log.append("bg-default") }
                )
                .child(inner)
        }
        .onKey { s, ev, _ in
            if ev.key == .f(2) {
                s.log.append("app-on-key-f2")
                return true
            }
            return false
        }
        let rt = app.makeRuntime()
        // Upstream's `Env::new(true, …)` turns on full keyboard access, so Tab visits buttons too.
        rt.tabVisitsControls = true
        frame(rt)
        focus(rt, "popup-input")

        // 1. Typing goes to the focused text input inside the layer; inner preview runs, outer does NOT.
        press(rt, .text("x"))
        XCTAssertEqual(rt.state.edit.text, "x")
        XCTAssertEqual(rt.state.log, ["inner-preview"])

        // 2. A key the text field leaves (PageDown) goes to keyLayer at the boundary.
        rt.state.log.removeAll()
        press(rt, .pageDown)
        XCTAssertEqual(rt.state.log, ["inner-preview", "layer"])

        // 3. Enter with no onSubmit and no defaultButton inside the layer does NOT fire bg-default.
        rt.state.log.removeAll()
        press(rt, .enter)
        XCTAssertEqual(rt.state.log, ["inner-preview", "layer"])

        // 4. Escape in the focused text input reaches keyLayer without blurring or outer-escape.
        rt.state.log.removeAll()
        press(rt, .escape)
        XCTAssertEqual(rt.state.log, ["inner-preview", "layer"])
        XCTAssertEqual(rt.focusedKey, "popup-input", "Escape taken by keyLayer must not blur inner input")

        // 5. Tab stays inside the layer (popup-input <-> popup-btn, never bg-default).
        rt.state.log.removeAll()
        press(rt, .tab)
        XCTAssertEqual(rt.focusedKey, "popup-btn")
        press(rt, .tab)
        XCTAssertEqual(rt.focusedKey, "popup-input")

        // 6. Focused button inside the layer: Space presses it; Down bubbles inner-on-key -> layer.
        focus(rt, "popup-btn")
        rt.state.log.removeAll()
        press(rt, .text(" "))
        XCTAssertEqual(rt.state.log, ["inner-preview", "inner-on-key", "popup-btn-press"])

        rt.state.log.removeAll()
        press(rt, .arrowDown)
        XCTAssertEqual(rt.state.log, ["inner-preview", "inner-on-key", "layer"])

        // 7. With its own defaultButton, Enter in the layer activates it; bg-default never runs.
        rt.update(at: tick()) { s, _ in s.layerDefault = true }
        frame(rt)
        rt.state.log.removeAll()
        press(rt, .enter)
        XCTAssertEqual(rt.state.log, ["inner-preview", "inner-on-key", "popup-default"])

        // 8. A key keyLayer declines reaches the window onKey without hitting outer-on-key.
        rt.update(at: tick()) { s, _ in s.declineF2 = true }
        frame(rt)
        rt.state.log.removeAll()
        press(rt, .f(2))
        XCTAssertEqual(rt.state.log, ["inner-preview", "inner-on-key", "layer-declined-f2", "app-on-key-f2"])
    }

    // MARK: - key_layer_up_routes_outside_and_inside_layer_and_sets_wants_key_up

    func testKeyLayerUpRoutesOutsideAndInsideLayerAndSetsWantsKeyUp() {
        struct S {
            var open = true
            var layerClaimsUp = true
            var innerClaimsUp = false
            var log: [String] = []
        }
        let rt = Runtime<S>(state: S(), viewport: Vec2(300, 200)) { s, _ in
            var root: El<S> = col()
                .key("root")
                .size(300, 200)
                .onKeyUp { s, _, _ in
                    s.log.append("root-up")
                    return true
                }
                .child(
                    el().key("bg")
                        .size(100, 30)
                        .focusable(true)
                        .onKeyUp { s, _, _ in
                            s.log.append("bg-up")
                            return true
                        }
                )
            if s.open {
                root = root.child(
                    col()
                        .key("popup")
                        .size(160, 80)
                        .keyLayerUp { s, _, _ in
                            s.log.append("layer-up")
                            return s.layerClaimsUp
                        }
                        .child(
                            el().key("inner")
                                .size(100, 30)
                                .focusable(true)
                                .onKeyUp { s, _, _ in
                                    s.log.append("inner-up")
                                    return s.innerClaimsUp
                                }
                        )
                )
            }
            return root
        }
        frame(rt)
        XCTAssertTrue(rt.wantsKeyUp, "keyLayerUp must opt into key-up routing")

        // Focus outside the layer: keyLayerUp runs FIRST and blocks background onKeyUp.
        focus(rt, "bg")
        XCTAssertTrue(release(rt, .arrowDown))
        XCTAssertEqual(rt.state.log, ["layer-up"])

        // Returning false falls through to the focused background onKeyUp.
        rt.update(at: tick()) { s, _ in
            s.layerClaimsUp = false
            s.log.removeAll()
        }
        frame(rt)
        XCTAssertTrue(release(rt, .text("a")))
        XCTAssertEqual(rt.state.log, ["layer-up", "bg-up"])

        // Focus inside the layer: inner onKeyUp runs first; when it declines, keyLayerUp runs at the
        // boundary and the outer root-up never runs.
        rt.update(at: tick()) { s, tx in
            s.layerClaimsUp = true
            s.innerClaimsUp = false
            s.log.removeAll()
            tx.focus("inner")
        }
        frame(rt)
        XCTAssertTrue(release(rt, .arrowDown))
        XCTAssertEqual(rt.state.log, ["inner-up", "layer-up"])

        // When inner onKeyUp consumes it, keyLayerUp does not run.
        rt.update(at: tick()) { s, _ in
            s.innerClaimsUp = true
            s.log.removeAll()
        }
        frame(rt)
        XCTAssertTrue(release(rt, .arrowDown))
        XCTAssertEqual(rt.state.log, ["inner-up"])

        // When inner and keyLayerUp both decline with focus inside the layer, root-up still does not
        // run and the unconsumed release triggers no commit. (Swift's `keyUp` reports whether the
        // release was consumed, where upstream's `Runtime::key_up` reports that it was queued.)
        rt.update(at: tick()) { s, _ in
            s.innerClaimsUp = false
            s.layerClaimsUp = false
            s.log.removeAll()
        }
        frame(rt)
        let commitsBefore = rt.stats.commits
        XCTAssertFalse(release(rt, .arrowDown))
        XCTAssertEqual(rt.state.log, ["inner-up", "layer-up"])
        XCTAssertEqual(rt.stats.commits, commitsBefore, "unconsumed key-up must not trigger a commit")
    }

    // MARK: - ime_composition_shields_key_layer_and_memo_root_keeps_handlers

    func testImeCompositionShieldsKeyLayerAndMemoRootKeepsHandlers() {
        struct S {
            var edit = TextEdit("")
            var downHits = 0
            var upHits = 0
            var count = 0
        }
        let cache = MemoCache()
        let rt = Runtime<S>(state: S(), viewport: Vec2(260, 160)) { s, _ in
            let popup: El<S> = memo("popup-memo", deps: 0, cache: cache) { col().key("popup-memo").size(140, 60) }
                .keyLayer { s, ev, tx in
                    s.downHits += 1
                    if ev.key == .escape { return true }
                    tx.liveOnly()
                    return false
                }
                .keyLayerUp { s, _, _ in
                    s.upHits += 1
                    return true
                }
            return col()
                .size(260, 160)
                .child(textInput(key: "ime-field", \S.edit).size(180, 30).singleLine())
                .child(popup)
                .child(text("\(s.count)").key("cnt"))
        }
        rt.checkLiveOnly(false)
        frame(rt)
        focus(rt, "ime-field")

        // IME composition shields Enter and Escape from keyLayer.
        _ = rt.ime(.preedit(ImePreedit(text: "ni", cursorUTF8: 0..<2)), at: tick())
        frame(rt)
        press(rt, .enter)
        press(rt, .escape)
        XCTAssertEqual(rt.state.downHits, 0, "IME preedit must keep Enter and Escape from keyLayer")

        _ = rt.ime(.commit("你"), at: tick())
        frame(rt)

        // The memo root keeps both handlers across commits, and a declined liveOnly does not
        // suppress the focused text field's commit.
        let commitsBefore = rt.stats.commits
        press(rt, .text("a"))
        XCTAssertEqual(rt.state.downHits, 1, "keyLayer attached to memo root must run")
        XCTAssertEqual(rt.state.edit.text, "你a")
        XCTAssertEqual(rt.stats.commits, commitsBefore + 1, "declined keyLayer liveOnly must not suppress edit commit")

        XCTAssertTrue(rt.wantsKeyUp, "keyLayerUp attached to memo root must set wantsKeyUp")
        XCTAssertTrue(release(rt, .escape))
        XCTAssertEqual(rt.state.upHits, 1, "keyLayerUp attached to memo root must run")
    }
}
