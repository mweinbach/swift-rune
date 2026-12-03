import Foundation
import Testing
@testable import Rune

/// Upstream `da870c76f` `crates/rune/src/tooling/scene_setup_tests.rs`: `sceneHover`,
/// `sceneFocus` and `--script` `focus_key`.
@Suite("Sync3355 runtime tooling headless scene setup", .serialized)
struct Sync3355RuntimeToolingHeadlessSceneSetupTests {
    struct ListState {
        var hoveredRow: Int?
        var focusedRow: Int?
    }

    private static func rgb(_ r: Float, _ g: Float, _ b: Float) -> Color { Color(r: r, g: g, b: b, a: 1) }

    private static func listView(_ s: ListState, _ cx: inout Cx<ListState>) -> El<ListState> {
        let slow = Anim<Float>(curve: .tween(duration: 0.25, easing: .easeOut))
        var rows: [El<ListState>] = []
        for i in 0..<3 {
            var r = row().key("row-\(i)").w(240).h(40).bg(rgb(0.13, 0.13, 0.13))
                .hover(Color.white.alpha(0.25))
                .hoverMotion(slow, slow)
                .hoverGroup()
                .focusable(true)
                .focusRing(2.0, offset: 2.0, rgb(0.23, 0.51, 0.96))
                .onHoverChange { (st: inout ListState, inside: Bool, _: inout Tx) in
                    if inside { st.hoveredRow = i } else if st.hoveredRow == i { st.hoveredRow = nil }
                }
                .onFocusChange { (st: inout ListState, focused: Bool, _: inout Tx) in
                    if focused { st.focusedRow = i } else if st.focusedRow == i { st.focusedRow = nil }
                }
                .child(el().key("toolbar-\(i)").size(24, 24).bg(rgb(0.13, 0.77, 0.37))
                    .groupOpacity(0.0, 1.0).groupMotion(slow, slow))
            if s.hoveredRow == i {
                r = r.child(el().key("badge-\(i)").size(16, 16).bg(rgb(0.96, 0.62, 0.04)).transition(.opacity))
            }
            rows.append(r)
        }
        return col().key("root").wFull().hFull().bg(rgb(0.07, 0.07, 0.07)).children(rows)
    }

    private static var scenes: [String: (inout ListState, inout Tx) -> Void] { [
        "hover-row-1": { _, _ in sceneHover("row-1") },
        "focus-row-2-ring": { _, _ in sceneFocus("row-2", ring: true) },
        "focus-row-2-no-ring": { _, _ in sceneFocus("row-2", ring: false) },
        "hover-and-focus": { _, _ in
            sceneHover("row-0")
            sceneFocus("row-2", ring: true)
        },
        "unknown-keys": { _, _ in
            sceneHover("does-not-exist")
            sceneFocus("also-missing", ring: true)
        },
        "override-order": { _, _ in
            sceneHover("row-0")
            sceneHover("row-2")
            sceneFocus("row-0", ring: false)
            sceneFocus("row-1", ring: true)
        },
    ] }

    private static func listApp() -> App<ListState> {
        var app = App(title: "List", size: Vec2(300, 200), state: ListState(), view: listView)
        app.scenes = scenes
        app.sceneOrder = scenes.keys.sorted()
        return app
    }

    /// `App::into_parts` + `runtime_for_configured`: the scene's setup reaches the runtime.
    private func runtimeForScene(_ scene: String?) -> Runtime<ListState> {
        var tx = Tx()
        let (state, setup) = withSceneSetup { () -> ListState in
            var s = ListState()
            if let scene, let apply = Self.scenes[scene] { apply(&s, &tx) }
            return s
        }
        let rt = Runtime<ListState>(state: state, viewport: Vec2(300, 200), pixelScale: 1.0, systemDark: true,
                                    waker: Waker(), onKey: nil, view: Self.listView)
        rt.mergeSceneSetup(setup)
        return rt
    }

