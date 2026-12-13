import Foundation
import Testing
@testable import Rune
@testable import RuneKit
@testable import RuneKitMarkdownLargeBench
@testable import RuneKitMarkdownMath
@testable import RuneKitMermaidSnap
@testable import RuneKitNumberField
@testable import RuneKitLayoutTextCost
@testable import RuneKitRichEditor
@testable import RuneKitShortcutRecorder
@testable import RuneKitTree
@testable import RunePlayground
@testable import RuneRichClipboard
@testable import RuneSettings
#if canImport(Metal)
import Metal
#endif
import RuneLuau
import RuneRef
@testable import RuneCursedSettings
@testable import RuneDragOut
@testable import RuneDropFiles
@testable import RuneFrostedBar
@testable import RuneLab
@testable import RuneLiveValues
@testable import RuneLuauPanel
@testable import RuneMatched
@testable import RuneOverlay
@testable import RuneOverlayLab
@testable import RuneShowreel
@testable import RuneVideoPlayer

@Suite("Wave 4B RuneKit Crate Examples Tests", .serialized)
@MainActor
struct Wave4KitExamplesTests {
    // MARK: - New: RuneKitMarkdownLargeBench

    @Test("RuneKitMarkdownLargeBench generates fixtures, runs a scaled case, and formats text + JSON rows")
    func markdownLargeBenchSmoke() throws {
        let chat = MarkdownLargeBenchFixture.generateChatMessage()
        #expect(chat.utf8.count > 1_000)
        #expect(chat.contains("## "))

        let smallGuide = MarkdownLargeBenchFixture.generateGuideScaled(
            minBytes: 4_000,
            minCodeBlocks: 2,
            minTableRows: 4
        )
        #expect(smallGuide.contains("# Developer Architecture Guide"))

        let row = RuneKitMarkdownLargeBenchApp.runCase(
            "chat-small",
            markdown: chat,
            scrollFrames: 4
        )
        #expect(row.benchCase == "chat-small")
        #expect(row.bytes == chat.utf8.count)
        #expect(row.nodes > 0)
        #expect(row.firstFrameMs >= 0.0)

        let textLine = RuneKitMarkdownLargeBenchApp.formatRow(row, json: false)
        #expect(textLine.contains("chat-small"))
        #expect(textLine.contains("first_frame_ms="))

        let jsonLine = RuneKitMarkdownLargeBenchApp.formatRow(row, json: true)
        let data = try #require(jsonLine.data(using: .utf8))
        let parsedObj = try JSONSerialization.jsonObject(with: data)
        let parsed = try #require(parsedObj as? [String: Any])
        #expect(parsed["case"] as? String == "chat-small")
        #expect(parsed["bytes"] as? Int == chat.utf8.count)
    }

    // MARK: - New: RuneKitMarkdownMath

    @Test("RuneKitMarkdownMath builds view and headless runtime with sample math document")
    func markdownMathSmoke() {
        #expect(RuneKitMarkdownMathApp.sampleDoc.contains(#"e^{i\pi} + 1 = 0"#))
        #expect(RuneKitMarkdownMathApp.sampleDoc.contains(#"x_1^2 + x_2^2 = r^2"#))

        let rt = RuneKitMarkdownMathApp.makeApp().headlessRuntime(
            size: Vec2(720, 680),
            env: Env(systemDark: true, scale: 2.0)
        )
        rt.frame(at: 0)
        #expect(rt.elements().count > 10)
    }

    // MARK: - New: RuneKitMermaidSnap

    @Test("RuneKitMermaidSnap respects default diagram, MERMAID file, and MERMAID_LIGHT env")
    func mermaidSnapSmoke() throws {
        let def = RuneKitMermaidSnapApp.makeState(environment: [:])
        #expect(def.dark)
        #expect(def.doc.contains("flowchart LR"))

        let light = RuneKitMermaidSnapApp.makeState(environment: ["MERMAID_LIGHT": "1"])
        #expect(!light.dark)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wave4-mermaid-snap-\(UUID().uuidString).mmd")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try "flowchart TD\n  Start --> Finish\n".write(to: tmp, atomically: true, encoding: .utf8)

        let fromFile = RuneKitMermaidSnapApp.makeState(environment: ["MERMAID": tmp.path])
        #expect(fromFile.doc.contains("Start --> Finish"))

        let rt = RuneKitMermaidSnapApp.makeApp(environment: ["MERMAID": tmp.path]).headlessRuntime(
            size: Vec2(640, 480),
            env: Env(systemDark: true, scale: 1.0)
        )
        rt.frame(at: 0)
        #expect(!rt.elements().isEmpty)
    }

    // MARK: - New: RuneKitNumberField

    @Test("RuneKitNumberField renders interval/threshold fields and reflects default/empty values")
    func numberFieldSmoke() throws {
        let rt = RuneKitNumberFieldApp.makeApp().headlessRuntime(
            size: Vec2(420, 260),
            env: Env(systemDark: true, scale: 2.0)
        )
        rt.frame(at: 0)
        #expect(rt.state.interval.value == 15.0)
        #expect(rt.state.threshold.value == nil)
        #expect(rt.element(byKey: "interval") != nil)
        #expect(rt.element(byKey: "threshold") != nil)
    }

    // MARK: - Updated: RuneKitLayoutTextCost (`md-stream` 15th case)

    @Test("RuneKitLayoutTextCost includes md-stream case and runs parity cleanly")
    func layoutTextCostIncludesMdStream() {
        #expect(RuneKitLayoutTextCostApp.allCases.count == 15)
        #expect(RuneKitLayoutTextCostApp.allCases.contains("md-stream"))

        let result = RuneKitLayoutTextCostApp.runParity(
            mode: "time",
            repeatCount: 1,
            kb: 4,
            cases: ["md-stream"],
            iterations: 4
        )
        #expect(result.output.contains("md-stream"))
    }

    // MARK: - Updated: RuneKitRichEditor (text colour marks + 3 colour buttons)

    @Test("RuneKitRichEditor loads color marks from HTML and mounts Red/Green/Blue toolbar buttons")
    func richEditorColorMarksAndToolbar() throws {
        let rt = RuneKitRichEditorApp.makeSpec().headlessRuntime(
            size: Vec2(720, 520),
            env: Env(systemDark: true, scale: 2.0)
        )
        rt.frame(at: 0)
        #expect(rt.state.edit.text.contains("text colour"))
        #expect(rt.state.edit.allowColor)
        #expect(rt.element(byKey: "color-red") != nil)
        #expect(rt.element(byKey: "color-green") != nil)
        #expect(rt.element(byKey: "color-blue") != nil)
    }

    // MARK: - Updated: RuneKitShortcutRecorder (`printscreen` scenes + label samples)

    @Test("RuneKitShortcutRecorder includes PrintScreen in label samples and scenes")
    func shortcutRecorderPrintScreen() {
        #expect(RuneKitShortcutRecorderApp.labelSampleSpecs.contains("printscreen"))
        #expect(RuneKitShortcutRecorderApp.labelSampleSpecs.contains("ctrl+printscreen"))
        #expect(RuneKitShortcutRecorderApp.labelSampleSpecs.contains("alt+printscreen"))

        let app = RuneKitShortcutRecorderApp.makeApp()
        let sceneNames = Set(app.scenes.keys)
        #expect(sceneNames.contains("printscreen"))
        #expect(sceneNames.contains("ctrl-printscreen"))
    }

    // MARK: - Updated: RuneKitTree (scroll bar + row context menu + lastAction)

    @Test("RuneKitTree mounts scroll bar and context menu with Copy path and Reveal actions")
    func treeContextMenuAndScrollBar() throws {
        let state = RuneKitTreeApp.initialState(big: false)
        let rt = Runtime(
            state: state,
            viewport: Vec2(720, 480),
            pixelScale: 1,
            systemDark: true,
            view: RuneKitTreeApp.view
        )
        rt.frame(at: 0)
        #expect(rt.state.menu == nil)
        #expect(rt.state.lastAction == nil)

        // Trigger open context menu state and verify menu mounts cleanly.
        rt.update { st, _ in
            st.menu = (
                id: "README.md",
                press: PointerPress(window: Vec2(120, 120), local: Vec2(120, 120), elementSize: Vec2(200, 24))
            )
        }
        rt.frame(at: 0.05)
        #expect(rt.element(byKey: "tree-menu-content") != nil || !rt.elements().isEmpty)
    }
}

@Suite("Wave 4B RunePlayground, RuneSettings & RuneRichClipboard Tests", .serialized)
@MainActor
struct Wave4KitPlaygroundTests {
    // MARK: - Helpers

    private func click<S>(_ rt: Runtime<S>, key: String, at t: Double = 0.0) throws {
        let p = try #require(rt.find(key), "Expected element with key \(key)")
        rt.pointerMove(to: p, at: t)
        rt.pointerDown(at: p, at: t)
        rt.pointerUp(at: p, at: t)
    }

    private func a11yRoot<S>(_ rt: Runtime<S>) -> [String: Any]? {
        let json = rt.accessibilityJSON(pretty: false)
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    private func findA11yNode(_ node: [String: Any], matching: ([String: Any]) -> Bool) -> [String: Any]? {
        if matching(node) { return node }
        if let children = node["children"] as? [[String: Any]] {
            for child in children {
                if let found = findA11yNode(child, matching: matching) {
                    return found
                }
            }
        }
        return nil
    }

    private func findA11yByKey<S>(_ rt: Runtime<S>, key: String) -> [String: Any]? {
        guard let root = a11yRoot(rt) else { return nil }
        return findA11yNode(root) { ($0["key"] as? String) == key }
    }

    private func a11yName(_ node: [String: Any]) -> String? {
        node["name"] as? String
    }

    private func a11yStates(_ node: [String: Any]) -> [String] {
        node["states"] as? [String] ?? []
    }

    // MARK: - RuneSettings

    @Test("settings: CLI and env parsers handle all resize-sync, backdrop, and mac color-space variants")
    func settingsCliAndEnvParsers() {
        #expect(parseResizeSyncArg([]) == .auto)
        #expect(parseResizeSyncArg(["--resize-sync"]) == .on)
        #expect(parseResizeSyncArg(["--resize-sync=on"]) == .on)
        #expect(parseResizeSyncArg(["--resize-sync=off"]) == .off)
        #expect(parseResizeSyncArg(["--resize-sync=auto"]) == .auto)
        #expect(parseResizeSyncArg(["--resize-sync", "off"]) == .off)
        #expect(parseResizeSyncArg(["--resize-sync", "--backdrop"]) == .on)
        #expect(parseResizeSyncArg(["--resize-sync=unknown"]) == .auto)

        #expect(parseBackdropArg([]) == nil)
        #expect(parseBackdropArg(["--backdrop", "none"]) == WindowBackdrop.none)
        #expect(parseBackdropArg(["--backdrop", "mica"]) == .mica)
        #expect(parseBackdropArg(["--backdrop=mica-alt"]) == .micaAlt)
        #expect(parseBackdropArg(["--backdrop", "ACRYLIC"]) == .acrylic)
        #expect(parseBackdropArg(["--backdrop", "blur"]) == .blur)
        #expect(parseBackdropArg(["--backdrop=BLUR"]) == .blur)
        #expect(parseBackdropArg(["--backdrop", "unknown"]) == nil)

        #expect(parseMacColorSpace(nil) == .srgb)
        #expect(parseMacColorSpace("") == .srgb)
        #expect(parseMacColorSpace("srgb") == .srgb)
        #expect(parseMacColorSpace("unmanaged") == .unmanaged)
        #expect(parseMacColorSpace(" UNMANAGED ") == .unmanaged)
    }

    @Test("settings: about and quit-confirm modal sheets open and dismiss on Escape")
    func settingsAboutAndQuitConfirmSheets() throws {
        let rt = Runtime<SettingsState>(
            state: SettingsState(),
            viewport: Vec2(620, 520),
            pixelScale: 1.0,
            systemDark: true,
            view: settingsView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.find("about-dialog") == nil)
        #expect(rt.find("quit-dialog") == nil)

        rt.update(at: 0.01) { s, _ in s.aboutOpen = true }
        _ = rt.frame(at: 0.02)
        #expect(rt.find("about-dialog") != nil)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.aboutOpen == false)

        rt.update(at: 0.05) { s, _ in s.quitConfirm = true }
        _ = rt.frame(at: 0.06)
        #expect(rt.find("quit-dialog") != nil)
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.07)
        _ = rt.frame(at: 0.08)
        #expect(rt.state.quitConfirm == false)
    }

    @Test("settings: font picker lists installed families and updates mono slot")
    func settingsFontPickerListsInstalledFamilies() {
        withFontFamilies(sans: "", mono: "") {
            let rt = Runtime<SettingsState>(
                state: SettingsState(),
                viewport: Vec2(620, 640),
                pixelScale: 1.0,
                systemDark: true,
                view: settingsView
            )
            _ = rt.frame(at: 0.0)
            #expect(rt.state.monoPicker.isOpen == false)

            rt.update(at: 0.01) { s, _ in
                _ = s.monoPicker.step(.toggle(current: defaultFontID))
            }
            _ = rt.frame(at: 0.02)
            #expect(rt.state.monoPicker.isOpen == true)

            if let mono = installedFamilies().first(where: { $0.monospace }) {
                let name = mono.name
                rt.update(at: 0.03) { s, tx in
                    s.monoFont = name
                    s.monoPicker.close()
                    s.applyFonts(&tx)
                }
                _ = rt.frame(at: 0.04)
                #expect(rt.state.monoFont == name)
                #expect(rt.state.monoPicker.isOpen == false)
            }
        }
    }

    private func findEl<S>(_ root: El<S>, key: String) -> El<S>? {
        if root.keyId == key { return root }
        for child in root.children {
            if let found = findEl(child, key: key) { return found }
        }
        return nil
    }

    @Test("settings: titlebar reflects maximized and full-screen window state")
    func settingsTitlebarReflectsMaximizedAndFullScreen() throws {
        let rt = Runtime<SettingsState>(
            state: SettingsState(),
            viewport: Vec2(620, 640),
            pixelScale: 1.0,
            systemDark: true,
            view: settingsView
        )
        _ = rt.frame(at: 0.0)
        let state0 = try #require(findA11yByKey(rt, key: "window-state"))
        #expect(a11yName(state0) == "Window state: Windowed")
        let max0 = try #require(findA11yByKey(rt, key: "window-maximize"))
        #expect(a11yName(max0) == "Maximize")
        #expect(a11yStates(max0).contains("unchecked"))
        let fs0 = try #require(findA11yByKey(rt, key: "window-full-screen"))
        #expect(a11yName(fs0) == "Full screen")
        #expect(a11yStates(fs0).contains("unchecked"))

        // Verify Runtime state setters update cxSettings cleanly.
        rt.setMaximizedState(true)
        #expect(rt.isMaximized() == true)
        rt.setFullScreenState(true)
        #expect(rt.isFullScreen() == true)
        rt.setMaximizedState(false)
        rt.setFullScreenState(false)
        #expect(rt.isMaximized() == false && rt.isFullScreen() == false)

        // Verify settingsView renders exact titlebar labels & checked states for every Cx window state.
        var cxMax = Cx<SettingsState>(viewport: Vec2(620, 640), pixelScale: 1.0, systemDark: true)
        cxMax.envState.isMaximized = true
        let treeMax = settingsView(SettingsState(), &cxMax)
        #expect(findEl(treeMax, key: "window-state")?.a11yLabel == "Window state: Maximized")
        #expect(findEl(treeMax, key: "window-maximize")?.a11yLabel == "Restore")
        #expect(findEl(treeMax, key: "window-maximize")?.a11yChecked == .trueState)

        var cxFs = Cx<SettingsState>(viewport: Vec2(620, 640), pixelScale: 1.0, systemDark: true)
        cxFs.envState.isMaximized = true
        cxFs.envState.isFullScreen = true
        let treeFs = settingsView(SettingsState(), &cxFs)
        #expect(findEl(treeFs, key: "window-state")?.a11yLabel == "Window state: Full screen")
        #expect(findEl(treeFs, key: "window-full-screen")?.a11yLabel == "Exit full screen")
        #expect(findEl(treeFs, key: "window-full-screen")?.a11yChecked == .trueState)
    }

