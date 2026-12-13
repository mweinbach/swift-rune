import Foundation
import Testing
@testable import Rune

@Suite("Playground stage input and ownership")
struct PlaygroundLifecycleTests {
    private let size = Vec2(960, 660)
    private let env = Env(systemDark: false, scale: 1)
    private let dt = 1.0 / 60

    private struct StageState {
        var count = 0
        var editor = TextEdit()
        var repeated = false
        var eventTime: Double = -1
    }

    private func runtime() -> Runtime<StageState> {
        let counter = Story(path: "Tools/Counter", { StageState() }) { _, _ in
            el().key("increment").size(100, 50).label("Increment").focusable()
                .onPress { state in state.count += 1 }
        }
        .variant("Small") { $0.count = 1 }
        .variant("Large") { $0.count = 100 }
        .trigger("b", "Bump") { state, _ in state.count += 1 }
        .trigger("r", "Replay") { _, _ in }
        let keys = Story(path: "Tools/Keys", { StageState() }) { _, _ in el() }
            .sideKeys(view: { state, _, _ in text("\(state.count)") }) { state, _, tx in
                state.count += 1
                state.repeated = tx.keyRepeat()
                state.eventTime = tx.clock
                return true
            }
        let host = Playground<StageState>().enabled(true)
            .story(counter)
            .story(keys)
            .keep { scene, real in real.editor = scene.editor }
        return App<StageState>("Controls", size: size, init: { StageState() }) { _, _ in
            textInput(key: "scene-editor", \StageState.editor).size(180, 34)
        }
        .scene("Scenes/Field") { _, _ in }
        .onKey { state, event, _ in
            guard event.key == .arrowDown else { return false }
            state.count += 1
            return true
        }
        .playground(host)
        .headlessRuntime(size: size, env: env)
    }

    private func press(_ rt: Runtime<StageState>, _ key: Key, mods: Mods = .none, repeating: Bool = false) {
        _ = rt.keyDown(KeyEvent(key: key, mods: mods), isRepeat: repeating, at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + dt)
    }