    private func tree(_ rt: Runtime<ListState>) -> [String: Any] {
        rt.enrichedTreeJSON(realTime: 0.0, applyHook: false)
    }

    private func element(_ tree: [String: Any], _ key: String) throws -> [String: Any] {
        let elements = try #require(tree["elements"] as? [[String: Any]])
        return try #require(elements.first { $0["key"] as? String == key }, "missing element \(key)")
    }

    private func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    @Test("scene_setup_buffer_is_scoped_and_restores_on_panic")
    func sceneSetupBufferIsScopedAndRestoresOnThrow() {
        struct SceneFailed: Error {}
        let ((), outer) = withSceneSetup {
            sceneHover("outer-row")
            do {
                _ = try withSceneSetup { () throws -> Void in
                    sceneHover("inner-row")
                    sceneFocus("inner-btn", ring: true)
                    throw SceneFailed()
                }
                Issue.record("expected the inner scene to throw")
            } catch {}
            sceneFocus("outer-btn", ring: false)
        }
        #expect(outer.hover == "outer-row")
        #expect(outer.focus?.key == "outer-btn" && outer.focus?.ring == false)
        let ((), clean) = withSceneSetup {}
        #expect(clean.isEmpty, "outer setup must not leak into subsequent scopes")

        var merged = SceneSetup(hover: "a")
        merged.merge(SceneSetup(focus: ("b", true)))
        #expect(merged == SceneSetup(hover: "a", focus: ("b", true)))
        merged.merge(SceneSetup(hover: "c"))
        #expect(merged.hover == "c" && merged.focus?.key == "b")
    }

    @Test("scene_hover_places_pointer_settles_tracks_and_fires_on_hover_change_on_frame_0")
    func sceneHoverPlacesPointerSettlesTracksAndFiresOnHoverChange() throws {
        let rt = runtimeForScene("hover-row-1")
        rt.frame(at: 0.0)
        #expect(rt.state.hoveredRow == 1, "onHoverChange fired for row-1")
        #expect(!rt.isAnimating, "slow hoverMotion and groupMotion tracks settled on frame 0")
        let t = tree(rt)
        #expect(t["pointer"] != nil, "pointer placed at the shown centre of row-1")
        #expect(try element(t, "row-0")["hover"] == nil, "unhovered row stays at rest")
        #expect(number(try element(t, "row-1")["hover"]) == 1.0, "row-1 hover track settled to 1.0")
        #expect(number(try element(t, "toolbar-0")["opacity"]) == 0.0)
        #expect(number(try element(t, "toolbar-1")["opacity"]) == 1.0, "hoverGroup child toolbar visible on frame 0")
        #expect(number(try element(t, "badge-1")["opacity"]) == 1.0, "onHoverChange-mounted badge landed settled")
    }

    @Test("scene_focus_applies_focus_and_respects_ring_flag")
    func sceneFocusAppliesFocusAndRespectsRingFlag() throws {
        let ring = runtimeForScene("focus-row-2-ring")
        ring.frame(at: 0.0)
        #expect(ring.state.focusedRow == 2)
        let tRing = tree(ring)
        #expect(try element(tRing, "row-2")["focused"] as? Bool == true)
        #expect(try element(tRing, "row-2")["focusVisible"] as? Bool == true)
        #expect(try element(tRing, "row-1")["focused"] as? Bool == false)

        let noRing = runtimeForScene("focus-row-2-no-ring")
        noRing.frame(at: 0.0)
        #expect(noRing.state.focusedRow == 2)
        let tNo = tree(noRing)
        #expect(try element(tNo, "row-2")["focused"] as? Bool == true)
        #expect(try element(tNo, "row-2")["focusVisible"] as? Bool == false)
    }