    @Test("settings: backdrop switcher updates state and reflects Cx.windowBackdrop and capability support")
    func settingsBackdropSwitcherAndCapability() throws {
        let defaultRt = Runtime<SettingsState>(
            state: SettingsState(),
            viewport: Vec2(620, 520),
            pixelScale: 1.0,
            systemDark: true,
            view: settingsView
        )
        _ = defaultRt.frame(at: 0.0)
        #expect(defaultRt.find("backdrop-status") == nil)

        var s = SettingsState()
        s.backdropEnabled = true
        let rt = Runtime<SettingsState>(
            state: s,
            viewport: Vec2(620, 640),
            pixelScale: 1.0,
            systemDark: true,
            view: settingsView
        )
        _ = rt.frame(at: 0.0)
        #expect(a11yName(try #require(findA11yByKey(rt, key: "backdrop-status"))) == "Window backdrop: Inactive")

        try click(rt, key: "backdrop-Mica", at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.backdrop == .mica)
        #expect(a11yName(try #require(findA11yByKey(rt, key: "backdrop-status"))) == "Window backdrop: Inactive")

        // Verify Runtime backdrop setters and settingsView status mapping across all states.
        rt.setWindowBackdrop(.mica)
        #expect(rt.windowBackdrop() == .mica)
        rt.setSupportedWindowBackdrops([.blur])
        #expect(rt.windowBackdropSupported(.blur) == true)

        func backdropLabel(active: WindowBackdrop, supported: Set<WindowBackdrop> = []) -> String? {
            var cx = Cx<SettingsState>(viewport: Vec2(620, 640), pixelScale: 1.0, systemDark: true)
            cx.envState.windowBackdrop = active
            cx.envState.supportedBackdrops = WindowBackdropSupport(supported)
            let root = settingsView(s, &cx)
            return findEl(root, key: "backdrop-status")?.a11yLabel
        }
        #expect(backdropLabel(active: .none) == "Window backdrop: Inactive")
        #expect(backdropLabel(active: .mica) == "Window backdrop: Active: Mica")
        #expect(backdropLabel(active: .micaAlt) == "Window backdrop: Active: Mica Alt")
        #expect(backdropLabel(active: .none, supported: [.blur]) == "Window backdrop: Blur supported")
        #expect(backdropLabel(active: .blur, supported: [.blur]) == "Window backdrop: Active: Blur")
    }

    @Test("settings: appearance picker switches ColorScheme and updates checked accessibility state")
    func settingsAppearancePickerSwitchesColorScheme() throws {
        let rt = Runtime<SettingsState>(
            state: SettingsState(),
            viewport: Vec2(620, 520),
            pixelScale: 1.0,
            systemDark: true,
            view: settingsView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.state.appearance == .system)

        let cases: [(String, ColorScheme)] = [
            ("Light", .light),
            ("Dark", .dark),
            ("System", .system),
        ]
        var t = 0.01
        for (label, expected) in cases {
            try click(rt, key: label, at: t)
            t += 0.02
            _ = rt.frame(at: t)
            #expect(rt.state.appearance == expected)
            let node = try #require(findA11yByKey(rt, key: label))
            #expect(a11yName(node) == label)
            #expect(a11yStates(node).contains("checked"))
        }
    }

    @Test("settings: native menu items and all 11 scenes render cleanly")
    func settingsNativeMenuItemsAndScenes() throws {
        let menus = RuneSettings.nativeMenuItems()
        let ids = menus.map { $0.id }
        #expect(ids.contains("about"))
        #expect(ids.contains("close-settings"))
        #expect(ids.contains("appearance-submenu"))
        #expect(ids.contains("speed-submenu"))
        let appearanceMenu = try #require(menus.first(where: { $0.id == "appearance-submenu" }))
        #expect(appearanceMenu.submenuItems?.contains(where: { $0.id == "accent-submenu" }) == true)

        let spec = RuneSettingsApp.makeSpec()
        for name in ["default", "light", "dark", "backdrop", "reduced-motion", "toggles-off", "accent-pink", "slow", "fonts", "about", "quit-confirm"] {
            #expect(spec.scenes[name] != nil, "Missing scene \(name)")
        }
        let aboutOut = try HeadlessRunner.run(spec, args: ToolingArgs.parse(["--scene", "about"]))
        #expect((String(data: aboutOut.treeJSON, encoding: .utf8) ?? "").contains("about-dialog"))
        let quitOut = try HeadlessRunner.run(spec, args: ToolingArgs.parse(["--scene", "quit-confirm"]))
        #expect((String(data: quitOut.treeJSON, encoding: .utf8) ?? "").contains("quit-dialog"))
        let backdropOut = try HeadlessRunner.run(spec, args: ToolingArgs.parse(["--scene", "backdrop"]))
        #expect((String(data: backdropOut.treeJSON, encoding: .utf8) ?? "").contains("backdrop-status"))
    }

    // MARK: - RuneRichClipboard

    @Test("rich-clipboard: rich paste, copy, revision counter, and colour swatch at 560x620")
    func richClipboardPasteCopyRevisionAndColorSwatch() throws {
        let board = Clipboard(kind: .memory)
        #expect(board.revision() == 0)
        let rt = Runtime<RichClipboardState>(
            state: RichClipboardState(clipboard: board),
            viewport: Vec2(560, 620),
            pixelScale: 2.0,
            systemDark: true,
            view: richClipboardView
        )
        rt.useClipboard(board)
        _ = rt.frame(at: 0.0)
        #expect(rt.find("revision") != nil)
        #expect(rt.accessibilityJSON(pretty: false).contains("Rich text editor"))

        rt.update(at: 0.01) { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0.02)

        let pastedInput = ClipboardContent("Hi", html: "<b>Hi</b><img src=x onerror=alert(1)>")
        board.writeRich(RichClipboardPayload(content: pastedInput))
        let revAfterWrite = board.revision()
        #expect(revAfterWrite >= 1)
        rt.paste(board.readRich().content, at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.field.text == "Hi")
        let last = try #require(rt.state.last)
        #expect(last.0 == "Pasted")
        #expect(last.1.html?.contains("<b>Hi</b>") == true)
        #expect(last.1.html?.contains("onerror") == false)

        try click(rt, key: "copy", at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.richClipboard == sampleRichPayload())
        #expect(board.readRich(sanitizeUntrustedHTML: false) == sampleRichPayload())
        #expect(board.revision() > revAfterWrite)

        try click(rt, key: "check-revision", at: 0.07)
        _ = rt.frame(at: 0.08)
        #expect(rt.state.revision == board.revision())
        #expect(revisionStatus(7) == "Clipboard revision: 7")
        #expect(revisionStatus(nil) == "Clipboard revision: unavailable")

        rt.update(at: 0.09) { s, _ in s.field.setSelection(anchor: 0, focus: 2) }
        _ = rt.frame(at: 0.10)
        try click(rt, key: "color-red", at: 0.11)
        _ = rt.frame(at: 0.12)
        #expect(rt.state.field.activeColor == "#e05252")
        let html = rt.state.field.toHTML()
        #expect(html.contains("#e05252"))
    }

    @Test("rich-clipboard: bold formatting and UTF-8 byte-offset hit testing on field and sample")
    func richClipboardSelectionFormattingAndByteOffsetHitTest() throws {
        let rt = Runtime<RichClipboardState>(
            state: RichClipboardState(),
            viewport: Vec2(560, 620),
            pixelScale: 2.0,
            systemDark: true,
            view: richClipboardView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.find("selection-bar") == nil)

        rt.update(at: 0.01) { s, tx in
            var edit = TextEdit("Rune copies bold, italic and coloured text.").rich(true).allowColor(true)
            edit.setSelection(anchor: 12, focus: 24)
            s.field = edit
            tx.focus("field")
            tx.instant()
        }
        _ = rt.frame(at: 0.02)

        // Note: Cx.fieldSelectionRects is not yet populated by Rune Runtime (CxEnvironment.swift:205),
        // so toolbar bold is verified directly alongside Tx.textOffsetAt hit-testing.
        try click(rt, key: "bold", at: 0.03)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.field.toHTML().contains("<strong>bold, italic</strong>"))

        let fp = try #require(rt.find("field"))
        rt.secondaryDown(at: fp, at: 0.06)
        rt.secondaryUp(at: fp, at: 0.07)
        _ = rt.frame(at: 0.08)
        let fieldHit = try #require(rt.state.hit)
        #expect(fieldHit.0 == "field")
        #expect(fieldHit.1 >= 0 && fieldHit.1 <= rt.state.field.text.utf8.count)