    @Test func aMappedSurfaceKeepsFocusProvenanceAndItsEscapeHandler() throws {
        var child = 0
        var node: El<Int> = el().key("child", file: "story.swift", line: 74, column: 9)
            .onPress { $0 += 1 }.onEscape { count, _ in count += 10 }
        node.memoRegionReused = true
        node.memoRegionEnvHash = 42
        let mapped: El<Bool> = node.mapState(get: { child }, set: { child = $0 })
        #expect(mapped.keyId == "child" && mapped.keyLocation == "story.swift:74:9")
        #expect(mapped.focusable && !mapped.explicitlyFocusable)
        #expect(mapped.memoRegionReused && mapped.memoRegionEnvHash == 42)
        let explicit: El<Bool> = node.focusable().mapState(get: { child }, set: { child = $0 })
        #expect(explicit.explicitlyFocusable)
        var parent = false
        var tx = Tx()
        mapped.handlers.onClick?(&parent, &tx)
        mapped.handlers.onEscape?(&parent, &tx)
        #expect(child == 11 && !parent)

        let sheet = Story(path: "Sheet", { 0 }) { _, _ in
            el().key("sheet").size(100, 50).onEscape { value, _ in value += 1 }
        }
        let rt = App<Bool>("Escape", size: size, init: { false }) { _, _ in el() }
            .playground(Playground<Bool>().enabled(true).story(sheet))
            .headlessRuntime(size: size, env: env)
        try rt.openPlayground(at: "Sheet")
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0)
        _ = rt.frame(at: dt)
        #expect(rt.playgroundState(as: Int.self) == 1)
        #expect(rt.playgroundLive?.isOpen == true)
    }

    @Test func appKeyboardCaptureReleaseAndModifiersStayOnTheStagedState() throws {
        let host = Playground<StageState>().enabled(true)
            .story(Story(path: "Own", { StageState() }) { _, _ in el() })
            .page("Live") { _, _ in el() }
        let rt = App<StageState>("Capture", size: size, init: { StageState() }) { _, _ in el() }
            .scene("Panel") { state, _ in state.count = 10 }
            .onKeyCapture { state, event, _ in
                guard event.key == .text("p") else { return false }
                state.count += 1
                return true
            }
            .onKeyUpCapture { state, event, _ in
                guard event.key == .text("p") else { return false }
                state.count += 2
                return true
            }
            .onModifiers { state, mods, _ in
                if mods.shift { state.count += 4 }
            }
            .onKey { state, event, tx in
                guard event.key == .text("x") else { return false }
                state.count += 8
                state.repeated = tx.keyRepeat()
                state.eventTime = tx.clock
                return true
            }
            .playground(host)
            .headlessRuntime(size: size, env: env)
        func send() {
            let event = KeyEvent(key: .text("p"))
            _ = rt.keyDown(event, at: rt.currentTime)
            _ = rt.keyUp(event, at: rt.currentTime)
            rt.dispatchModifiers(Mods(shift: true))
            press(rt, .text("x"), repeating: true)
        }
        try rt.openPlayground(at: "Panel")
        let clock = rt.currentTime
        send()
        let staged = try #require(rt.playgroundState(as: StageState.self))
        #expect(staged.count == 25 && staged.repeated && staged.eventTime == clock)
        #expect(rt.state.count == 0)
        try rt.openPlayground(at: "Own")
        send()
        #expect(rt.playgroundState(as: StageState.self)?.count == 0)
        #expect(rt.state.count == 0)
        try rt.openPlayground(at: "Live")
        send()
        #expect(rt.state.count == 15 && rt.state.repeated)
    }

    @Test func inputMethodsFollowKeyboardOwnershipAndUseTheSceneState() throws {
        let host = Playground<StageState>().enabled(true)
            .typing { $0.count == 20 }
            .story(Story(path: "Isolated", { StageState() }) { _, _ in el() })
            .page("Live") { _, _ in el() }
        let rt = App<StageState>("IME", size: size, init: { StageState() }) { _, _ in el() }
            .scene("Form") { state, _ in state.count = 10 }
            .scene("Typing") { state, _ in state.count = 20 }
            .onIme { state, event, _ in
                guard case .commit = event else { return false }
                state.count += 1
                return true
            }
            .playground(host)
            .headlessRuntime(size: size, env: env)
        _ = rt.frame(at: 0)
        #expect(rt.ime(.commit("app")))
        #expect(rt.state.count == 1)
        try rt.openPlayground(at: "Form")
        #expect(!rt.ime(.commit("list")))
        #expect(!rt.dispatchIme(.commit("list")))
        press(rt, .tab, mods: Mods(shift: true))
        #expect(rt.ime(.commit("stage")))
        #expect(rt.dispatchIme(.commit("stage")))
        #expect(rt.playgroundState(as: StageState.self)?.count == 12)
        #expect(rt.state.count == 1)
        press(rt, .escape)
        try rt.openPlayground(at: "Typing")
        #expect(rt.playgroundLive?.region == .list)
        #expect(rt.ime(.commit("typing")))
        #expect(rt.playgroundState(as: StageState.self)?.count == 21)
        #expect(!rt.ime(.commit("typing ended")))
        try rt.openPlayground(at: "Isolated")
        press(rt, .tab, mods: Mods(shift: true))
        #expect(!rt.ime(.commit("no app hook")))
        #expect(rt.playgroundState(as: StageState.self)?.count == 0)
        #expect(rt.state.count == 1)
        try rt.openPlayground(at: "Live")
        #expect(rt.ime(.commit("live page")))
        #expect(rt.state.count == 2)
    }

    @Test func shortcutRepeatDoesNotReplayOrRunAnotherTrigger() throws {
        let rt = runtime()
        try rt.openPlayground(at: "Counter")
        press(rt, .text("B"))
        #expect(rt.playgroundState(as: StageState.self)?.count == 2)
        press(rt, .text("b"), repeating: true)
        press(rt, .text("r"), repeating: true)
        #expect(rt.playgroundState(as: StageState.self)?.count == 2)
        press(rt, .text("r"))
        #expect(rt.playgroundState(as: StageState.self)?.count == 1)
    }

    @Test func columnNavigationKeepsAnUnfocusedStageAndRevealsTheRightControl() throws {
        let rt = runtime()
        try rt.openPlayground(at: "Counter")
        let live = try #require(rt.playgroundLive)
        press(rt, .tab, mods: Mods(shift: true))
        #expect(live.region == .stage)
        #expect(rt.focusedPath == nil)
        press(rt, .escape)
        #expect(live.region == .list)
        _ = live.moved(.give(.side, seen: nil))
        press(rt, .arrowDown)
        #expect(rt.focusedKey == "playground-variant-0")
        #expect(rt.focusKeyboard)
        press(rt, .arrowDown)
        #expect(rt.focusedKey == "playground-variant-1")
        press(rt, .escape)
        #expect(rt.focusedPath == nil)
        _ = live.moved(.give(.side, seen: nil))
        press(rt, .arrowUp)
        #expect(rt.focusedKey?.hasPrefix("playground-trigger-") == true)
    }

    @Test func aSideHandlerReceivesTheRealInputTimeAndRepeatFlag() throws {
        let rt = runtime()
        try rt.openPlayground(at: "Keys")
        press(rt, .arrowRight)
        _ = rt.frame(at: 3)
        press(rt, .arrowDown, repeating: true)
        let state = try #require(rt.playgroundState(as: StageState.self))
        #expect(state.count == 1)
        #expect(state.eventTime == 3 && state.repeated)
    }

    @Test func aScriptedKeyBorrowsTheKeyboardWithoutBlurringAnActiveFilterComposition() throws {
        let rt = runtime()
        try rt.openPlayground(at: "Field")
        press(rt, .text("/"))
        let path = try #require(rt.focusedPath)
        #expect(rt.focusedKey == PlaygroundConst.filterKey)
        _ = rt.ime(.preedit(ImePreedit(text: "か", cursorUTF8: 0..<3)), at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + dt)
        #expect(rt.focusedPreedit()?.text == "か")
        _ = rt.routePlaygroundStageKey(KeyEvent(key: .arrowDown), at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + dt)
        #expect(rt.playgroundState(as: StageState.self)?.count == 1)
        #expect(rt.focusedPath == path)
        #expect(rt.focusedPreedit()?.text == "か")
        #expect(rt.playgroundLive?.controls.filter.text == "")
    }

    @Test func theDepartingEditorCommitsBeforeKeepRuns() throws {
        let rt = runtime()
        try rt.openPlayground(at: "Field")
        let path = try #require(rt.playgroundElement("scene-editor")).path
        rt.setFocus(path: path, keyboard: true, at: rt.currentTime)
        _ = rt.ime(.preedit(ImePreedit(text: "か", cursorUTF8: 0..<3)), at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + dt)
        #expect(rt.focusedPreedit()?.text == "か")
        rt.closePlayground()
        #expect(rt.state.editor.text == "か")
        #expect(rt.state.editor.preedit == nil)
    }

    @Test func aSwapForgetsTheOldPressAndDropTargetsWithoutEndingTheWindowDrag() throws {
        var dropChanges: [Bool] = []
        let pad = Story(path: "Pad", { StageState() }) { _, _ in
            el().key("pad").size(180, 120)
                .onPress { state in state.count += 1 }
                .onDropFiles { _, _, _ in }
                .onDropHover { _, over, _ in dropChanges.append(over) }
        }
        let rt = App<Int>("Pointer", size: size, init: { 0 }) { _, _ in el() }
            .playground(Playground<Int>().enabled(true).story(pad))
            .headlessRuntime(size: size, env: env)
        try rt.openPlayground(at: "Pad")
        let rect = try #require(rt.playgroundElement("pad")).rect
        let point = Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
        let files = [URL(fileURLWithPath: "/example.txt")]
        rt.pointerMove(to: point, at: rt.currentTime)
        rt.pointerDown(at: point, at: rt.currentTime)
        #expect(rt.primaryPointerHeld)
        rt.dragFiles(files, at: point, at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + dt)
        #expect(dropChanges == [true])
        let session = try #require(rt.fileDragSession.overId)
        rt.playgroundLive?.enqueue(.replay)
        rt.applyPlaygroundIfNeeded(at: rt.currentTime)
        #expect(dropChanges == [true])
        #expect(rt.fileDragSession.overId == session)
        #expect(rt.dropHoverPath == nil)
        #expect(rt.pressedPath == nil)
        #expect(!rt.primaryPointerHeld && !rt.hasActivePointerDrag)
        rt.pointerUp(at: point, at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + dt)
        #expect(rt.playgroundState(as: StageState.self)?.count == 0)
    }

    @Test func changingStoriesDropsRetainedViewResultsAndArmsTheFirstPoll() throws {
        var pollCount = 0
        func tile(_ value: String) -> Story<String> {
            let tile = Story(path: value, { value }) { state, _ in
                memo("same-slot", deps: 0) { el().child(text(state).key("value")) }
            }
            if value == "Before" { return tile }
            return tile.pollTx { _, _, _ in
                pollCount += 1
                return false
            }
        }
        let rt = App<Int>("State", size: size, init: { 0 }) { _, _ in el() }
            .playground(Playground<Int>().enabled(true).story(tile("Before")).story(tile("After")))
            .headlessRuntime(size: size, env: env)
        try rt.openPlayground(at: "Before")
        #expect(rt.playgroundElement("value")?.text == "Before")
        _ = rt.frame(at: 4)
        rt.playgroundLive?.enqueue(.openAt("After", variant: nil))
        rt.applyPlaygroundIfNeeded(at: rt.currentTime)
        #expect(pollCount == 0)
        #expect(rt.nextWakeDeadline(after: rt.currentTime) == rt.currentTime)
        _ = rt.frame(at: rt.currentTime)
        #expect(pollCount == 1)
        #expect(rt.playgroundElement("value")?.text == "After")
    }

    @Test func headlessOpenTakesOneFrameToMountAndOneToPoll() throws {
        var ticks: [Double] = []
        let story = Story(path: "Polling", { 0 }) { value, _ in text("\(value)").key("count") }
            .poll { (value: inout Int, time: Double, _: inout Tx) in
                value += 1
                ticks.append(time)
                return true
            }
        let rt = App<Int>("Clock", size: size, init: { 0 }) { _, _ in el() }
            .playground(Playground<Int>().enabled(true).story(story))
            .headlessRuntime(size: size, env: env)
        _ = rt.frame(at: 7)
        try rt.openPlayground(at: "Polling")
        #expect(ticks == [7])
        #expect(rt.playgroundElement("count")?.text == "1")
    }

    @Test func explicitLaunchOverridesTheEnvironmentButRequiresAnEnabledHost() throws {
        func attach(enabled: Bool, requested: Bool) throws -> Bool {
            let rt = Runtime<Int>(state: 0, viewport: size, pixelScale: 1) { _, _ in el() }
            let host = Playground<Int>().enabled(enabled).page("Home") { _, _ in el() }
            return try PlaygroundAttach.attach(
                runtime: rt, host: host, scenes: [:], makeState: { 0 },
                env: ["RUNE_PLAYGROUND": "0"], open: requested ? "Home" : nil,
                openRequested: requested, windowed: true
            ) != nil
        }
        #expect(try !attach(enabled: false, requested: true))
        #expect(try !attach(enabled: true, requested: false))
        #expect(try attach(enabled: true, requested: true))
    }

    @Test func queuedLaunchValidatesBeforeInstallationAndMountsOnFrameZero() throws {
        var mounts = 0
        var polls = 0
        let story = Story(path: "Launch/Ready", {
            mounts += 1
            return 0
        }) { count, _ in
            text("\(count)").key("value")
        }
        .variant("Selected") { $0 = 42 }
        .pollTx { _, _, _ in
            polls += 1
            return false
        }
        let host = Playground<Int>().enabled(true).story(story)
        let rt = Runtime<Int>(state: 0, viewport: size, pixelScale: 1) { _, _ in el() }
        func launch(_ variant: String) throws -> PlaygroundLive<Int>? {
            try PlaygroundAttach.attach(
                runtime: rt, host: host, registry: SceneRegistry(), makeState: { 0 }, open: "launch-ready",
                openRequested: true, variant: variant, queueLaunch: true
            )
        }
        let gallery = try #require(try launch("Selected"))
        #expect(!gallery.isOpen && gallery.hasPending)
        #expect(mounts == 0 && polls == 0)
        _ = rt.frame(at: 0)
        #expect(mounts == 1 && polls == 0)
        #expect(rt.playgroundElement("value")?.text == "42")
        _ = rt.frame(at: 0)
        #expect(mounts == 1 && polls == 1)
        #expect(throws: PlaygroundLookupError.self) { try launch("Missing") }
        #expect(rt.playgroundLive === gallery)
        #expect(rt.playgroundState(as: Int.self) == 42)
    }

    #if !os(WASI)
    @Test func resettingOneStoredColumnWidthKeepsTheOtherPreference() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func attach() throws -> PlaygroundLive<Int> {
            let rt = Runtime<Int>(state: 0, viewport: size, pixelScale: 1) { _, _ in el() }
            let host = Playground<Int>().enabled(true).page("Home") { _, _ in el() }
            return try #require(try PlaygroundAttach.attach(
                runtime: rt, host: host, scenes: [:], makeState: { 0 }, appId: "Widths",
                env: ["RUNE_PREFS_DIR": directory.path], windowed: true
            ))
        }
        let live = try attach()
        for (sidebar, side) in [(Float(364), PlaygroundConst.side), (PlaygroundConst.sidebar, Float(418))] {
            live.controls.setWidths(sidebar: sidebar, side: side)
            live.controls.saveWidths()
            let restored = try attach()
            _ = restored.windowSizeForStage(Vec2(840, 900))
            #expect(restored.controls.sidebarW == sidebar)
            #expect(restored.controls.sideW == side)
        }
    }
    #endif
}