    @Test("scene_hover_and_scene_focus_compose_and_last_call_wins")
    func sceneHoverAndSceneFocusComposeAndLastCallWins() throws {
        let rt = runtimeForScene("hover-and-focus")
        rt.frame(at: 0.0)
        #expect(rt.state.hoveredRow == 0)
        #expect(rt.state.focusedRow == 2)
        let t = tree(rt)
        #expect(number(try element(t, "row-0")["hover"]) == 1.0)
        #expect(try element(t, "row-0")["focused"] as? Bool == false)
        #expect(try element(t, "row-2")["focused"] as? Bool == true)
        #expect(try element(t, "row-2")["focusVisible"] as? Bool == true)

        let overridden = runtimeForScene("override-order")
        overridden.frame(at: 0.0)
        #expect(overridden.state.hoveredRow == 2)
        #expect(overridden.state.focusedRow == 1)
        let o = tree(overridden)
        #expect(number(try element(o, "row-2")["hover"]) == 1.0)
        #expect(try element(o, "row-1")["focused"] as? Bool == true)
        #expect(try element(o, "row-1")["focusVisible"] as? Bool == true)
    }

    @Test("scene_hover_and_scene_focus_unknown_keys_are_safe_no_ops")
    func sceneHoverAndSceneFocusUnknownKeysAreSafeNoOps() throws {
        let rt = runtimeForScene("unknown-keys")
        rt.frame(at: 0.0)
        #expect(rt.state.hoveredRow == nil)
        #expect(rt.state.focusedRow == nil)
        let t = tree(rt)
        #expect(t["pointer"] == nil)
        for i in 0..<3 {
            let r = try element(t, "row-\(i)")
            #expect(r["hover"] == nil)
            #expect(r["focused"] as? Bool == false)
        }
    }

    @Test("playground_applies_scene_hover_and_scene_focus")
    func playgroundAppliesSceneHoverAndSceneFocus() throws {
        let rt = Self.listApp()
            .playground(PlaygroundHost<ListState>())
            .headlessRuntime(size: Vec2(800, 500), env: Env(systemDark: true, scale: 1.0))
        rt.frame(at: 0.0)
        try rt.openPlayground(at: "hover-and-focus")
        let row0 = try #require(rt.playgroundElement("row-0"), "row-0 on the playground stage")
        let row2 = try #require(rt.playgroundElement("row-2"), "row-2 on the playground stage")
        #expect(abs(row0.hover - 1.0) < 1e-3, "Playground applied sceneHover to row-0: \(row0.hover)")
        #expect(row2.focused && row2.focusVisible, "Playground applied sceneFocus(row-2, ring: true)")
    }

