import Testing
import Rune
@testable import RunePlayground

@Suite("Playground story parity", .serialized)
@MainActor
struct PlaygroundStoryParityTests {
    private func makeRuntime() -> Runtime<PlaygroundPrefsState> {
        RunePlaygroundApp.makeApp(arguments: [], environment: [:])
            .headlessRuntime(size: Vec2(1_280, 760), env: Env(systemDark: false, scale: 1))
    }

    @discardableResult
    private func click(_ key: String, in rt: Runtime<PlaygroundPrefsState>) throws -> Vec2 {
        let rect = try #require(rt.playgroundElement(key)).rect
        let point = Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
        let now = rt.currentTime
        rt.pointerMove(to: point, at: now)
        rt.pointerDown(at: point, at: now)
        _ = rt.frame(at: now + 1.0 / 60.0)
        rt.pointerUp(at: point, at: rt.currentTime)
        _ = rt.frame(at: now + 2.0 / 60.0)
        return point
    }

    @Test func mountedControlsRoutePressPointsAndTransactionsAcrossStoryChanges() throws {
        let rt = makeRuntime()
        try rt.openPlayground(at: "Controls/Buttons/Press cursor & bounds")
        #expect(rt.playgroundElement("cursor-field")?.label == "I-beam cursor sample")
        #expect(rt.element(byKey: "pg-knob-preview-tag-field")?.label == "Status tag")
        let point = try click("header-action", in: rt)
        let press = try #require(rt.playgroundState(as: PressPointerDemo.self))
        #expect(press.presses == 1)
        #expect(press.lastPoint?.windowX == point.x)
        #expect(press.lastPoint?.windowY == point.y)

        try rt.openPlayground(at: "Layout/Pointer pick")
        try click("mode-drops", in: rt)
        #expect(rt.playgroundState(as: PointerPick.self)?.mode == .dropTargets)
        #expect(rt.playgroundState(as: PressPointerDemo.self) == nil)

        try rt.openPlayground(at: "Lists/Scroll anchoring")
        try click("prepend", in: rt)
        #expect(rt.playgroundState(as: AnchorDemo.self)?.older == 5)
        try click("toggle-detail", in: rt)
        #expect(rt.playgroundState(as: AnchorDemo.self)?.showDetail == false)

        try rt.openPlayground(at: "Text/Positioned PDF")
        let beforeZoom = rt.liveOnlyEvents
        try click("z150", in: rt)
        #expect(rt.playgroundState(as: PositionedPdfDemo.self)?.zoom.get() == 1.5)
        #expect(rt.liveOnlyEvents == beforeZoom + 1)
    }

    @Test func mountedEmojiControlsKeepFontRegistrationAcrossFamilySwitches() throws {
        let rt = makeRuntime()
        try rt.openPlayground(at: "Text/Emoji family")
        try click("emoji-custom", in: rt)
        let demo = try #require(rt.playgroundState(as: EmojiFamilyDemo.self))
        #expect(demo.useCustom && demo.registered && demo.applied)
        try click("emoji-system", in: rt)
        let system = try #require(rt.playgroundState(as: EmojiFamilyDemo.self))
        #expect(!system.useCustom && system.registered && !system.applied)
    }

    @Test func liveTailMountsOnceThenReplaysAndHonorsManualInput() throws {
        let rt = makeRuntime()
        try rt.openPlayground(at: "Lists/Live tail growth")
        func commands() -> Int? { rt.playgroundState(as: LiveTailDemo.self)?.commands }
        func advance(_ frames: Int) {
            for _ in 0..<frames { _ = rt.frame(at: rt.currentTime + 1.0 / 60.0) }
        }
        #expect(commands() == 0)
        #expect(rt.playgroundElement("timeline") != nil)
        #expect(rt.playgroundElement("digit-wheel") == nil)
        advance(14)
        #expect(commands() == 0)
        advance(8)
        #expect(commands() == 1)
        #expect(rt.playgroundElement("digit-wheel") != nil)
        advance(24)
        #expect(commands() == 1)

        try rt.playgroundTrigger("R")
        #expect(commands() == 0)
        try rt.playgroundTrigger("a")
        try rt.playgroundTrigger("a")
        advance(24)
        #expect(commands() == 2)
        for _ in 0..<5 { try rt.playgroundTrigger("a") }
        #expect(commands() == 4)

        try rt.openPlayground(at: "Live tail growth", variant: "Settled")
        #expect(commands() == 1)
        advance(24)
        #expect(commands() == 1)
    }

    @Test func panShortcutLeavesJForNavigation() throws {
        let rt = makeRuntime()
        try rt.openPlayground(at: "Lists/Virtual items canvas")
        try rt.playgroundTrigger("p")
        let canvas = try #require(rt.playgroundState(as: VirtualItemsDemo.self))
        #expect(canvas.items.camX == -300)
        #expect(canvas.items.camY == -160)
        _ = rt.keyDown(KeyEvent(key: .text("j")), at: rt.currentTime)
        _ = rt.frame(at: rt.currentTime + 1.0 / 60.0)
        #expect(rt.playgroundState(as: VirtualItemsDemo.self) == nil)
    }

    @Test func toastUsesItsOverlayFrameAndKeepsItsStateIsolated() throws {
        let rt = makeRuntime()
        try rt.openPlayground(at: "Toasts/Sync toast")
        let stage = try #require(rt.elements().first { $0.key?.hasPrefix("playground-stage-") == true && $0.key?.last?.isNumber == true })
        #expect(stage.rect[2] == 320 && stage.rect[3] == 64)
        #expect(rt.playgroundState(as: PlaygroundPrefsState.self)?.toastMessage == "Synced 3 devices")
        try rt.playgroundTrigger("e")
        #expect(rt.playgroundState(as: PlaygroundPrefsState.self)?.toastFailed == true)
        #expect(!rt.state.toastFailed)
        try rt.playgroundTrigger("r")
        #expect(rt.playgroundState(as: PlaygroundPrefsState.self)?.toastFailed == false)
        try rt.openPlayground(at: "Sync toast", variant: "Failed")
        #expect(rt.playgroundState(as: PlaygroundPrefsState.self)?.toastMessage == "Sync failed, retrying")
    }

    @Test func hapticLogKeepsTheLatestSixInArrivalOrder() {
        var state = HapticsDemo()
        var tx = Tx()
        for i in 0..<29 { state.record(String(i), haptic: .selection, tx: &tx) }
        #expect(state.log == ["23", "24", "25", "26", "27", "28"])
        state.log = ["reset"]
        state.record("after", haptic: .success, tx: &tx)
        #expect(state.log == ["reset", "after"])
    }
}