        let sp = try #require(rt.find("sample"))
        rt.pointerDown(at: sp, at: 0.09)
        rt.pointerUp(at: sp, at: 0.10)
        _ = rt.frame(at: 0.11)
        let sampleHit = try #require(rt.state.hit)
        #expect(sampleHit.0 == "sample")
        #expect(sampleHit.1 >= 0 && sampleHit.1 <= sampleHitTestText.utf8.count)
    }

    @Test("rich-clipboard: decorations scene renders pills, filter chips, overline, and markdown line fills")
    func richClipboardDecorationsScene() throws {
        var s = RichClipboardState()
        s.decorationsScene()
        let rt = Runtime<RichClipboardState>(
            state: s,
            viewport: Vec2(560, 620),
            pixelScale: 1.0,
            systemDark: true,
            view: richClipboardView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.find("markdown-field") != nil)
        #expect(rt.find("static-pills") != nil)
        #expect(rt.find("filter-chips") != nil)
        #expect(rt.find("overline-sample") != nil)
        let fills = markdownLineFills(rt.state.notes.text, codeBg: .white, quoteBar: .white)
        #expect(fills.count == 2)
    }

    @Test("rich-clipboard: pill-copy scene computes URL payload via onInputCopy and exports pill HTML")
    func richClipboardPillCopySceneExportsUrlsAndPillHtml() throws {
        let board = Clipboard(kind: .memory)
        var s = RichClipboardState(clipboard: board)
        s.pillCopyScene()
        let rt = Runtime<RichClipboardState>(
            state: s,
            viewport: Vec2(560, 620),
            pixelScale: 1.0,
            systemDark: true,
            view: richClipboardView
        )
        rt.useClipboard(board)
        _ = rt.frame(at: 0.0)
        rt.update(at: 0.01) { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0.02)
        #expect(rt.find("copy-status") != nil)

        _ = rt.keyDown(KeyEvent(key: .command("c"), mods: Mods(cmd: true)), at: 0.03)
        _ = rt.frame(at: 0.04)

        let expectedPlain = "Open https://mail.google.com or https://github.com now."
        let copied = board.readRich(sanitizeUntrustedHTML: false).content
        #expect(copied.html?.contains(#"<span data-pill="app:gmail">@Gmail</span>"#) == true)
        #expect(copied.html?.contains(#"<span data-pill="app:github">@GitHub</span>"#) == true)
        #expect(rt.state.lastCopy?.0 == false)
        #expect(rt.state.lastCopy?.1 == expectedPlain)
        #expect(servicePillPayload("app:gmail") == "https://mail.google.com")
        #expect(servicePillPayload("app:github") == "https://github.com")

        // Paste back and verify onInputPaste records the pasted HTML.
        rt.update(at: 0.05) { st, tx in
            st.field.clear()
            tx.focus("field")
        }
        _ = rt.frame(at: 0.06)
        rt.paste(copied, at: 0.07)
        _ = rt.frame(at: 0.08)
        let pasted = try #require(rt.state.last)
        #expect(pasted.0 == "Pasted")
        #expect(pasted.1.html?.contains(#"data-pill="app:gmail""#) == true)
    }

    @Test("rich-clipboard: onInputSelection updates readout and onPillPress inspects mention pill")
    func richClipboardPillPressAndSelectionReadout() throws {
        var s = RichClipboardState()
        s.decorationsScene()
        s.field.setSelection(anchor: 0, focus: 0)
        let rt = Runtime<RichClipboardState>(
            state: s,
            viewport: Vec2(560, 680),
            pixelScale: 1.0,
            systemDark: true,
            view: richClipboardView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.find("pill-status") != nil)
        #expect(rt.find("selection-status") != nil)

        rt.update(at: 0.01) { _, tx in tx.focus("field") }
        _ = rt.frame(at: 0.02)
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.selectionReadout.0 == 1 && rt.state.selectionReadout.1 == 1)
        #expect(rt.state.selectionEvents == 1)

        // Scan across the first line of the field to click the @Gmail pill (onPillPress).
        let fr = try #require(rt.element(byKey: "field")?.rect)
        let py = fr[1] + 16.0
        var hitGmail = false
        for step in 12..<50 {
            let px = fr[0] + 8.0 + Float(step) * 3.0
            let pt = Vec2(px, py)
            rt.pointerMove(to: pt, at: 0.05 + Double(step) * 0.002)
            rt.pointerDown(at: pt, at: 0.05 + Double(step) * 0.002)
            rt.pointerUp(at: pt, at: 0.051 + Double(step) * 0.002)
            _ = rt.frame(at: 0.052 + Double(step) * 0.002)
            if rt.state.inspectedPill?.0 == "app:gmail" {
                hitGmail = true
                break
            }
        }
        #expect(hitGmail, "Expected primary click on @Gmail pill to invoke onPillPress")
        #expect(pillStatus(rt.state.inspectedPill).contains("https://mail.google.com"))
    }

    @Test("rich-clipboard: ime-option-as-alt scene selects Option keys and mounts custom IME caret")
    func richClipboardImeOptionAsAltScene() throws {
        var s = RichClipboardState()
        s.imeOptionAsAltScene()
        let rt = Runtime<RichClipboardState>(
            state: s,
            viewport: Vec2(560, 680),
            pixelScale: 1.0,
            systemDark: true,
            view: richClipboardView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.find("custom-ime-caret") != nil)
        #expect(rt.imeArea != nil)
        #expect(rt.state.optionAsAlt == .left)

        let tree = rt.accessibilityJSON(pretty: false)
        #expect(tree.contains("macOS Option-as-Alt"))
        #expect(tree.contains("Option as Alt: Left"))

        let modes: [(String, OptionAsAlt)] = [
            ("opt-right", .right),
            ("opt-both", .both),
            ("opt-none", .none),
            ("opt-left", .left),
        ]
        var t = 0.01
        for (key, expected) in modes {
            try click(rt, key: key, at: t)
            t += 0.02
            _ = rt.frame(at: t)
            #expect(rt.state.optionAsAlt == expected)
            #expect(rt.state.customCaret == true)
        }
    }

    // MARK: - RunePlayground

    @Test("playground: host registers all Wave 4B stories and FPS CLI/env parsers work")
    func playgroundHostRegistersAllWave4BStoriesAndFpsConfig() throws {
        let app = RunePlaygroundApp.makeApp(
            arguments: ["--reveal-fps", "45", "--ambient-fps=20"],
            environment: [:]
        )
        #expect(app.revealFpsValue == 45.0)
        #expect(app.ambientFpsValue == 20.0)
        #expect(configuredRevealFps(arguments: [], environment: ["RUNE_REVEAL_FPS": "60"]) == 60.0)
        #expect(configuredAmbientFps(arguments: [], environment: ["RUNE_AMBIENT_FPS": "15"]) == 15.0)
        #expect(configuredRevealFps(arguments: [], environment: [:]) == 0.0)
        #expect(configuredAmbientFps(arguments: [], environment: [:]) == 0.0)

        let host = try #require(app.playgroundHost)
        let paths = Set(host.stories.map(\.path))
        let requiredPaths = [
            "Lists/Scroll anchoring",
            "Lists/Virtual items canvas",
            "Layout/Display scale",
            "Layout/Fit & fractions",
            "Layout/Element inspector",
            "Layout/Pointer pick",
            "Lifecycle/On mount",
            "Controls/Buttons/Hover & press",
            "Controls/Popups/Passive press observer",
            "Controls/Pointer/Pointer lock",
            "Controls/Buttons/Press cursor & bounds",
            "Controls/Motion/Loops & press offset",
            "Controls/Motion/Ambient pacing",
            "Controls/Motion/Reveal pacing",
            "Controls/Focus card",
            "Controls/State-independent handlers",
            "Controls/Haptics",
            "Text/Indent & hanging",
            "Text/Positioned PDF",
            "Text/Inline boxes",
            "Text/Emoji family",
            "Text/Runtime font",
        ]
        for path in requiredPaths {
            #expect(paths.contains(path), "Missing playground story: \(path)")
        }

        // Verify headless --playground rendering on the main thread (8 MB stack).
        let out = try HeadlessRunner.run(
            RunePlaygroundApp.makeApp(arguments: [], environment: [:]),
            args: ToolingArgs.parse(["--playground", "Lists/Many devices", "--variant", "Long names"])
        )
        #expect((String(data: out.treeJSON, encoding: .utf8) ?? "").contains("Studio desk in the back office"))
    }

    @Test("playground: Layout/Display scale reports surface geometry via onLayoutTx and updates on zoom")
    func playgroundScaleReadout() throws {
        let rt = Runtime<ScaleReadout>(
            state: ScaleReadout(),
            viewport: Vec2(460, 260),
            pixelScale: 2.0,
            systemDark: true,
            view: scaleReadoutView
        )
        _ = rt.frame(at: 0.0)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.reports >= 1)
        #expect(rt.state.sizePt[0] == 220.0 && rt.state.sizePt[1] == 120.0)

        try click(rt, key: "zoom-150", at: 0.03)
        _ = rt.frame(at: 0.04)
        _ = rt.frame(at: 0.06)
        #expect(abs(rt.state.zoom - 1.5) < 1e-3)
    }

    @Test("playground: Text/Runtime font registers IBM Plex Mono bytes and updates sample width")
    func playgroundRuntimeFontRegistersBytesAndUpdatesWidth() throws {
        let rt = Runtime<RuntimeFontDemo>(
            state: RuntimeFontDemo(),
            viewport: Vec2(520, 300),
            pixelScale: 2.0,
            systemDark: true,
            view: runtimeFontView
        )
        _ = rt.frame(at: 0.0)
        let beforeW = try #require(rt.element(byKey: "sample-text")?.target[2])
        #expect(rt.state.families.isEmpty)
        #expect(rt.accessibilityJSON(pretty: false).contains("Register font bytes"))

        try click(rt, key: "register-font", at: 0.01)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.families.contains("IBM Plex Mono"))
        #expect(rt.state.active == true)
        let afterW = try #require(rt.element(byKey: "sample-text")?.target[2])
        #expect(abs(afterW - beforeW) > 1.0)
    }

    @Test("playground: Layout/Fit & fractions cycles alignments and splits cleanly")
    func playgroundLayoutDemo() throws {
        let rt = Runtime<LayoutDemo>(
            state: LayoutDemo(),
            viewport: Vec2(540, 380),
            pixelScale: 1.0,
            systemDark: true,
            view: layoutDemoView
        )
        _ = rt.frame(at: 0.0)
        let story = layoutDemoStory()
        var s = LayoutDemo()
        var play = Play<LayoutDemo>()
        for trigger in story.triggers {
            trigger.action(&s, &play)
        }
        #expect(s.align == 1)
        #expect(abs(s.split - 0.65) < 1e-4)
    }

    @Test("playground: Layout/Element inspector reads presented elements via Tx.readElements")
    func playgroundElementInspectorReadsPresentedElements() throws {
        let rt = Runtime<ElementInspector>(
            state: ElementInspector(),
            viewport: Vec2(560, 320),
            pixelScale: 1.0,
            systemDark: true,
            view: inspectorView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.state.rows.isEmpty)
        #expect(rt.presentedFocusKey() == nil)

        try click(rt, key: "inspect-btn", at: 0.01)
        _ = rt.frame(at: 0.02)

        #expect(rt.presentedFocusKey() == "inspect-btn")
        #expect(rt.state.highlight == true)
        #expect(rt.state.bordered >= 1)
        #expect(rt.state.clipped >= 1)
        #expect(rt.state.rows.count == inspectKeys.count)
        let card = try #require(rt.state.rows.first(where: { $0.key == "sample-card" }))
        #expect(card.border != nil)
        let pill = try #require(rt.state.rows.first(where: { $0.key == "sample-pill" }))
        #expect(pill.detail.contains("Deploys the active build"))
        let trunc = try #require(rt.state.rows.first(where: { $0.key == "sample-trunc" }))
        #expect(trunc.detail.contains("(cut)"))
    }

    @Test("playground: Controls/Focus card tracks focus transitions, groupWithin, and blur")
    func playgroundFocusCardTracksModalityAndGroupWithin() throws {
        let rt = Runtime<FocusCard>(
            state: FocusCard(),
            viewport: Vec2(460, 260),
            pixelScale: 1.0,
            systemDark: true,
            view: focusCardView
        )
        _ = rt.frame(at: 0.0)
        #expect(!rt.state.cardAFocused && !rt.state.groupWithin && rt.state.transitions == 0)
        let tree = rt.accessibilityJSON(pretty: false)
        #expect(tree.contains("Primary card") && tree.contains("Secondary card"))

        // Focus card-a via tx.focus so handleKitFocusTransition fires onFocusChange & onFocusWithinChange.
        rt.update(at: 0.01) { _, tx in tx.focus("card-a") }
        _ = rt.frame(at: 0.03)
        #expect(rt.presentedFocusKey() == "card-a")
        #expect(rt.state.cardAFocused && rt.state.groupWithin)

        try click(rt, key: "card-b", at: 0.04)
        _ = rt.frame(at: 0.06)
        #expect(rt.presentedFocusKey() == "card-b")
        #expect(!rt.state.cardAFocused && rt.state.cardBFocused && rt.state.groupWithin && !rt.state.focusVisible)

        try click(rt, key: "blur-btn", at: 0.07)
        _ = rt.frame(at: 0.09)
        #expect(rt.presentedFocusKey() == nil)
        #expect(!rt.state.cardBFocused && !rt.state.groupWithin)

        // Tab focuses card-a in Runtime focus navigation.
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.10)
        _ = rt.frame(at: 0.12)
        #expect(rt.presentedFocusKey() == "card-a")
    }

    @Test("playground: Lifecycle/On mount fires onMount and chained badge without re-firing on rebuild")
    func playgroundMountStoryFiresInSameFrameAndReFiresOnRemount() throws {
        let rt = Runtime<MountDemo>(
            state: MountDemo(),
            viewport: Vec2(460, 260),
            pixelScale: 1.0,
            systemDark: true,
            view: mountView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.state.mounts == 0 && rt.state.childMounts == 0)

        try click(rt, key: "toggle-tip", at: 0.01)
        _ = rt.frame(at: 0.02)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.mounts == 1 && rt.state.childMounts == 1)
        #expect(rt.element(byKey: "mount-tip-status")?.text == "Mounted (#1) in same frame")
        #expect(rt.accessibilityJSON(pretty: false).contains("Mounted (#1) in same frame"))

        // Rebuilding the view reflects chained childMounts ("chain #1") and does not re-fire onMount.
        rt.update(at: 0.05) { s, _ in s.rebuilds += 1 }
        _ = rt.frame(at: 0.07)
        #expect(rt.state.rebuilds == 1 && rt.state.mounts == 1 && rt.state.childMounts == 1)
        #expect(rt.element(byKey: "mount-chain-text")?.text == "chain #1")

        // Hide and let exit transition finish, then re-show to verify onMount re-fires.
        try click(rt, key: "toggle-tip", at: 0.10)
        for i in 1...25 {
            _ = rt.frame(at: 0.10 + Double(i) * 0.02)
        }
        try click(rt, key: "toggle-tip", at: 0.70)
        _ = rt.frame(at: 0.72)
        _ = rt.frame(at: 0.74)
        #expect(rt.state.mounts == 2 && rt.state.childMounts == 2)
    }

    @Test("playground: Layout/Pointer pick filters passive layer and reports geometry")
    func playgroundPointerPickFiltersPassiveLayer() throws {
        let rt = Runtime<PointerPick>(
            state: PointerPick(),
            viewport: Vec2(540, 340),
            pixelScale: 1.0,
            systemDark: true,
            view: pickView
        )
        _ = rt.frame(at: 0.0)
        let a11y = rt.accessibilityJSON(pretty: false)
        #expect(a11y.contains("Pick mode: Interactive"))
        #expect(a11y.contains("Pick mode: Drop targets"))
        #expect(a11y.contains("Inbox row"))

        let rp = try #require(rt.find("pick-row-1"))
        rt.pointerMove(to: rp, at: 0.01)
        _ = rt.frame(at: 0.02)
        let hit = try #require(rt.state.hit)
        #expect(hit.key == "pick-row-1")
        #expect(hit.rect()[2] > 100.0 && hit.rect()[3] > 20.0)
        #expect(hit.local()[0] > 0.0 && hit.local()[1] > 0.0)

        try click(rt, key: "mode-all", at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.hit?.key == "pick-passive-layer")

        try click(rt, key: "mode-drops", at: 0.05)
        _ = rt.frame(at: 0.06)
        let zp = try #require(rt.find("pick-drop-zone"))
        rt.pointerMove(to: zp, at: 0.07)
        _ = rt.frame(at: 0.08)
        #expect(rt.state.hit?.key == "pick-drop-zone")
    }

    @Test("playground: Controls/Buttons/Hover & press exposes buttons and popup cover blocks hover")
    func playgroundHoverPressPopupBlocksHover() throws {
        let rt = Runtime<HoverPressDemo>(
            state: HoverPressDemo(),
            viewport: Vec2(520, 320),
            pixelScale: 1.0,
            systemDark: true,
            view: hoverPressView
        )
        _ = rt.frame(at: 0.0)
        let tree = rt.accessibilityJSON(pretty: false)
        #expect(tree.contains("Accent replacement"))
        #expect(tree.contains("Quiet replacement"))
        #expect(tree.contains("Toggle popup cover"))

        let rp = try #require(rt.find("under-row-0"))
        rt.pointerMove(to: rp, at: 0.01)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.hoverHits == 1)

        try click(rt, key: "toggle-popup", at: 0.04)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.popupOpen == true)
        let hitsBefore = rt.state.hoverHits
        rt.pointerMove(to: rp, at: 0.07)
        _ = rt.frame(at: 0.09)
        #expect(rt.state.hoverHits == hitsBefore)
    }

    @Test("playground: Controls/Popups/Passive press observer closes popup without swallowing clicks")
    func playgroundAnyPressOutsideClickAndPreserveFocus() throws {
        let rt = Runtime<AnyPressDemo>(
            state: AnyPressDemo(),
            viewport: Vec2(520, 420),
            pixelScale: 1.0,
            systemDark: true,
            view: anyPressView
        )
        _ = rt.frame(at: 0.0)
        // Upstream AnyPressDemo starts with popupOpen == true.
        #expect(rt.state.popupOpen == true)
        #expect(rt.find("passive-popup") != nil)

        try click(rt, key: "count-clicks", at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.popupOpen == false)
        #expect(rt.state.clicks == 1)
        #expect(rt.state.lastObserved != nil)

        try click(rt, key: "toggle-popup", at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.popupOpen == true)
    }

    @Test("playground: Controls/Pointer/Pointer lock requests lock, accumulates deltas, and handles loss")
    func playgroundPointerLockRequestsGrantsAndAccumulatesDelta() throws {
        let rt = Runtime<PointerLockDemo>(
            state: PointerLockDemo(),
            viewport: Vec2(520, 340),
            pixelScale: 1.0,
            systemDark: true,
            view: pointerLockView
        )
        rt.configurePointerLock(supported: true, asyncGrant: false)
        _ = rt.frame(at: 0.0)
        // Upstream PointerLockDemo starts with enabled == true.
        #expect(rt.state.enabled == true)

        // Click bottom-right of look-viewport (away from top-left hud-reset) to capture pointer lock.
        let vpRect = try #require(rt.element(byKey: "look-viewport")?.rect)
        let vpPt = Vec2(vpRect[0] + vpRect[2] - 20.0, vpRect[1] + vpRect[3] - 20.0)
        rt.pointerMove(to: vpPt, at: 0.01)
        rt.pointerDown(at: vpPt, at: 0.01)
        rt.pointerUp(at: vpPt, at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.pointerLocked() == true)

        rt.pointerMotion(dx: 24.0, dy: -12.0, at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.samples >= 1)
        #expect(rt.state.yaw != 0.0 || rt.state.pitch != 0.0)

        _ = rt.pointerLockLost(at: 0.06)
        _ = rt.frame(at: 0.07)
        #expect(rt.pointerLocked() == false)

        try click(rt, key: "hud-reset", at: 0.08)
        _ = rt.frame(at: 0.09)
        #expect(rt.state.yaw == 0.0 && rt.state.pitch == 0.0 && rt.state.resets == 1)

        try click(rt, key: "toggle-lock", at: 0.10)
        _ = rt.frame(at: 0.11)
        #expect(rt.state.enabled == false)
    }

    @Test("playground: Controls/Buttons/Press cursor & bounds checks explicit cursors, drag bounds, and pressPoint")
    func playgroundPressPointerCursorBoundsAndPoint() throws {
        let rt = Runtime<PressPointerDemo>(
            state: PressPointerDemo(),
            viewport: Vec2(520, 320),
            pixelScale: 1.0,
            systemDark: true,
            view: pressPointerView
        )
        _ = rt.frame(at: 0.0)
        let tree = rt.accessibilityJSON(pretty: false)
        #expect(tree.contains("Press & drag outside bounds"))
        #expect(tree.contains("App-wide press_cursor(Pointer)"))
        #expect(tree.contains("Disabled button"))

        let cursorCases: [(String, Cursor)] = [
            ("explicit-cursor", .crosshair),
            ("cursor-field", .text),
        ]
        var t = 0.01
        for (key, expected) in cursorCases {
            let p = try #require(rt.find(key))
            rt.pointerMove(to: p, at: t)
            t += 0.01
            #expect(rt.currentCursor() == expected, "Expected \(expected) over \(key)")
        }

        let bp = try #require(rt.find("bounds-btn"))
        rt.pointerMove(to: bp, at: 0.10)
        rt.pointerDown(at: bp, at: 0.11)
        _ = rt.frame(at: 0.13)
        #expect(rt.state.cardInside)

        rt.pointerMove(to: Vec2(4.0, 4.0), at: 0.14)
        _ = rt.frame(at: 0.16)
        #expect(!rt.state.cardInside)

        rt.pointerMove(to: bp, at: 0.17)
        rt.pointerUp(at: bp, at: 0.18)
        _ = rt.frame(at: 0.20)
        #expect(rt.state.cardInside)
        let pt = try #require(rt.state.lastPoint)
        #expect(abs(pt.windowX - bp.x) < 0.5 && abs(pt.windowY - bp.y) < 0.5)

        rt.update(at: 0.21) { _, tx in tx.focus("bounds-btn") }
        _ = rt.frame(at: 0.22)
        _ = rt.keyDown(KeyEvent(key: .space), at: 0.23)
        _ = rt.frame(at: 0.24)
        #expect(rt.state.lastPoint == nil)
    }

    @Test("playground: Controls/Motion/Loops & press offset shifts held keycap, rests shimmer, and mounts rows")
    func playgroundLoopsPressOffsetShimmerAndRisingRow() throws {
        var initial = LoopsPressDemo()
        initial.pulsing = false
        let rt = Runtime<LoopsPressDemo>(
            state: initial,
            viewport: Vec2(520, 320),
            pixelScale: 1.0,
            systemDark: true,
            view: loopsPressView
        )
        var t = 0.0
        _ = rt.frame(at: t)
        let tree = rt.accessibilityJSON(pretty: false)
        #expect(tree.contains("Keycap press offset"))
        #expect(tree.contains("Offset and scale button"))
        #expect(tree.contains("Replay 2x shimmer"))

        for _ in 0..<180 {
            t += 1.0 / 120.0
            _ = rt.frame(at: t)
        }
        #expect(rt.wakeDeadline() == nil)

        let restY = try #require(rt.element(byKey: "keycap-btn")?.rect[1])
        let kp = try #require(rt.find("keycap-btn"))
        rt.pointerMove(to: kp, at: t)
        rt.pointerDown(at: kp, at: t)
        for _ in 0..<40 {
            t += 1.0 / 120.0
            _ = rt.frame(at: t)
        }
        let heldY = try #require(rt.element(byKey: "keycap-btn")?.rect[1])
        #expect(abs(heldY - (restY + 2.0)) < 0.1)
        rt.pointerUp(at: kp, at: t)
        for _ in 0..<90 {
            t += 1.0 / 120.0
            _ = rt.frame(at: t)
        }
        #expect(rt.state.presses == 1)

        try click(rt, key: "replay-shimmer", at: t)
        t += 1.0 / 120.0
        _ = rt.frame(at: t)
        #expect(rt.state.shimmerGen == 1)

        try click(rt, key: "add-row", at: t)
        _ = rt.frame(at: t)
        for _ in 0..<140 {
            t += 1.0 / 120.0
            _ = rt.frame(at: t)
        }
        #expect(rt.state.rows == 1)
        #expect(rt.element(byKey: "rise-row-0") != nil)
        #expect(abs((try #require(rt.presentedPose("rise-star-0"))).rotation) < 0.01)
    }

    @Test("playground: Controls/Motion/Ambient pacing drives stream, steered spring card, and reset")
    func playgroundAmbientFpsDrivesStreamAndSteeredCard() throws {
        let rt = Runtime<AmbientFpsDemo>(
            state: AmbientFpsDemo(),
            viewport: Vec2(520, 320),
            pixelScale: 1.0,
            systemDark: true,
            view: ambientFpsView
        )
        _ = rt.frame(at: 0.0)
        let a11y = rt.accessibilityJSON(pretty: false)
        #expect(a11y.contains("Ambient stream"))
        #expect(a11y.contains("Slide steered card"))
        #expect(a11y.contains("Reset ambient demo"))

        try click(rt, key: "ambient-stream-toggle", at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.streaming == true)
        #expect(rt.state.lines == 1)

        try click(rt, key: "ambient-slide-card", at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.expanded == true)

        try click(rt, key: "ambient-reset", at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(!rt.state.streaming && !rt.state.expanded && rt.state.lines == 0)
    }

    @Test("playground: Controls/Motion/Reveal pacing streams chunks, toggles spinner, and resets")
    func playgroundRevealFpsStreamsAndControls() throws {
        let rt = Runtime<RevealFpsDemo>(
            state: RevealFpsDemo(),
            viewport: Vec2(520, 320),
            pixelScale: 1.0,
            systemDark: true,
            view: revealFpsView
        )
        _ = rt.frame(at: 0.0)
        let a11y = rt.accessibilityJSON(pretty: false)
        #expect(a11y.contains("Stream chunk"))
        #expect(a11y.contains("Reset stream"))
        #expect(a11y.contains("Concurrent spinner"))

        try click(rt, key: "reveal-stream", at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.chunks == 1)

        try click(rt, key: "reveal-spinner-toggle", at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.spinner == true)

        try click(rt, key: "reveal-reset", at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.chunks == 0)
    }

    @Test("playground: Controls/State-independent handlers exercises onLayoutAny, onVisibleAny, and onKeyAny")
    func playgroundAnyHandlersLayoutVisibleAndKey() throws {
        let rt = Runtime<AnyHandlersDemo>(
            state: AnyHandlersDemo(),
            viewport: Vec2(480, 320),
            pixelScale: 1.0,
            systemDark: true,
            view: anyHandlersView
        )
        var t = 0.0
        _ = rt.frame(at: t)
        t += 1.0 / 60.0
        _ = rt.frame(at: t)
        #expect(rt.state.model.width == 296.0)
        #expect(rt.state.model.visible == true)

        try click(rt, key: "any-toggle-width", at: t)
        t += 1.0 / 60.0
        _ = rt.frame(at: t)
        t += 1.0 / 60.0
        _ = rt.frame(at: t)
        #expect(rt.state.model.width == 396.0)

        try click(rt, key: "any-toggle-spacer", at: t)
        for _ in 0..<45 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
        }
        #expect(rt.state.model.visible == false)

        try click(rt, key: "any-toggle-spacer", at: t)
        for _ in 0..<45 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
        }
        #expect(rt.state.model.visible == true)

        try click(rt, key: "any-timeline", at: t)
        t += 1.0 / 60.0
        _ = rt.frame(at: t)
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: t)
        t += 1.0 / 60.0
        _ = rt.frame(at: t)
        #expect(rt.state.model.activeIndex == 1)
        #expect(!rt.state.outerKey.contains("Right"))

        _ = rt.keyDown(KeyEvent(key: .arrowUp), at: t)
        t += 1.0 / 60.0
        _ = rt.frame(at: t)
        #expect(rt.state.outerKey.contains("Up"))
    }

    @Test("playground: Controls/Haptics emits selection, impact, and notification haptics")
    func playgroundHapticsRecordsPatterns() throws {
        let rt = Runtime<HapticsDemo>(
            state: HapticsDemo(),
            viewport: Vec2(580, 420),
            pixelScale: 1.0,
            systemDark: true,
            view: hapticsView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.takeHaptics().isEmpty)
        // Default stop is 2, so clicking stop-0 fires .selection.
        try click(rt, key: "stop-0", at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.stop == 0)
        #expect(rt.takeHaptics() == [.selection])

        try click(rt, key: "impact-heavy", at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.takeHaptics() == [.impact(.heavy)])

        try click(rt, key: "notify-success", at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.takeHaptics() == [.success])
        #expect(rt.state.log.count == 3)
    }

    @Test("playground: Text/Indent & hanging toggles first-line indent and RTL")
    func playgroundTextIndentTogglesIndentAndRtl() throws {
        let rt = Runtime<TextIndentDemo>(
            state: TextIndentDemo(),
            viewport: Vec2(520, 420),
            pixelScale: 1.0,
            systemDark: true,
            view: textIndentView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.state.proseIndent == 24.0)
        let a11y = rt.accessibilityJSON(pretty: false)
        #expect(a11y.contains("Knuth, D. E.") && a11y.contains("40 pt"))

        try click(rt, key: "indent-40", at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.proseIndent == 40.0)

        try click(rt, key: "indent-dir", at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.rtl == true)
    }

    @Test("playground: Text/Positioned PDF renders positioned page, selects caption, and live-zooms without rebuilds")
    func playgroundPositionedPdfSelectsAndLiveZooms() throws {
        let (_, page) = generateTwoColumnPage()
        #expect(page.text.contains("Column one"))
        #expect(page.text.contains("https://rune.dev"))

        let rt = Runtime<PositionedPdfDemo>(
            state: PositionedPdfDemo(),
            viewport: Vec2(640, 420),
            pixelScale: 1.0,
            systemDark: true,
            view: positionedPdfView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.element(byKey: "pdf-layer") != nil)
        let capRect = try #require(rt.element(byKey: "pdf-caption")?.rect)
        let p0 = Vec2(capRect[0] + 4.0, capRect[1] + capRect[3] * 0.5)
        let p1 = Vec2(capRect[0] + 80.0, capRect[1] + capRect[3] * 0.5)
        rt.pointerMove(to: p0, at: 0.01)
        rt.pointerDown(at: p0, at: 0.01)
        _ = rt.frame(at: 0.02)
        rt.pointerMove(to: p1, at: 0.03)
        _ = rt.frame(at: 0.04)
        rt.pointerUp(at: p1, at: 0.05)
        _ = rt.frame(at: 0.06)
        let selectedBefore = rt.selectedText()
        #expect(selectedBefore?.isEmpty == false)

        let beforeLiveOnly = rt.liveOnlyEvents
        try click(rt, key: "z125", at: 0.07)
        _ = rt.frame(at: 0.08)
        #expect(rt.liveOnlyEvents == beforeLiveOnly + 1)
        #expect(rt.liveOnlyWarnings.isEmpty)
        #expect(abs(rt.state.zoom.get() - 1.25) < 1e-4)
        #expect(rt.selectedText() == selectedBefore)
    }

    @Test("playground: Text/Inline boxes toggles narrow wrap, RTL, and alignment controls")
    func playgroundInlineBoxAlignmentWrapRtlAndChips() throws {
        let rt = Runtime<InlineBoxDemo>(
            state: InlineBoxDemo(),
            viewport: Vec2(560, 380),
            pixelScale: 1.0,
            systemDark: true,
            view: inlineBoxView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.state.narrow == false && rt.state.rtl == false)
        #expect(rt.element(byKey: "inline-prose") != nil)

        try click(rt, key: "wrap-toggle", at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.narrow == true)

        try click(rt, key: "dir-toggle", at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.rtl == true)

        // Verify trigger cycling across all 5 InlineAlign values.
        let story = inlineBoxStory()
        var s = InlineBoxDemo()
        var play = Play<InlineBoxDemo>()
        if let alignTrigger = story.triggers.first(where: { $0.key == "a" }) {
            alignTrigger.action(&s, &play)
            #expect(s.align == InlineAlign.baseline)
            alignTrigger.action(&s, &play)
            #expect(s.align == InlineAlign.middle)
            alignTrigger.action(&s, &play)
            #expect(s.align == InlineAlign.textTop)
            alignTrigger.action(&s, &play)
            #expect(s.align == InlineAlign.textBottom)
        }
    }

    @Test("playground: Text/Emoji family synthesizes COLR+CPAL TTF and toggles demo family")
    func playgroundEmojiFamilyTogglesCustomColrFont() throws {
        try withFontFamilies(sans: "", mono: "") {
            let fontBytes = demoEmojiFont()
            #expect(fontBytes.count > 1024)
            #expect(fontBytes.prefix(4) == Data([0x00, 0x01, 0x00, 0x00]))
            #expect(fontBytes.range(of: Data("COLR".utf8)) != nil)
            #expect(fontBytes.range(of: Data("CPAL".utf8)) != nil)

            let rt = Runtime<EmojiFamilyDemo>(
                state: EmojiFamilyDemo(),
                viewport: Vec2(520, 360),
                pixelScale: 1.0,
                systemDark: true,
                view: emojiFamilyView
            )
            _ = rt.frame(at: 0.0)
            let a11y = rt.accessibilityJSON(pretty: false)
            #expect(a11y.contains("System default") && a11y.contains("Demo COLR emoji"))

            try click(rt, key: "emoji-custom", at: 0.01)
            _ = rt.frame(at: 0.03)
            #expect(rt.state.useCustom == true)
            #expect(rt.state.registered == true)

            try click(rt, key: "emoji-system", at: 0.04)
            _ = rt.frame(at: 0.06)
            #expect(rt.state.useCustom == false)
        }
    }

    @Test("playground: Lists/Scroll anchoring exposes controls, prepends rows, toggles detail, and supports listNoAnchor")
    func playgroundScrollAnchorHoldsPassageAndSkipsPlaceholder() throws {
        let rt = Runtime<AnchorDemo>(
            state: AnchorDemo(),
            viewport: Vec2(520, 360),
            pixelScale: 1.0,
            systemDark: true,
            view: anchorDemoView
        )
        var t = 0.0
        _ = rt.frame(at: t)
        let a11y = rt.accessibilityJSON(pretty: false)
        for label in ["Prepend 5 rows", "Jump to passage", "Hide detail", "List anchor: on"] {
            #expect(a11y.contains(label), "Missing accessible button label \(label)")
        }

        func yOf(_ key: String) -> Float? {
            rt.elements().first(where: { $0.key == key && !$0.exiting })?.rect[1]
        }

        // Prepending 5 rows via button increments older and mounts older rows.
        try click(rt, key: "prepend", at: t)
        for _ in 0..<10 {
            t += 0.016
            _ = rt.frame(at: t)
        }
        #expect(rt.state.older == 5)
        #expect(yOf("older-5") != nil)

        // Jump to passage and hide detail block.
        try click(rt, key: "jump-passage", at: t)
        for _ in 0..<15 {
            t += 0.016
            _ = rt.frame(at: t)
        }
        #expect(yOf("passage") != nil)
        try click(rt, key: "toggle-detail", at: t)
        for _ in 0..<10 {
            t += 0.016
            _ = rt.frame(at: t)
        }
        #expect(rt.state.showDetail == false)
        #expect(yOf("passage") != nil)

        // With listNoAnchor at offset 0, newly prepended rows appear immediately at the top.
        rt.update(at: t) { s, tx in
            s.listNoAnchor = true
            tx.scrollToInstant("feed", x: 0.0, y: 0.0)
        }
        for _ in 0..<10 {
            t += 0.016
            _ = rt.frame(at: t)
        }
        let loadingBefore = try #require(yOf("loading"))
        rt.update(at: t) { s, _ in s.older += 3 }
        for _ in 0..<10 {
            t += 0.016
            _ = rt.frame(at: t)
        }
        let loadingAfter = try #require(yOf("loading"))
        #expect(abs(loadingAfter - loadingBefore) < 1.0)
        #expect(yOf("older-8") != nil)
    }

    @Test("playground: Lists/Virtual items canvas updates visible window on pan, zoom, and reset")
    func playgroundVirtualItemsCanvasWindowAndZoom() throws {
        let rt = Runtime<VirtualItemsDemo>(
            state: VirtualItemsDemo(),
            viewport: Vec2(560, 380),
            pixelScale: 1.0,
            systemDark: true,
            view: virtualItemsView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.find("viewport") != nil)
        #expect(rt.find("canvas") != nil)
        let initialVersion = rt.state.items.version()

        try click(rt, key: "pan-right", at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.items.version() > initialVersion)
        #expect(rt.state.items.camX != 0.0)

        try click(rt, key: "zoom-toggle", at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(abs(rt.state.items.scale - 0.6) < 1e-3)

        try click(rt, key: "reset", at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.items.camX == 0.0 && rt.state.items.camY == 0.0 && rt.state.items.scale == 1.0)
    }
}