    @Test("script_focus_key_parses_defaults_ring_true_and_focuses_without_tab_counts")
    func scriptFocusKeyParsesDefaultsRingTrueAndFocuses() throws {
        let steps = try HeadlessRunner.parseScript(jsonData: Data("""
        [
            { "t": 0.1, "focus_key": "row-2" },
            { "t": 0.2, "focus_key": "row-1", "ring": false },
            { "t": 0.3, "focus_key": "row-0", "ring": true, "wait_s": 1.5 }
        ]
        """.utf8))
        #expect(steps[0].action == .focusKey(key: "row-2", ring: true))
        #expect(HeadlessRunner.headlessEvents(from: [steps[0]]).first?.event == .focusKey(key: "row-2", ring: true))
        #expect(steps[1].action == .focusKey(key: "row-1", ring: false))
        #expect(HeadlessRunner.headlessEvents(from: [steps[1]]).first?.event == .focusKey(key: "row-1", ring: false))
        if case let .awaitKey(key, waitS) = steps[2].action {
            #expect(key == "row-0" && abs(waitS - 1.5) < 1e-9)
        } else {
            Issue.record("expected awaitKey, got \(steps[2].action)")
        }
        #expect(steps[3].action == .focusKey(key: "row-0", ring: true))
        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.parseScript(jsonData: Data(#"[{"t": 0, "focus_key": ""}]"#.utf8))
        }
        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.parseScript(jsonData: Data(#"[{"t": 0, "focus_key": "a", "ring": "yes"}]"#.utf8))
        }

        // Applied on a headless runtime: ring defaults to true, then ring false, then an unknown key no-op.
        let rt = runtimeForScene(nil)
        rt.frame(at: 0.0)
        rt.scriptFocusKey("row-2", ring: true)
        rt.frame(at: 0.0)
        let t0 = tree(rt)
        #expect(try element(t0, "row-2")["focused"] as? Bool == true)
        #expect(try element(t0, "row-2")["focusVisible"] as? Bool == true)
        rt.scriptFocusKey("row-1", ring: false)
        rt.frame(at: 0.0)
        let t1 = tree(rt)
        #expect(try element(t1, "row-1")["focused"] as? Bool == true)
        #expect(try element(t1, "row-1")["focusVisible"] as? Bool == false)

        let missing = runtimeForScene(nil)
        missing.frame(at: 0.0)
        missing.scriptFocusKey("no-such-row", ring: true)
        missing.frame(at: 0.0)
        let tm = tree(missing)
        for i in 0..<3 {
            #expect(try element(tm, "row-\(i)")["focused"] as? Bool == false)
        }
    }

    @Test("headless_scene_snap_and_script_focus_key_end_to_end")
    func headlessSceneSnapAndScriptFocusKeyEndToEnd() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-scene-hover-focus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. --scene hover-row-1 --snap --tree captures settled hover and the hoverGroup toolbar.
        let hoverTree = dir.appendingPathComponent("hover.json")
        let hoverOut = try HeadlessRunner.run(Self.listApp(), args: ToolingArgs.parse([
            "--force-cpu", "--scene", "hover-row-1", "--scale", "1",
            "--snap", dir.appendingPathComponent("hover.png").path, "--tree", hoverTree.path,
        ]))
        let htree = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: hoverTree)) as? [String: Any])
        #expect(number(try element(htree, "row-1")["hover"]) == 1.0)
        #expect(number(try element(htree, "toolbar-1")["opacity"]) == 1.0)
        #expect(number(try element(htree, "badge-1")["opacity"]) == 1.0)
        // The green toolbar inside row-1 (y = 40..80, x = 0..24) rendered in the snap.
        let i = (52 * hoverOut.finalFrame.width + 12) * 4
        let px = Array(hoverOut.finalFrame.rgba[i..<(i + 4)])
        #expect(Int(px[1]) > Int(px[0]) + 40 && Int(px[1]) > Int(px[2]) + 40, "hovered row-1 toolbar rendered green: \(px)")

        // 2. --scene focus-row-2-ring --tree captures the focused row with its ring.
        let focusTree = dir.appendingPathComponent("focus.json")
        _ = try HeadlessRunner.run(Self.listApp(), args: ToolingArgs.parse([
            "--force-cpu", "--scene", "focus-row-2-ring", "--scale", "1", "--tree", focusTree.path,
        ]))
        let ftree = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: focusTree)) as? [String: Any])
        #expect(try element(ftree, "row-2")["focused"] as? Bool == true)
        #expect(try element(ftree, "row-2")["focusVisible"] as? Bool == true)

        // 3. --script focus_key focuses row-2 at t = 0 without Tab presses.
        let scriptTree = dir.appendingPathComponent("script_focus.json")
        _ = try HeadlessRunner.run(Self.listApp(), args: ToolingArgs.parse([
            "--force-cpu", "--script", #"[{"t": 0.0, "focus_key": "row-2"}]"#, "--at", "0", "--scale", "1",
            "--tree", scriptTree.path,
        ]))
        let stree = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: scriptTree)) as? [String: Any])
        #expect(try element(stree, "row-2")["focused"] as? Bool == true)
        #expect(try element(stree, "row-2")["focusVisible"] as? Bool == true)
    }
}