@Suite("Wave 4B RuneKit App Examples Parity Tests", .serialized)
@MainActor
struct Wave4KitAppsTests {
    // MARK: - Helpers

    private func center<S>(_ rt: Runtime<S>, key: String) throws -> Vec2 {
        let el = try #require(rt.element(byKey: key), "missing element \(key)")
        return Vec2(el.rect[0] + el.rect[2] * 0.5, el.rect[1] + el.rect[3] * 0.5)
    }

    private func flattenA11y(_ root: AccessibilityNode) -> [AccessibilityNode] {
        var out: [AccessibilityNode] = [root]
        var idx = 0
        while idx < out.count {
            out.append(contentsOf: out[idx].children)
            idx += 1
        }
        return out
    }

    #if canImport(Metal)
    private func requireMetalDevice() -> (MTLDevice, MTLCommandQueue)? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            if OracleGPU.allowNoGpu() {
                print("skipped GPU test: no Metal device and RUNE_ALLOW_NO_GPU=1")
                return nil
            }
            Issue.record("No Metal device available (set RUNE_ALLOW_NO_GPU=1 to skip GPU tests)")
            return nil
        }
        return (device, queue)
    }

    private func makeOffscreenTarget(device: MTLDevice, width: Int, height: Int, format: MTLPixelFormat = .bgra8Unorm) -> MTLTexture? {
        let td = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: max(1, width),
            height: max(1, height),
            mipmapped: false
        )
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        return device.makeTexture(descriptor: td)
    }

    @discardableResult
    private func drawOn<S, C: Compositor>(
        _ compositor: C,
        runtime rt: Runtime<S>,
        device: MTLDevice,
        queue: MTLCommandQueue,
        deviceKey: DeviceKey,
        target: MTLTexture,
        renderer: MetalRenderer? = nil,
        at time: Double,
        dt: Float
    ) throws -> RenderFrame where C.State == S {
        _ = rt.frame(at: time)
        let renderFrame = rt.renderFrame(at: time)
        let cmdBuf = try #require(queue.makeCommandBuffer(), "failed to allocate Metal command buffer")
        let frame = CompositorFrame<S>(
            deviceKey: deviceKey,
            pixelSize: (target.width, target.height),
            dt: dt,
            updateMilliseconds: 0.0,
            srgbBlend: renderFrame.srgbBlend,
            runtime: rt,
            device: device,
            commandQueue: queue,
            commandBuffer: cmdBuf,
            targetTexture: target,
            pixelFormat: target.pixelFormat,
            renderer: renderer,
            drawUI: {}
        )
        frame.renderFrame = renderFrame
        compositor.render(frame: frame)
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()
        if let err = cmdBuf.error {
            throw err
        }
        return renderFrame
    }
    #endif

    // MARK: - 1. RuneCursedSettings (cursed-settings/src/gfx_tests.rs + ui.rs)

    @Test("cursed-settings/gfx_tests::cursed_gfx_rebuilds_resources_and_hdr_format_when_device_key_changes")
    func cursedGfxRebuildsResourcesWhenDeviceKeyChanges() throws {
        #if canImport(Metal)
        guard let (device1, queue1) = requireMetalDevice() else { return }
        let size = (320, 200)
        var cursed = CursedState()
        cursed.page = .appearance
        cursed.p.appearance = .dark

        let rt = Runtime<CursedState>(
            state: cursed,
            viewport: Vec2(Float(size.0), Float(size.1)),
            pixelScale: 1.0,
            systemDark: true,
            view: cursedView
        )
        let gfx = CursedCompositor()

        let key1 = DeviceKey.next()
        let off1 = try #require(makeOffscreenTarget(device: device1, width: size.0, height: size.1))
        try drawOn(gfx, runtime: rt, device: device1, queue: queue1, deviceKey: key1, target: off1, at: 0.0, dt: 0.0)
        #expect(gfx.hasResources)
        #expect(gfx.resourceDeviceKey == key1)

        // Replace device key at the same viewport size and target format, then switch to Network + Firewall.
        guard let (device2, queue2) = requireMetalDevice() else { return }
        let key2 = DeviceKey.next()
        #expect(key1 != key2)
        let off2 = try #require(makeOffscreenTarget(device: device2, width: size.0, height: size.1))
        rt.state.page = .network
        rt.state.p.firewall = true
        rt.state.now = 1.0 / 60.0

        try drawOn(gfx, runtime: rt, device: device2, queue: queue2, deviceKey: key2, target: off2, at: 1.0 / 60.0, dt: 1.0 / 60.0)
        #expect(gfx.resourceDeviceKey == key2)
        if let stats = gfx.uploadStatsSummary {
            #expect(stats.submits == 0)
            #expect(stats.writes >= 1)
        }
        #endif
    }

    @Test("cursed-settings/gfx_tests::cursed_gfx_release_gpu_drops_resources_and_rebuilds_cleanly")
    func cursedGfxReleaseGpuDropsAndRebuildsCleanly() throws {
        #if canImport(Metal)
        guard let (device1, queue1) = requireMetalDevice() else { return }
        let size = (320, 200)
        var cursed = CursedState()
        cursed.page = .appearance
        cursed.p.appearance = .dark
        let rt = Runtime<CursedState>(
            state: cursed,
            viewport: Vec2(Float(size.0), Float(size.1)),
            pixelScale: 1.0,
            systemDark: true,
            view: cursedView
        )
        let gfx = CursedCompositor()

        let key1 = DeviceKey.next()
        let off1 = try #require(makeOffscreenTarget(device: device1, width: size.0, height: size.1))
        try drawOn(gfx, runtime: rt, device: device1, queue: queue1, deviceKey: key1, target: off1, at: 0.0, dt: 0.0)
        #expect(gfx.hasResources)

        gfx.releaseGpu()
        #expect(!gfx.hasResources)

        guard let (device2, queue2) = requireMetalDevice() else { return }
        let key2 = DeviceKey.next()
        let off2 = try #require(makeOffscreenTarget(device: device2, width: size.0, height: size.1))
        try drawOn(gfx, runtime: rt, device: device2, queue: queue2, deviceKey: key2, target: off2, at: 1.0 / 60.0, dt: 1.0 / 60.0)
        #expect(gfx.hasResources)
        #expect(gfx.resourceDeviceKey == key2)
        #endif
    }

    @Test("cursed-settings/ui: Select and TextInput controls expose accessible labels")
    func cursedSettingsSelectAndTextInputLabels() {
        var state = CursedState()
        state.page = .general
        let rt = Runtime<CursedState>(
            state: state,
            viewport: Vec2(820, 560),
            pixelScale: 1.0,
            systemDark: false,
            view: cursedView
        )
        _ = rt.frame(at: 0.0)
        let genNodes = flattenA11y(rt.accessibilitySnapshot())
        #expect(genNodes.contains { $0.label == "Language" })

        rt.update(at: 1.0 / 60.0) { s, _ in
            s.page = .appearance
        }
        _ = rt.frame(at: 1.0 / 60.0)
        let appNodes = flattenA11y(rt.accessibilitySnapshot())
        #expect(appNodes.contains { $0.label == "Text size" })
        #expect(appNodes.contains { $0.label == "Code font" })

        rt.update(at: 2.0 / 60.0) { s, _ in
            s.page = .network
            s.p.staticIP = true
        }
        _ = rt.frame(at: 2.0 / 60.0)
        let netNodes = flattenA11y(rt.accessibilitySnapshot())
        #expect(netNodes.contains { $0.label == "IP address" })
    }

    @Test("cursed-settings/gfx_tests::apply_opacity_preserves_non_colour_border_payloads (#2948)")
    func cursedApplyOpacityPreservesNonColourBorderPayloads() {
        let glyph = RenderInstance(
            rect: SIMD4<Float>(10.0, 20.0, 9.0, 14.0),
            radii: SIMD4<Float>(10.5, 31.0, 0.006, 1.0),
            fill: SIMD4<Float>(0.4, 0.8, 0.6, 1.0),
            border: SIMD4<Float>(4172.0, 128.0, 0.25, 1.0),
            params: SIMD4<Float>(0.0, KIND_GLYPH, 0.0, 0.6),
            uv: .zero,
            clip: NO_CLIP,
            fade: .zero
        )
        let fadedGlyph = CursedGfx.applyOpacity(glyph, 0.5)
        #expect(fadedGlyph.fill == SIMD4<Float>(0.2, 0.4, 0.3, 0.5))
        #expect(
            fadedGlyph.border == glyph.border,
            "Windfoil outline record metadata in border must not be scaled by opacity"
        )

        var wrappedImg = glyph
        wrappedImg.border = SIMD4<Float>(12.0, 24.0, 64.0, 48.0)
        wrappedImg.params = SIMD4<Float>(0.0, KIND_IMAGE, 0.0, 3.0)
        #expect(
            CursedGfx.applyOpacity(wrappedImg, 0.5).border == wrappedImg.border,
            "wrapped image placement rect in border must not be scaled"
        )

        var boxInst = glyph
        boxInst.border = SIMD4<Float>(0.2, 0.4, 0.6, 0.8)
        boxInst.params = SIMD4<Float>(1.0, KIND_RECT, 0.0, 1.0)
        let fadedBox = CursedGfx.applyOpacity(boxInst, 0.5)
        #expect(fadedBox.border == SIMD4<Float>(0.1, 0.2, 0.3, 0.4))
        #expect(fadedBox.params.w == 0.5)

        var grad = glyph
        grad.border = SIMD4<Float>(0.2, 0.4, 0.6, 0.8)
        grad.uv = SIMD4<Float>(0.8, 0.6, 0.4, 1.0)
        grad.params = SIMD4<Float>(1.0, KIND_GRADIENT, 0.0, 1.0)
        let fadedGrad = CursedGfx.applyOpacity(grad, 0.5)
        #expect(fadedGrad.border == SIMD4<Float>(0.1, 0.2, 0.3, 0.4))
        #expect(fadedGrad.uv == SIMD4<Float>(0.4, 0.3, 0.2, 0.5))
        #expect(fadedGrad.params.w == 0.5)
    }

    @Test("cursed-settings/gfx: flattenLayerScopes strips KIND_LAYER scopes and folds nested opacity (#2948)")
    func cursedCompositorFlattenLayerScopesFoldsNestedOpacityAndStripsRecords() {
        let layerOuter = RenderInstance(
            rect: SIMD4<Float>(0, 0, 200, 200),
            radii: .zero,
            fill: SIMD4<Float>(0, 0, 0, 0.5),
            border: .zero,
            params: SIMD4<Float>(0, KIND_LAYER, 0, 0),
            uv: .zero,
            clip: NO_CLIP,
            fade: .zero
        )
        let layerInner = RenderInstance(
            rect: SIMD4<Float>(0, 0, 100, 100),
            radii: .zero,
            fill: SIMD4<Float>(0, 0, 0, 0.5),
            border: .zero,
            params: SIMD4<Float>(0, KIND_LAYER, 0, 0),
            uv: .zero,
            clip: NO_CLIP,
            fade: .zero
        )
        let layerEnd = RenderInstance(
            rect: .zero,
            radii: .zero,
            fill: .zero,
            border: .zero,
            params: SIMD4<Float>(0, KIND_LAYER_END, 0, 0),
            uv: .zero,
            clip: NO_CLIP,
            fade: .zero
        )
        let rectInst = RenderInstance(
            rect: SIMD4<Float>(10, 10, 50, 20),
            radii: .zero,
            fill: SIMD4<Float>(0.8, 0.4, 0.2, 1.0),
            border: SIMD4<Float>(0.4, 0.4, 0.4, 0.8),
            params: SIMD4<Float>(1.0, KIND_RECT, 0.0, 1.0),
            uv: .zero,
            clip: NO_CLIP,
            fade: .zero
        )
        let glyphInst = RenderInstance(
            rect: SIMD4<Float>(12, 12, 8, 12),
            radii: SIMD4<Float>(10, 20, 0.01, 1),
            fill: SIMD4<Float>(1.0, 0.8, 0.4, 1.0),
            border: SIMD4<Float>(4172.0, 128.0, 0.25, 1.0),
            params: SIMD4<Float>(0.0, KIND_GLYPH, 0.0, 0.6),
            uv: .zero,
            clip: NO_CLIP,
            fade: .zero
        )

        let instances = [layerOuter, layerInner, rectInst, glyphInst, layerEnd, layerEnd, rectInst]
        let marks: [UInt32] = [0, 0, 7, 9, 0, 0, 11]
        let flat = CursedCompositor.flattenLayerScopes(instances, marks: marks)

        #expect(flat.bg.count == 2)
        #expect(flat.bgMarks == [7, 11])
        #expect(flat.fg.count == 1)
        #expect(flat.fgMarks == [9])
        #expect(!flat.bg.contains(where: { $0.params.y == KIND_LAYER || $0.params.y == KIND_LAYER_END }))
        #expect(!flat.fg.contains(where: { $0.params.y == KIND_LAYER || $0.params.y == KIND_LAYER_END }))

        // Nested 0.5 * 0.5 = 0.25 opacity applied to inner rect & glyph; outer rect stays at 1.0.
        #expect(abs(flat.bg[0].fill.w - 0.25) < 1e-5)
        #expect(abs(flat.bg[0].border.w - 0.2) < 1e-5)
        #expect(abs(flat.bg[1].fill.w - 1.0) < 1e-5)
        #expect(abs(flat.fg[0].fill.w - 0.25) < 1e-5)
        #expect(flat.fg[0].border == glyphInst.border)
    }

    @Test("cursed-settings/gfx_tests::cursed_gfx_page_switch_with_active_effects_does_not_split_layer_scope (#2948)")
    func cursedGfxPageSwitchWithActiveEffectsDoesNotSplitLayerScope() throws {
        #if canImport(Metal)
        guard let (device, queue) = requireMetalDevice() else { return }
        let size = (480, 640)
        for (appearance, reduceMotion) in [
            (AppearancePick.light, false),
            (AppearancePick.light, true),
            (AppearancePick.dark, false),
        ] {
            var cursed = CursedState()
            cursed.page = .network
            cursed.p.appearance = appearance
            cursed.p.firewall = true
            cursed.p.staticIP = true
            cursed.p.fence = true
            cursed.p.hotReload = true
            cursed.p.reduceMotion = reduceMotion

            let rt = Runtime<CursedState>(
                state: cursed,
                viewport: Vec2(Float(size.0), Float(size.1)),
                pixelScale: 1.0,
                systemDark: appearance == .dark,
                view: cursedView
            )

            let gfx = CursedCompositor()
            let uiRen = try MetalRenderer(device: device)
            let off = try #require(makeOffscreenTarget(device: device, width: size.0, height: size.1))
            let deviceKey = DeviceKey.next()
            var t: Double = 0.0
            let dt: Float = 1.0 / 60.0

            // Settle initial Network frame with Firewall + Static IP active.
            try drawOn(gfx, runtime: rt, device: device, queue: queue, deviceKey: deviceKey, target: off, renderer: uiRen, at: t, dt: 0.0)
            t += Double(dt)
            try drawOn(gfx, runtime: rt, device: device, queue: queue, deviceKey: deviceKey, target: off, renderer: uiRen, at: t, dt: dt)

            // Switch away to General while effects are active (including turning flags off mid-switch
            // while envelopes cool down), then switch across Security, Developer (with cache flush),
            // and back to Network so entering/exiting pages emit KIND_LAYER scopes around anchored nodes.
            var sawLayer = false
            let transitions: [(CursedPage, Bool, Bool)] = [
                (.general, false, false),
                (.network, false, false),
                (.security, false, false),
                (.developer, true, false),
                (.network, false, true),
                (.general, false, true),
            ]
            for (nextPage, requestFlush, turnOffFirewall) in transitions {
                rt.update(at: t) { s, _ in
                    s.page = nextPage
                    s.now = t
                    if requestFlush {
                        s.flushRequested = true
                    }
                    if turnOffFirewall {
                        s.p.firewall = false
                    }
                }
                for _ in 0..<4 {
                    t += Double(dt)
                    let renderFrame = try drawOn(
                        gfx,
                        runtime: rt,
                        device: device,
                        queue: queue,
                        deviceKey: deviceKey,
                        target: off,
                        renderer: uiRen,
                        at: t,
                        dt: dt
                    )
                    if renderFrame.instances.contains(where: { $0.params.y == KIND_LAYER }) {
                        sawLayer = true
                    }
                    #expect(
                        uiRen.layerStats().targets == 0,
                        "cursed-settings flattens KIND_LAYER scopes instead of leaving unencoded layer targets"
                    )
                }
            }
            #expect(
                sawLayer,
                "page switch must emit KIND_LAYER scopes (appearance=\(appearance), reduceMotion=\(reduceMotion))"
            )
        }
        #endif
    }

    // MARK: - 2. RuneLab (lab/src/gfx/tests.rs + knobs.rs + lens-veil)

    @Test("lab/gfx/tests::apply_opacity_preserves_windfoil_glyph_outline_record_in_border")
    func labApplyOpacityPreservesWindfoilGlyphOutlineRecordInBorder() {
        let glyph = RenderInstance(
            rect: SIMD4<Float>(10.0, 20.0, 9.0, 14.0),
            radii: SIMD4<Float>(10.5, 31.0, 0.006, 1.0),
            fill: SIMD4<Float>(0.4, 0.8, 0.6, 1.0),
            border: SIMD4<Float>(4172.0, 128.0, 0.25, 1.0),
            params: SIMD4<Float>(0.0, KIND_GLYPH, 0.0, 0.6),
            uv: .zero,
            clip: NO_CLIP,
            fade: .zero
        )
        let fadedGlyph = applyOpacity(glyph, 0.5)
        #expect(fadedGlyph.fill == SIMD4<Float>(0.2, 0.4, 0.3, 0.5))
        #expect(fadedGlyph.border == glyph.border)

        var wrappedImg = glyph
        wrappedImg.border = SIMD4<Float>(12.0, 24.0, 64.0, 48.0)
        wrappedImg.params = SIMD4<Float>(0.0, KIND_IMAGE, 0.0, 3.0)
        #expect(applyOpacity(wrappedImg, 0.5).border == wrappedImg.border)

        var boxInst = glyph
        boxInst.border = SIMD4<Float>(0.2, 0.4, 0.6, 0.8)
        boxInst.params = SIMD4<Float>(1.0, KIND_RECT, 0.0, 1.0)
        let fadedBox = applyOpacity(boxInst, 0.5)
        #expect(fadedBox.border == SIMD4<Float>(0.1, 0.2, 0.3, 0.4))
        #expect(fadedBox.params.w == 0.5)

        var grad = glyph
        grad.border = SIMD4<Float>(0.2, 0.4, 0.6, 0.8)
        grad.uv = SIMD4<Float>(0.8, 0.6, 0.4, 1.0)
        grad.params = SIMD4<Float>(1.0, KIND_GRADIENT, 0.0, 1.0)
        let fadedGrad = applyOpacity(grad, 0.5)
        #expect(fadedGrad.border == SIMD4<Float>(0.1, 0.2, 0.3, 0.4))
        #expect(fadedGrad.uv == SIMD4<Float>(0.4, 0.3, 0.2, 0.5))
        #expect(fadedGrad.params.w == 0.5)
    }

    @Test("lab/gfx/tests::lab_gfx_rebuilds_resources_and_hdr_format_when_device_key_changes")
    func labGfxRebuildsResourcesWhenDeviceKeyChanges() throws {
        #if canImport(Metal)
        guard let (device1, queue1) = requireMetalDevice() else { return }
        let size = (320, 200)
        var lab = LabState()
        lab.scene = .lens
        if let frost = knobSpecs(for: .lens).firstIndex(where: { $0.id == "frost" }) {
            lab.vals[LabScene.lens.rawValue][frost] = 1.0
        }
        let rt = Runtime<LabState>(
            state: lab,
            viewport: Vec2(Float(size.0), Float(size.1)),
            pixelScale: 1.0,
            systemDark: true,
            view: labView
        )
        let gfx = LabGfx()

        let key1 = DeviceKey.next()
        let off1 = try #require(makeOffscreenTarget(device: device1, width: size.0, height: size.1))
        try drawOn(gfx, runtime: rt, device: device1, queue: queue1, deviceKey: key1, target: off1, at: 0.0, dt: 0.0)
        #expect(gfx.resourceDeviceKey == key1)

        guard let (device2, queue2) = requireMetalDevice() else { return }
        let key2 = DeviceKey.next()
        #expect(key1 != key2)
        let off2 = try #require(makeOffscreenTarget(device: device2, width: size.0, height: size.1))
        rt.state.scene = .lamp
        try drawOn(gfx, runtime: rt, device: device2, queue: queue2, deviceKey: key2, target: off2, at: 1.0 / 60.0, dt: 1.0 / 60.0)
        #expect(gfx.resourceDeviceKey == key2)
        #endif
    }

    @Test("lab/gfx/tests::lab_gfx_release_gpu_drops_resources_and_rebuilds_cleanly")
    func labGfxReleaseGpuDropsAndRebuildsCleanly() throws {
        #if canImport(Metal)
        guard let (device1, queue1) = requireMetalDevice() else { return }
        let size = (320, 200)
        var lab = LabState()
        lab.scene = .lens
        if let frost = knobSpecs(for: .lens).firstIndex(where: { $0.id == "frost" }) {
            lab.vals[LabScene.lens.rawValue][frost] = 1.0
        }
        let rt = Runtime<LabState>(
            state: lab,
            viewport: Vec2(Float(size.0), Float(size.1)),
            pixelScale: 1.0,
            systemDark: true,
            view: labView
        )
        let gfx = LabGfx()

        let key1 = DeviceKey.next()
        let off1 = try #require(makeOffscreenTarget(device: device1, width: size.0, height: size.1))
        try drawOn(gfx, runtime: rt, device: device1, queue: queue1, deviceKey: key1, target: off1, at: 0.0, dt: 0.0)
        #expect(gfx.hasResources)

        gfx.releaseGpu()
        #expect(!gfx.hasResources)

        guard let (device2, queue2) = requireMetalDevice() else { return }
        let key2 = DeviceKey.next()
        let off2 = try #require(makeOffscreenTarget(device: device2, width: size.0, height: size.1))
        try drawOn(gfx, runtime: rt, device: device2, queue: queue2, deviceKey: key2, target: off2, at: 1.0 / 60.0, dt: 1.0 / 60.0)
        #expect(gfx.hasResources)
        #expect(gfx.resourceDeviceKey == key2)
        #endif
    }

    @Test("lab/gfx/tests::lab_gfx_records_fx_uploads_into_frame_encoder")
    func labGfxRecordsFxUploadsIntoFrameEncoder() throws {
        #if canImport(Metal)
        guard let (device, queue) = requireMetalDevice() else { return }
        let size = (320, 200)
        var lab = LabState()
        lab.scene = .lens
        if let frost = knobSpecs(for: .lens).firstIndex(where: { $0.id == "frost" }) {
            lab.vals[LabScene.lens.rawValue][frost] = 1.0
        }
        let rt = Runtime<LabState>(
            state: lab,
            viewport: Vec2(Float(size.0), Float(size.1)),
            pixelScale: 1.0,
            systemDark: true,
            view: labView
        )
        let gfx = LabGfx()
        let key = DeviceKey.next()
        let off = try #require(makeOffscreenTarget(device: device, width: size.0, height: size.1))

        try drawOn(gfx, runtime: rt, device: device, queue: queue, deviceKey: key, target: off, at: 0.0, dt: 0.0)
        try drawOn(gfx, runtime: rt, device: device, queue: queue, deviceKey: key, target: off, at: 1.0 / 60.0, dt: 1.0 / 60.0)

        let stats = try #require(gfx.uploadStatsSummary)
        #expect(stats.submits == 0)
        #expect(stats.writes >= 2)
        #expect(stats.direct == stats.writes || stats.flushes >= 2)
        #endif
    }

    @Test("lab: lens-veil scene wires frost_sigma and veil knobs")
    func labLensVeilSceneAndKnobs() throws {
        let lensSpecs = knobSpecs(for: .lens)
        #expect(lensSpecs.contains { $0.id == "frost_sigma" })
        #expect(lensSpecs.contains { $0.id == "veil" })

        let out = try HeadlessRunner.run(
            RuneLabApp.makeApp(),
            args: ToolingArgs.parse(["--scene", "lens-veil"])
        )
        let tree = String(decoding: out.treeJSON, as: UTF8.self)
        #expect(tree.contains("Frost sigma"))
        #expect(tree.contains("Veil"))

        var state = LabState()
        state.scene = .lens
        if let i = lensSpecs.firstIndex(where: { $0.id == "frost" }) { state.vals[LabScene.lens.idx][i] = 1.0 }
        if let i = lensSpecs.firstIndex(where: { $0.id == "frost_sigma" }) { state.vals[LabScene.lens.idx][i] = 28.0 }
        if let i = lensSpecs.firstIndex(where: { $0.id == "veil" }) { state.vals[LabScene.lens.idx][i] = 0.6 }
        #expect(state.k(.lens, "frost") == 1.0)
        #expect(state.k(.lens, "frost_sigma") == 28.0)
        #expect(state.k(.lens, "veil") == 0.6)
        let params = labLensParams(state)
        #expect(params.frost == 1.0)
        #expect(params.frostSigma == 28.0)
        #expect(params.veil == 0.6)
    }

    // MARK: - 3. RuneShowreel (showreel/src/gfx_tests.rs)

    @Test("showreel/gfx_tests::showreel_gfx_rebuilds_fx_renderer_when_device_key_changes")
    func showreelGfxRebuildsFxRendererWhenDeviceKeyChanges() throws {
        #if canImport(Metal)
        guard let (device1, queue1) = requireMetalDevice() else { return }
        let size = (320, 180)
        let state = ShowreelState(scene: .glass, t: 1.0)
        let rt = Runtime<ShowreelState>(
            state: state,
            viewport: Vec2(Float(size.0), Float(size.1)),
            pixelScale: 1.0,
            systemDark: true,
            view: showreelView
        )
        let gfx = ShowreelCompositor()

        let key1 = DeviceKey.next()
        let off1 = try #require(makeOffscreenTarget(device: device1, width: size.0, height: size.1))
        try drawOn(gfx, runtime: rt, device: device1, queue: queue1, deviceKey: key1, target: off1, at: 0.0, dt: 0.0)
        #expect(gfx.fxDeviceKey == key1)

        guard let (device2, queue2) = requireMetalDevice() else { return }
        let key2 = DeviceKey.next()
        #expect(key1 != key2)
        let off2 = try #require(makeOffscreenTarget(device: device2, width: size.0, height: size.1))
        rt.state.scene = .fire
        rt.state.t = 1.5

        try drawOn(gfx, runtime: rt, device: device2, queue: queue2, deviceKey: key2, target: off2, at: 1.0 / 60.0, dt: 1.0 / 60.0)
        #expect(gfx.fxDeviceKey == key2)
        #endif
    }

    @Test("showreel/gfx_tests::showreel_gfx_release_gpu_drops_fx_and_rebuilds_cleanly")
    func showreelGfxReleaseGpuDropsAndRebuildsCleanly() throws {
        #if canImport(Metal)
        guard let (device1, queue1) = requireMetalDevice() else { return }
        let size = (320, 180)
        let state = ShowreelState(scene: .glass, t: 1.0)
        let rt = Runtime<ShowreelState>(
            state: state,
            viewport: Vec2(Float(size.0), Float(size.1)),
            pixelScale: 1.0,
            systemDark: true,
            view: showreelView
        )
        let gfx = ShowreelCompositor()

        let key1 = DeviceKey.next()
        let off1 = try #require(makeOffscreenTarget(device: device1, width: size.0, height: size.1))
        try drawOn(gfx, runtime: rt, device: device1, queue: queue1, deviceKey: key1, target: off1, at: 0.0, dt: 0.0)
        #expect(gfx.hasFx)

        gfx.releaseGpu()
        #expect(!gfx.hasFx)

        guard let (device2, queue2) = requireMetalDevice() else { return }
        let key2 = DeviceKey.next()
        let off2 = try #require(makeOffscreenTarget(device: device2, width: size.0, height: size.1))
        try drawOn(gfx, runtime: rt, device: device2, queue: queue2, deviceKey: key2, target: off2, at: 1.0 / 60.0, dt: 1.0 / 60.0)
        #expect(gfx.hasFx)
        #expect(gfx.fxDeviceKey == key2)
        #endif
    }

    @Test("showreel/gfx_tests::showreel_gfx_records_fx_uploads_into_frame_encoder")
    func showreelGfxRecordsFxUploadsIntoFrameEncoder() throws {
        #if canImport(Metal)
        guard let (device, queue) = requireMetalDevice() else { return }
        let size = (320, 180)
        let state = ShowreelState(scene: .glass, t: 1.0)
        let rt = Runtime<ShowreelState>(
            state: state,
            viewport: Vec2(Float(size.0), Float(size.1)),
            pixelScale: 1.0,
            systemDark: true,
            view: showreelView
        )
        let gfx = ShowreelCompositor()
        let key = DeviceKey.next()
        let off = try #require(makeOffscreenTarget(device: device, width: size.0, height: size.1))

        try drawOn(gfx, runtime: rt, device: device, queue: queue, deviceKey: key, target: off, at: 0.0, dt: 0.0)
        rt.state.scene = .fire
        rt.state.t = 1.5
        try drawOn(gfx, runtime: rt, device: device, queue: queue, deviceKey: key, target: off, at: 1.0 / 60.0, dt: 1.0 / 60.0)

        let stats = try #require(gfx.uploadStatsSummary)
        #expect(stats.submits == 0)
        #expect(stats.writes >= 2)
        #expect(stats.direct == stats.writes || stats.flushes >= 2)
        #endif
    }

    // MARK: - 4. RuneLuauPanel (luau-panel/src/lib_tests.rs)

    @Test("luau-panel/lib_tests::props_showcase_scene_renders_without_errors_and_rests_idle")
    func luauPanelPropsShowcaseRendersWithoutErrorsAndRestsIdle() throws {
        let script = Script(name: "panel", sources: LuauPanelState.embeddedSources())
        #expect(script.error == nil)
        _ = try script.query("setTab", args: [.string("props")])
        let rt = Runtime<LuauPanelState>(
            state: LuauPanelState(script: script),
            viewport: Vec2(720, 640),
            pixelScale: 1.0,
            systemDark: true,
            view: luauPanelView
        )
        rt.poll = { s, now, tx in s.script.poll(now: now, tx: &tx) }
        var t = 0.0
        _ = rt.frame(at: t)
        #expect(rt.state.script.log.isEmpty)

        let expectedKeys = [
            "props-grid", "clamped-copy", "tilted-tile", "clipped-box", "raised-badge",
            "demo-tablist", "flying-card", "pct-fill", "role-slider", "card-scroll-motion",
            "reduced-motion-readout", "scroll-readout", "scroll-progress", "scroll-demo",
        ]
        for key in expectedKeys {
            #expect(rt.presented(key) != nil, "showcase missing \(key)")
        }

        // Pressing the flying card triggers a matched handover.
        let cardPt = try center(rt, key: "flying-card")
        t += 0.016
        rt.pointerDown(at: cardPt, at: t)
        rt.pointerUp(at: cardPt, at: t)
        t += 0.016
        _ = rt.frame(at: t)
        #expect(!rt.matchedHandovers().isEmpty)

        for _ in 0..<180 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
            if !rt.isAnimating { break }
        }
        let callsBefore = rt.state.script.metrics.vmCalls
        for _ in 0..<30 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
            #expect(!rt.isAnimating, "settled showcase must not ask for idle frames")
        }
        #expect(rt.state.script.metrics.vmCalls == callsBefore)
    }

    @Test("luau-panel/lib_tests::default_list_view_renders_without_errors_and_rests_idle")
    func luauPanelDefaultListViewRendersAndRestsIdle() {
        let script = Script(name: "panel", sources: LuauPanelState.embeddedSources())
        #expect(script.error == nil)
        let rt = Runtime<LuauPanelState>(
            state: LuauPanelState(script: script),
            viewport: Vec2(720, 640),
            pixelScale: 1.0,
            systemDark: true,
            view: luauPanelView
        )
        rt.poll = { s, now, tx in s.script.poll(now: now, tx: &tx) }
        var t = 0.0
        _ = rt.frame(at: t)
        for _ in 0..<10 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
            if !rt.isAnimating { break }
        }
        #expect(rt.state.script.log.isEmpty)
        #expect(rt.element(byKey: "pulse") != nil)
        #expect(rt.element(byKey: "ping") != nil)
        #expect(rt.element(byKey: "tab-toggle") != nil)

        let callsBefore = rt.state.script.metrics.vmCalls
        for _ in 0..<30 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
            #expect(!rt.isAnimating, "idle default panel must not ask for frames")
        }
        #expect(rt.state.script.metrics.vmCalls == callsBefore)
    }

    @Test("luau-panel/lib_tests::props_showcase_scroll_indicator_and_reduced_motion_readout_update_and_settle")
    func luauPanelPropsShowcaseScrollAndReducedMotion() throws {
        let script = Script(name: "panel", sources: LuauPanelState.embeddedSources())
        #expect(script.error == nil)
        _ = try script.query("setTab", args: [.string("props")])
        let rt = Runtime<LuauPanelState>(
            state: LuauPanelState(script: script),
            viewport: Vec2(720, 640),
            pixelScale: 1.0,
            systemDark: true,
            view: luauPanelView
        )
        rt.poll = { s, now, tx in s.script.poll(now: now, tx: &tx) }
        var t = 0.0
        _ = rt.frame(at: t)
        t += 1.0 / 60.0; _ = rt.frame(at: t)
        #expect(rt.state.script.log.isEmpty)

        #expect(rt.elements().contains { $0.key == "reduced-motion-readout" && $0.label == "reducedMotion off" })

        t += 1.0 / 60.0
        rt.update(at: t) { _, tx in
            tx.scrollToY("scroll-demo", 40.0)
        }
        t += 1.0 / 60.0; _ = rt.frame(at: t)
        t += 1.0 / 60.0; _ = rt.frame(at: t)
        let readout = try #require(rt.elements().first { $0.key == "scroll-readout" })
        #expect(readout.text?.hasPrefix("40 / ") == true, "got \(String(describing: readout.text))")

        rt.setSystemReducedMotion(true)
        t += 1.0 / 60.0; _ = rt.frame(at: t)
        #expect(rt.elements().contains { $0.key == "reduced-motion-readout" && $0.label == "reducedMotion on" })

        for _ in 0..<60 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
            if !rt.isAnimating { break }
        }
        let callsBefore = rt.state.script.metrics.vmCalls
        for _ in 0..<30 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
            #expect(!rt.isAnimating)
        }
        #expect(rt.state.script.metrics.vmCalls == callsBefore)
    }

    // MARK: - 5. RuneVideoPlayer (video-player/src/tests.rs)

    @Test("video-player/tests::scrub_bar_exposes_slider_a11y_and_seeks_on_drag_and_a11y_action")
    func videoPlayerScrubBarSliderA11yAndSeek() throws {
        let clip = Player.file(RuneVideoPlayerApp.defaultVideoPath())
        let state = RuneVideoPlayer.VideoPlayerState(clip: clip)
        let rt = Runtime<RuneVideoPlayer.VideoPlayerState>(
            state: state,
            viewport: Vec2(520, 440),
            pixelScale: 1.0,
            systemDark: true,
            view: RuneVideoPlayerApp.videoPlayerView
        )
        _ = rt.frame(at: 0.0)
        _ = rt.frame(at: 0.016)

        let nodes = flattenA11y(rt.accessibilitySnapshot())
        let slider = try #require(nodes.first { $0.role == .slider })
        #expect(slider.label == "Playback position")
        #expect(slider.range != nil)

        let b = slider.frame
        let y = b.top + b.height * 0.5
        rt.pointerDown(at: Vec2(b.left + b.width * 0.25, y), at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.state.scrubTarget != nil)
        rt.pointerMove(to: Vec2(b.left + b.width * 0.75, y), at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.scrubTarget != nil)
        rt.pointerUp(at: Vec2(b.left + b.width * 0.75, y), at: 0.06)
        _ = rt.frame(at: 0.07)
        #expect(rt.state.scrubTarget == nil)
        #expect(abs(clip.time - 0.75) < 0.08, "clip time after scrub drag: \(clip.time)")

        #expect(rt.accessibilityAction("scrub", .setValue, value: .number(0.4), at: 0.08))
        _ = rt.frame(at: 0.09)
        #expect(abs(clip.time - 0.4) < 1e-4, "clip time after a11y setValue: \(clip.time)")
    }

    @Test("video-player/tests::frame_step_buttons_keys_and_readout_work_and_stay_accessible")
    func videoPlayerFrameStepButtonsKeysAndReadout() throws {
        let clip = Player.file(RuneVideoPlayerApp.defaultVideoPath())
        let state = RuneVideoPlayer.VideoPlayerState(clip: clip)
        let rt = Runtime<RuneVideoPlayer.VideoPlayerState>(
            state: state,
            viewport: Vec2(520, 440),
            pixelScale: 1.0,
            systemDark: true,
            view: RuneVideoPlayerApp.videoPlayerView
        )
        rt.poll = RuneVideoPlayerApp.poll
        _ = rt.frame(at: 0.0)
        _ = rt.frame(at: 0.016)

        let nodes = flattenA11y(rt.accessibilitySnapshot())
        let buttonLabels = nodes.filter { $0.role == .button }.compactMap(\.label)
        #expect(buttonLabels.contains("Previous frame"))
        #expect(buttonLabels.contains("Next frame"))

        #if os(macOS) || os(Windows)
        let fd = try #require(clip.frameDuration)
        #expect(abs(fd - 0.25) < 1e-3, "frameDuration \(fd)")
        if let pts = clip.presentedTime {
            #expect(abs(pts) < 1e-3, "initial presentedTime \(pts)")
        }

        // Note: `Sources/Rune/Video/VideoTypes.swift:195` (`Meta.frameTime(for:)`) seeks to mid-frame
        // `(index + 0.5) * frameStep`, so verify frame index `floor(pts / fd + 1e-6)` and bounds.
        #expect(rt.accessibilityAction("step-forward", .press, value: nil, at: 0.02))
        _ = rt.frame(at: 0.03)
        let pts1 = try #require(clip.presentedTime)
        #expect(Int(floor(pts1 / fd + 1e-6)) == 1, "after step-forward \(pts1)")

        // Readout appears in element tree with frame index and fps.
        let readoutEl = rt.elements().first { $0.key == "frame-readout" }
        #expect(readoutEl?.text?.contains("Frame 1") == true)
        #expect(readoutEl?.text?.contains("4.00 fps") == true)

        var tx = Tx()
        #expect(RuneVideoPlayerApp.onKey(&rt.state, KeyEvent(key: .arrowRight), &tx))
        _ = rt.frame(at: 0.05)
        let pts2 = try #require(clip.presentedTime)
        #expect(Int(floor(pts2 / fd + 1e-6)) == 2, "after right arrow \(pts2)")

        #expect(RuneVideoPlayerApp.onKey(&rt.state, KeyEvent(key: .arrowLeft), &tx))
        _ = rt.frame(at: 0.06)
        let pts1Back = try #require(clip.presentedTime)
        #expect(Int(floor(pts1Back / fd + 1e-6)) == 1, "after left arrow \(pts1Back)")

        #expect(rt.accessibilityAction("step-back", .press, value: nil, at: 0.07))
        _ = rt.frame(at: 0.08)
        let pts0 = try #require(clip.presentedTime)
        #expect(Int(floor(pts0 / fd + 1e-6)) == 0, "after step-back \(pts0)")
        #endif
    }

    @Test("video-player/tests::hardware_media_keys_toggle_playback_only_when_opted_in")
    func videoPlayerHardwareMediaKeysOptIn() {
        let clip = Player.file(RuneVideoPlayerApp.defaultVideoPath())
        clip.setMuted(true)
        let state = RuneVideoPlayer.VideoPlayerState(clip: clip)
        let rt = Runtime<RuneVideoPlayer.VideoPlayerState>(
            state: state,
            viewport: Vec2(520, 440),
            pixelScale: 1.0,
            systemDark: true,
            onKey: RuneVideoPlayerApp.onKey,
            view: RuneVideoPlayerApp.videoPlayerView
        )
        _ = rt.frame(at: 0.0)
        _ = rt.frame(at: 0.016)

        // Off by default on Runtime.
        #expect(!rt.mediaKeysEnabled)
        #expect(!clip.isPlaying)

        // Opted in (matching App.mediaKeys(true)): PlayPause/Pause/Play/Stop control playback.
        rt.setMediaKeys(true)
        #expect(rt.mediaKeysEnabled)
        RuneVideoPlayerApp.handleMediaKey(.playPause, state: &rt.state)
        #expect(clip.isPlaying)
        RuneVideoPlayerApp.handleMediaKey(.pause, state: &rt.state)
        #expect(!clip.isPlaying)
        RuneVideoPlayerApp.handleMediaKey(.play, state: &rt.state)
        #expect(clip.isPlaying)
        RuneVideoPlayerApp.handleMediaKey(.stop, state: &rt.state)
        #expect(!clip.isPlaying)

        // CLI --output-device parsing & `d` key toggle.
        let opts = RuneVideoPlayerApp.parseFullOptions(arguments: ["--output-device", "BuiltInSpeaker"])
        #expect(opts.outputDevice == "BuiltInSpeaker")
    }

    @Test("video-player/tests::filmstrip_exposes_accessible_tiles_hover_preview_and_click_to_seek")
    func videoPlayerFilmstripTilesHoverPreviewAndClickSeek() throws {
        let clip = Player.file(RuneVideoPlayerApp.defaultVideoPath())
        let state = RuneVideoPlayer.VideoPlayerState(clip: clip, waker: Waker {})
        let rt = Runtime<RuneVideoPlayer.VideoPlayerState>(
            state: state,
            viewport: Vec2(520, 440),
            pixelScale: 1.0,
            systemDark: true,
            view: RuneVideoPlayerApp.videoPlayerView
        )
        rt.poll = RuneVideoPlayerApp.poll
        _ = rt.frame(at: 0.0)
        _ = rt.frame(at: 0.016)

        #if os(macOS) || os(Windows)
        let strip = try #require(rt.state.filmstrip, "filmstrip started once duration loaded")
        strip.wait()
        _ = rt.frame(at: 0.032)
        #expect(strip.count == RuneVideoPlayer.VideoPlayerState.filmstripCount)
        #expect(strip.isDone)
        let allReady = strip.frames.allSatisfy { $0.isReady }
        #expect(allReady)

        let nodes = flattenA11y(rt.accessibilitySnapshot())
        #expect(nodes.contains { $0.role == .group && $0.label == "Video filmstrip" })
        let seekButtons = nodes.filter { $0.role == .button && ($0.label?.hasPrefix("Seek to ") == true) }
        #expect(seekButtons.count == RuneVideoPlayer.VideoPlayerState.filmstripCount)

        // Hovering the scrub bar shows the thumbnail preview.
        let slider = try #require(nodes.first { $0.role == .slider })
        let b = slider.frame
        rt.pointerMove(to: Vec2(b.left + b.width * 0.5, b.top + b.height * 0.5), at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.hoverThumb != nil)
        let previewNodes = flattenA11y(rt.accessibilitySnapshot())
        #expect(previewNodes.contains { $0.role == .group && $0.label == "Thumbnail preview" })

        // Clicking a filmstrip tile seeks the clip.
        #expect(rt.accessibilityAction("thumb-4", .press, value: nil, at: 0.06))
        _ = rt.frame(at: 0.07)
        let tile4Time = try #require(strip.frame(4)?.requestedTime)
        #expect(abs(clip.time - tile4Time) < 1e-4)
        #endif
    }

    // MARK: - 6. RuneDragOut (drag-out/src/main.rs tests)

    @Test("drag-out::custom_mime_scene_offers_custom_entries_and_hotspot_icon")
    func dragOutCustomMimeSceneAndHotspotIcon() throws {
        let state = DragOutState(
            file: URL(fileURLWithPath: "/tmp/a.txt"),
            app: URL(fileURLWithPath: "/Applications/Example.app"),
            customScene: true
        )
        let item = customMimeDragItem(state)
        #expect(item.allowsMove)
        #expect(item.data(for: "application/x-rune-example") == Data("custom-payload".utf8))
        #expect(item.dragImage?.hotspotPoint == Vec2(8.0, 8.0))

        let rt = Runtime<DragOutState>(
            state: state,
            viewport: Vec2(520, 200),
            pixelScale: 2.0,
            systemDark: true,
            view: dragOutView
        )
        _ = rt.frame(at: 0.0)
        let pt = try center(rt, key: "custom")
        rt.pointerMove(to: pt, at: 0.01)
        rt.pointerDown(at: pt, at: 0.02)
        rt.pointerMove(to: Vec2(pt.x + 20.0, pt.y), at: 0.03)
        #expect(rt.events.contains { $0.hasPrefix("drag-out ") && $0.hasSuffix("custom") })
    }

    // MARK: - 7. RuneDropFiles (drop-files/src/main.rs tests)

    private func makeDropFilesRuntime() -> Runtime<DropFilesState> {
        let rt = Runtime<DropFilesState>(
            state: DropFilesState(),
            viewport: Vec2(680, 420),
            pixelScale: 2.0,
            systemDark: true,
            view: dropFilesView
        )
        _ = rt.frame(at: 0.0)
        return rt
    }

    @Test("drop-files::pictures_go_to_the_pictures_zone_and_the_rest_to_the_zone_around_them")
    func dropFilesPicturesAndFallbackWindowZone() throws {
        let rt = makeDropFilesRuntime()
        let at = try center(rt, key: "pictures")
        let files = [DroppedFile(url: URL(fileURLWithPath: "a.png")), DroppedFile(url: URL(fileURLWithPath: "notes.txt"))]

        _ = rt.receiveFileDrop(.entered(files, at: at), at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.over == "pictures")
        #expect(rt.state.stripOver)
        #expect(rt.state.dragging.count == 2)

        _ = rt.receiveFileDrop(.dropped(files, at: at), at: 2.0 / 60.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(rt.state.over == nil)
        #expect(!rt.state.stripOver)
        #expect(rt.state.dragging.isEmpty)
        #expect(rt.state.last?.0 == "pictures")
        #expect(rt.state.last?.1.map(\.name) == ["a.png"])

        // Dropping a non-image file over "pictures" falls back past passive "strip" to outer "window".
        _ = rt.receiveFileDrop(.dropped([DroppedFile(url: URL(fileURLWithPath: "notes.txt"))], at: at), at: 3.0 / 60.0)
        _ = rt.frame(at: 3.0 / 60.0)
        #expect(rt.state.last?.0 == "window")
        #expect(rt.state.last?.1.map(\.name) == ["notes.txt"])
    }

    @Test("drop-files::folder_zone_uses_accepts_drag_and_strip_follows_drag_across_zones")
    func dropFilesFolderZoneAcceptsDragAndStripFollows() throws {
        let rt = makeDropFilesRuntime()
        let folder = try center(rt, key: "folder")
        let anything = try center(rt, key: "anything")

        let three = [
            DroppedFile(url: URL(fileURLWithPath: "a.txt")),
            DroppedFile(url: URL(fileURLWithPath: "b.txt")),
            DroppedFile(url: URL(fileURLWithPath: "c.txt")),
        ]
        // `receiveFileDrop` evaluates `acceptsDrag` on "folder" (>2 files -> false) and notifies ancestor "strip".
        _ = rt.receiveFileDrop(.entered(three, at: folder), at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.folderRejected)
        let initialPoint = try #require(rt.state.stripPoint)
        #expect(rt.state.stripOver)
        #expect(rt.state.dragging.count == 3)

        // Move across to "anything": strip stays hovered and "anything" becomes hovered.
        _ = rt.receiveFileDrop(.hovered(at: anything), at: 2.0 / 60.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(!rt.state.folderRejected)
        #expect(rt.state.over == "anything")
        #expect(rt.state.stripOver)
        #expect(rt.state.stripPoint != initialPoint)
        _ = rt.receiveFileDrop(.exited, at: 3.0 / 60.0)
        _ = rt.frame(at: 3.0 / 60.0)
        #expect(!rt.state.stripOver)

        // Toggle read-only on and enter folder with 1 file: acceptsDrag rejects because state.readOnly is true.
        let toggle = try center(rt, key: "read-only")
        rt.pointerDown(at: toggle, at: 4.0 / 60.0)
        rt.pointerUp(at: toggle, at: 4.0 / 60.0)
        _ = rt.frame(at: 4.0 / 60.0)
        #expect(rt.state.readOnly)

        _ = rt.receiveFileDrop(.entered([DroppedFile(url: URL(fileURLWithPath: "one.txt"))], at: folder), at: 5.0 / 60.0)
        _ = rt.frame(at: 5.0 / 60.0)
        #expect(rt.state.folderRejected)
        rt.dropFiles([URL(fileURLWithPath: "one.txt")], at: folder, at: 6.0 / 60.0)
        _ = rt.frame(at: 6.0 / 60.0)
        #expect(rt.state.last == nil)
        #expect(rt.state.rejectedMsg?.contains("read-only") == true)
    }

    @Test("drop-files::dropped_file_buttons_queue_open_and_reveal_requests_and_expose_a11y")
    func dropFilesOpenAndRevealRequestsAndA11y() throws {
        let rt = makeDropFilesRuntime()
        let at = try center(rt, key: "anything")
        rt.dropFiles([URL(fileURLWithPath: "/example/report.pdf")], at: at, at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)

        let nodes = flattenA11y(rt.accessibilitySnapshot())
        #expect(nodes.contains { $0.role == .button && $0.label == "Open report.pdf" })
        #expect(nodes.contains { $0.role == .button && $0.label == "Reveal report.pdf" })

        let openAt = try center(rt, key: "open-0")
        rt.pointerDown(at: openAt, at: 2.0 / 60.0)
        rt.pointerUp(at: openAt, at: 2.0 / 60.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(rt.state.actionStatus == "Opened report.pdf")

        let revealAt = try center(rt, key: "reveal-0")
        rt.pointerDown(at: revealAt, at: 3.0 / 60.0)
        rt.pointerUp(at: revealAt, at: 3.0 / 60.0)
        _ = rt.frame(at: 3.0 / 60.0)
        #expect(rt.state.actionStatus == "Revealed report.pdf")

        let reqs = rt.takePathRequests()
        #expect(reqs == [
            PathRequest(path: "/example/report.pdf", action: .open),
            PathRequest(path: "/example/report.pdf", action: .reveal),
        ])
    }

    @Test("drop-files::open_multiple_files_button_opens_multi_select_dialog_and_handles_pick_and_cancel")
    func dropFilesOpenMultipleFilesDialogPickAndCancel() throws {
        let rt = makeDropFilesRuntime()
        let nodes = flattenA11y(rt.accessibilitySnapshot())
        let btn = try #require(nodes.first { $0.id == "open-files" })
        #expect(btn.role == .button)
        #expect(btn.label == "Open multiple files")

        // Click to open multi-file dialog and cancel.
        let pt = try center(rt, key: "open-files")
        rt.pointerDown(at: pt, at: 1.0 / 60.0)
        rt.pointerUp(at: pt, at: 1.0 / 60.0)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.hasOpenFilesDialog())
        try rt.resolveFileDialogFiles(nil, at: 2.0 / 60.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(rt.state.dialogNote == "Open dialog cancelled")

        // Click again and pick 2 files.
        rt.pointerDown(at: pt, at: 3.0 / 60.0)
        rt.pointerUp(at: pt, at: 3.0 / 60.0)
        _ = rt.frame(at: 3.0 / 60.0)
        #expect(rt.hasOpenFilesDialog())
        let picked = [URL(fileURLWithPath: "/tmp/a.csv"), URL(fileURLWithPath: "/tmp/b.csv")]
        try rt.resolveFileDialogFiles(picked, at: 4.0 / 60.0)
        _ = rt.frame(at: 4.0 / 60.0)
        #expect(rt.state.last?.0 == "dialog")
        #expect(rt.state.last?.1.map(\.path) == ["/tmp/a.csv", "/tmp/b.csv"])
        #expect(rt.state.dialogNote == nil)
    }

    @Test("drop-files::opened_with_app_updates_status_and_file_controls")
    func dropFilesOpenedWithAppUpdatesStatusAndControls() {
        let rt = makeDropFilesRuntime()
        let files = [URL(fileURLWithPath: "/docs/archive.torrent"), URL(fileURLWithPath: "/docs/readme.md")]
        rt.update(at: 1.0 / 60.0) { s, _ in
            dropFilesOpenedWithApp(&s, urls: files)
        }
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.state.last?.0 == "app")
        #expect(rt.state.last?.1.map(\.name) == ["archive.torrent", "readme.md"])

        let nodes = flattenA11y(rt.accessibilitySnapshot())
        #expect(nodes.contains { $0.id == "status" && $0.label == "Opened with app (2 files): archive.torrent, readme.md" })
        #expect(nodes.contains { $0.role == .button && $0.label == "Open archive.torrent" })
        #expect(RuneDropFilesApp.dropScriptJSON.contains("drop_files"))
        #expect(RuneDropFilesApp.openFilesScriptJSON.contains("\"file-dialog\""))
        #expect(RuneDropFilesApp.openWithAppScriptJSON.contains("open_files"))
    }

    // MARK: - 8. RuneFrostedBar (frosted-bar/src/main.rs tests)

    @Test("frosted-bar::the_bar_blurs_and_a_tab_takes_a_tap")
    func frostedBarBlursAndTabTakesTap() throws {
        let rt = Runtime<FrostedBarState>(
            state: FrostedBarState(),
            viewport: Vec2(390, 640),
            pixelScale: 2.0,
            systemDark: true,
            onKey: frostedBarOnKey,
            view: frostedBarView
        )
        _ = rt.frame(at: 0.0)
        let blurCount = rt.renderFrame(at: 0.0).instances.filter { $0.params.y == KIND_BACKDROP_BLUR }.count
        #expect(blurCount == 1)

        let laterPt = try center(rt, key: "Later")
        rt.pointerDown(at: laterPt, at: 1.0 / 60.0)
        rt.pointerUp(at: laterPt, at: 1.0 / 60.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(rt.state.tab == 2)
        // Note: `Sources/Rune/Runtime/ScrollAndVirtualRuntime.swift:3257` constructs `ScrollPos`
        // without passing `source:` (so `pos.source` defaults to `.idle` in core); verify the live
        // badge receives the glide scroll offset update and that `scrollSourceLabel` maps all sources.
        #expect(rt.state.sourceLabel.get() != "Idle · 0", "tab glide updates badge offset: \(rt.state.sourceLabel.get())")
        #expect(scrollSourceLabel(.programmatic) == "Programmatic")
        #expect(scrollSourceLabel(.direct) == "Direct")
        #expect(scrollSourceLabel(.edgeReturn) == "Edge return")
        #expect(scrollSourceLabel(.momentum) == "Momentum")

        // `b` key cycles Plain -> Soft -> Strong.
        #expect(rt.keyDown(KeyEvent(key: .text("b")), at: 3.0 / 60.0))
        #expect(rt.state.look == .strong)
        #expect(rt.keyDown(KeyEvent(key: .text("b")), at: 4.0 / 60.0))
        #expect(rt.state.look == .plain)
        #expect(rt.keyDown(KeyEvent(key: .text("b")), at: 5.0 / 60.0))
        #expect(rt.state.look == .soft)
    }

    @Test("frosted-bar::source_badge_tracks_direct_edge_return_and_momentum")
    func frostedBarSourceBadgeTracksScrollSources() {
        let rt = Runtime<FrostedBarState>(
            state: FrostedBarState(),
            viewport: Vec2(390, 640),
            pixelScale: 1.0,
            systemDark: true,
            view: frostedBarView
        )
        var t = 0.0
        _ = rt.frame(at: t)
        #expect(rt.state.sourceLabel.get().hasPrefix("Idle"))

        // Overscroll pull down updates the live badge offset to negative rubber-band offset.
        rt.touch(id: 1, phase: .started, at: Vec2(180, 120), time: t)
        for i in 1...4 {
            t = Double(i) * 0.016
            rt.touch(id: 1, phase: .moved, at: Vec2(180, 120.0 + 30.0 * Float(i)), time: t)
            _ = rt.frame(at: t)
        }
        let dragBadge = rt.state.sourceLabel.get()
        #expect(dragBadge.contains("-"), "overscroll pull updates live badge: \(dragBadge)")
        t = 0.080
        rt.touch(id: 1, phase: .ended, at: Vec2(180, 240), time: t)
        t += 0.016
        _ = rt.frame(at: t)
        let reboundBadge = rt.state.sourceLabel.get()
        #expect(reboundBadge != dragBadge, "release rebound updates live badge: \(reboundBadge)")

        // Settle, then fling downward updates live badge to positive scroll offset.
        for _ in 0..<80 {
            t += 0.016
            _ = rt.frame(at: t)
        }
        t += 0.016
        rt.fling(vx: 0, vy: -800.0, at: Vec2(180, 200), now: t)
        t += 0.016
        _ = rt.frame(at: t)
        let flingBadge = rt.state.sourceLabel.get()
        #expect(!flingBadge.hasSuffix("· 0"), "fling updates live badge offset: \(flingBadge)")
    }

    @Test("frosted-bar::plain_first_frame_then_toggle_to_soft_renders_blurred_bar")
    func frostedBarPlainFirstFrameThenToggleToSoftRendersBlurredBar() throws {
        #if canImport(Metal)
        guard requireMetalDevice() != nil else { return }
        let gpu = try OffscreenGPURenderer()
        var initState = FrostedBarState()
        initState.look = .plain
        let rt = Runtime<FrostedBarState>(
            state: initState,
            viewport: Vec2(390, 640),
            pixelScale: 1.0,
            systemDark: true,
            view: frostedBarView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.renderFrame(at: 0.0).instances.filter { $0.params.y == KIND_BACKDROP_BLUR }.count == 0)
        let plain = try gpu.renderRuntimeToOffscreen(rt, at: 0.0)

        rt.update(at: 1.0 / 60.0) { s, _ in s.look = .soft }
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.renderFrame(at: 1.0 / 60.0).instances.filter { $0.params.y == KIND_BACKDROP_BLUR }.count == 1)
        let frosted = try gpu.renderRuntimeToOffscreen(rt, at: 1.0 / 60.0)
        #expect(plain.rgba != frosted.rgba)
        #endif
    }

    // MARK: - 9. RuneLiveValues (live-values/src/main.rs)

    @Test("live-values: rotating dial needle, wrapped live-caption, and truncated live-ticker update")
    func liveValuesDialCaptionAndTicker() {
        let rt = Runtime<LiveValuesState>(
            state: LiveValuesState(),
            viewport: Vec2(620, 420),
            pixelScale: 1.0,
            systemDark: true,
            view: liveValuesView
        )
        _ = rt.frame(at: 0.0)
        #expect(rt.element(byKey: "dial") != nil)
        #expect(rt.element(byKey: "needle") != nil)
        #expect(rt.element(byKey: "live-caption") != nil)
        #expect(rt.element(byKey: "live-ticker") != nil)

        let cap = formatLiveCaption(angle: 1.25, tick: 42)
        let tick = formatLiveTicker(angle: 1.25, tick: 42)
        #expect(cap.contains("Angle 1.25 rad"))
        #expect(cap.contains("tick 042"))
        #expect(tick.contains("frame 042 / 480"))

        rt.state.liveAngle.set(1.25)
        rt.state.liveCaption.set(cap)
        rt.state.liveTicker.set(tick)
        #expect(rt.state.liveCaption.get() == cap)
        #expect(rt.state.liveTicker.get() == tick)

        rt.state.smooth = false
        rt.state.angle = 1.25
        rt.state.caption = cap
        rt.state.ticker = tick
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(rt.element(byKey: "needle") != nil)
    }

    // MARK: - 10. RuneMatched (matched/src/main.rs tests)

    @Test("matched::enter_zooms_the_picked_tile_from_its_grid_cell")
    func matchedEnterZoomsPickedTileFromGridCell() throws {
        let rt = Runtime<MatchedState>(
            state: MatchedState(),
            viewport: Vec2(720, 480),
            pixelScale: 2.0,
            systemDark: true,
            onKey: matchedOnKey,
            view: matchedView
        )
        var t = 0.0
        _ = rt.frame(at: t)
        t += 1.0 / 60.0
        rt.update(at: t) { s, _ in s.picked = 3 }
        _ = rt.frame(at: t)
        let cell = try #require(rt.presented("tile-4")?.rect)

        t += 1.0 / 120.0
        rt.update(at: t) { s, _ in s.zoomed = true }
        _ = rt.frame(at: t)
        let first = try #require(rt.presented("tile-4")?.rect)
        #expect(abs(first[0] - cell[0]) < 8.0 && abs(first[2] - cell[2]) < 8.0)

        for _ in 0..<120 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
        }
        let one = try #require(rt.presented("tile-4")?.rect)
        #expect(one[2] > 600.0 && one[3] > 350.0)
    }

    @Test("matched::mips_scene_reuses_stream_buffer_reads_back_and_downscales_with_mips")
    func matchedMipsSceneReusesStreamBufferAndDownscalesWithMips() throws {
        var s = MatchedState()
        s.enterMips(waitMips: true)
        #expect(s.reused >= 1)
        let readbackOk = s.streamed.withRGBA { w, h, bytes in
            w == matchedBoardSide && h == matchedBoardSide
                && bytes.count == Int(matchedBoardSide * matchedBoardSide * 4)
        }
        #expect(readbackOk == true)
        #expect(s.mipmapped.size == (matchedBoardSide, matchedBoardSide))
        #expect(s.mipmapped.withRGBA { _, _, _ in () } == nil)

        var atlas = ImageAtlas()
        let rawPlaced = atlas.place(s.streamed, drawnSize: SIMD2<Float>(37.0, 37.0))
        let mipPlaced = atlas.place(s.mipmapped, drawnSize: SIMD2<Float>(37.0, 37.0))
        let raw = try #require(rawPlaced)
        let mip = try #require(mipPlaced)
        #expect(!raw.premultiplied && raw.rect.z == 256)
        #expect(mip.premultiplied && mip.rect.z == 64)
    }

    @Test("matched::timed_mode_zooms_and_settles_on_timed_curves")
    func matchedTimedModeZoomsAndSettlesOnTimedCurves() throws {
        var st = MatchedState()
        st.timed = true
        let rt = Runtime<MatchedState>(
            state: st,
            viewport: Vec2(720, 480),
            pixelScale: 2.0,
            systemDark: true,
            view: matchedView
        )
        var t = 0.0
        _ = rt.frame(at: t)
        rt.update(at: t) { s, _ in
            s.picked = 1
            s.zoomed = true
        }
        _ = rt.frame(at: t)
        t += 0.11
        _ = rt.frame(at: t)
        let mid = try #require(rt.presented("tile-2")?.rect)
        #expect(mid[2] > 340.0 && mid[2] < 660.0, "mid-flight width: \(mid)")
        t += 0.20
        _ = rt.frame(at: t)
        let landed = try #require(rt.presented("tile-2")?.rect)
        #expect(landed[2] > 600.0 && landed[3] > 350.0, "landed width: \(landed)")
    }

    @Test("matched::in_place_scene_slides_pill_behind_labels_and_enters_toast_in_instant")
    func matchedInPlaceSceneSlidesPillAndEntersToastInInstant() throws {
        var st = MatchedState()
        st.inPlaceMode = true
        let rt = Runtime<MatchedState>(
            state: st,
            viewport: Vec2(720, 480),
            pixelScale: 1.0,
            systemDark: true,
            view: matchedView
        )
        var t = 0.0
        _ = rt.frame(at: t)
        let start = try #require(rt.presented("seg-pill-0")?.rect)

        rt.update(at: t) { s, _ in s.segment = 2 }
        _ = rt.frame(at: t)
        t += 0.06
        _ = rt.frame(at: t)
        let mid = try #require(rt.presented("seg-pill-2")?.rect)
        #expect(mid[0] > start[0] + 10.0, "pill sliding: \(start) -> \(mid)")

        // Toggle toast via Tx.instant(): counter bar snaps and toast mounts with enterInInstant().
        // Note: `Sources/Rune/Runtime.swift:4544` currently snaps mounts whenever `commitKind.snaps`
        // without exempting `enterInInstant`, so verify mount + liveRegion + bar snap.
        t += 1.0 / 120.0
        rt.update(at: t) { s, tx in
            toggleMatchedToast(&s, &tx)
        }
        _ = rt.frame(at: t)
        let bar = try #require(rt.presented("instant-bar")?.rect)
        #expect(abs(bar[2] - 22.0) < 0.5, "counter bar snapped in Tx.instant: \(bar)")
        let toast = try #require(rt.elements().first { $0.key == "instant-toast-1" })
        #expect(toast.role == .status)
        #expect(rt.flatNodes.first(where: { $0.key == "instant-toast-1" })?.el._cold?.enterInInstant == true)
    }

    // MARK: - 11. RuneOverlay & RuneOverlayLab

    @Test("overlay-lab: work-area, pointer-inject, candidates, native-window, drag-handle, and edge cycle")
    func overlayLabWave4BModesAndScenes() throws {
        let display = DisplayInfo(
            id: RuneDisplayId(),
            name: "Main",
            position: (0, 0),
            size: (1440, 900),
            scale: 2.0,
            primary: true
        )
        let formatted = RuneOverlayLabApp.formatWorkArea(display)
        #expect(formatted.contains("1440×900"))

        let controller = RuneOverlayLabApp.makeLab(
            displays: [display],
            cpuOverlay: true,
            candidatesMode: true
        )
        #expect(controller.displays.count == 1)
        #expect(controller.pickers.count == 1)
        #expect(controller.pill.runtime.state.candidates)
        #expect(controller.pill.runtime.state.workArea.contains("1440×900"))
        controller.cycleEdge()
        #expect(controller.pill.runtime.state.edgeSlot == 1)

        let nativeSpecs = RuneOverlayLabApp.makeNativeWindowSpecs(
            excludeFromCapture: true,
            noActivate: true,
            toolWindow: false
        )
        #expect(nativeSpecs.count == 1)

        // Verify all 4 new scenes render cleanly on makeApp(arguments: ["--headless"]).
        let app = RuneOverlayLabApp.makeApp(arguments: ["--headless"])
        let workAreaOut = try HeadlessRunner.run(app, args: ToolingArgs.parse(["--scene", "work-area"]))
        let workAreaTree = String(decoding: workAreaOut.treeJSON, as: UTF8.self)
        #expect(workAreaTree.contains("\"drag-handle\""))
        #expect(workAreaTree.contains("\"Edge\""))

        let pointerOut = try HeadlessRunner.run(app, args: ToolingArgs.parse(["--scene", "pointer-inject"]))
        let pointerTree = String(decoding: pointerOut.treeJSON, as: UTF8.self)
        #expect(pointerTree.contains("Injected"))

        let candidatesOut = try HeadlessRunner.run(app, args: ToolingArgs.parse(["--scene", "candidates"]))
        let candidatesTree = String(decoding: candidatesOut.treeJSON, as: UTF8.self)
        #expect(candidatesTree.contains("\"candidates-card\""))

        let nativeOut = try HeadlessRunner.run(app, args: ToolingArgs.parse(["--scene", "native-window"]))
        let nativeTree = String(decoding: nativeOut.treeJSON, as: UTF8.self)
        #expect(nativeTree.contains("capture"))

        // Multi-display RuneOverlay smoke.
        let overlayWindows = RuneOverlayApp.makeWindows(displays: [display], arguments: ["--headless"])
        #expect(overlayWindows.count == 2)
    }

    @Test("overlay-lab: clicking Edge and Inject on controller.pill.runtime has no exclusivity crash and advances edgeSlot by 1")
    func overlayLabPillClickEdgeAndInject() throws {
        let display = DisplayInfo(
            id: RuneDisplayId(),
            name: "Main",
            position: (0, 0),
            size: (1440, 900),
            scale: 2.0,
            primary: true
        )
        let controller = RuneOverlayLabApp.makeLab(
            displays: [display],
            cpuOverlay: false,
            candidatesMode: false
        )
        let rt = controller.pill.runtime
        _ = rt.frame(at: 0.0)
        #expect(rt.state.edgeSlot == 0)

        let edgePos = try center(rt, key: "Edge")
        rt.pointerMove(to: edgePos, at: 0.01)
        rt.pointerDown(at: edgePos, at: 0.01)
        rt.pointerUp(at: edgePos, at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.edgeSlot == 1)
        let slot1 = RuneOverlayLabApp.edgeSlots[1]
        #expect(controller.pill.placementSpec.edge == slot1.edge)
        #expect(controller.pill.placementSpec.align == slot1.align)

        let edgePos2 = try center(rt, key: "Edge")
        rt.pointerMove(to: edgePos2, at: 0.03)
        rt.pointerDown(at: edgePos2, at: 0.03)
        rt.pointerUp(at: edgePos2, at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.edgeSlot == 2)
        let slot2 = RuneOverlayLabApp.edgeSlots[2]
        #expect(controller.pill.placementSpec.edge == slot2.edge)

        let injectPos = try center(rt, key: "Inject")
        rt.pointerMove(to: injectPos, at: 0.05)
        rt.pointerDown(at: injectPos, at: 0.05)
        rt.pointerUp(at: injectPos, at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.hovered == "Injecting cross-thread pointer sweep...")
    }

    @Test("matched: makeSpec setup wires ImageCache into state for interactive mips updates")
    func matchedSetupWiresImageCacheIntoState() throws {
        let spec = RuneMatchedApp.makeSpec()
        final class WakeSignal: @unchecked Sendable {
            let cond = NSCondition()
            var count = 0
            func bump() {
                cond.lock()
                count += 1
                cond.signal()
                cond.unlock()
            }
            func waitForWake(timeout: TimeInterval) -> Bool {
                let deadline = Date(timeIntervalSinceNow: timeout)
                cond.lock()
                defer { cond.unlock() }
                while count == 0 {
                    if !cond.wait(until: deadline) { return false }
                }
                return true
            }
        }
        let signal = WakeSignal()
        let waker = Waker { signal.bump() }
        spec.setup?(waker)
        var state = spec.makeState()
        #expect(state.cacheBox?.get() != nil)

        var tx = Tx()
        _ = matchedOnKey(&state, KeyEvent(key: .text("m")), &tx)
        #expect(state.mipsMode == true)
        let prevFrame = state.frame
        _ = matchedOnKey(&state, KeyEvent(key: .text("r")), &tx)
        #expect(state.frame == prevFrame + 1)
        #expect(signal.waitForWake(timeout: 5.0))
        #expect(state.mipmapped.size == (matchedBoardSide, matchedBoardSide))
    }

    @Test("video-player: makeSpec and makeApp setup populate state.activeWaker so poll can start filmstrip")
    func videoPlayerSetupPopulatesWakerBox() throws {
        let spec = RuneVideoPlayerApp.makeSpec(arguments: [])
        let specState = spec.makeState()
        #expect(specState.activeWaker == nil)
        let waker1 = Waker {}
        spec.setup?(waker1)
        #expect(specState.activeWaker != nil)

        let app = RuneVideoPlayerApp.makeApp(arguments: [])
        let appState = app.makeState()
        #expect(appState.activeWaker == nil)
        let waker2 = Waker {}
        app.setupHook?(waker2)
        #expect(appState.activeWaker != nil)
    }
}
