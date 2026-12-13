// crates/rune/src/window/spec/shared.rs
import Testing
@testable import Rune

@Suite("Shared window configuration")
struct SharedWindowSpecTests {
    private func app() -> App<Int> {
        App(title: "Main", size: Vec2(320, 240), state: 0) { value, _ in text("\(value)") }
    }

    private func child(_ key: String = "tools") -> SharedWindowSpec<Int> {
        SharedWindowSpec(key, title: "Tools", size: Vec2(200, 100)) { value, _ in text("\(value)") }
    }

    @Test func orderedPlacementOverrides() {
        var options = WindowOptions.default
        options.position = (30, 70)
        options.physicalSize = (800, 600)
        let saved = WindowPlacement(position: (101, 202), contentSize: (400, 300), maximized: true)
        let spec = child().options(options).logicalPosition((10, 20)).centered().windowPlacement(saved)
        #expect(spec.options.position == nil)
        #expect(spec.options.physicalSize == nil)
        #expect(spec.placementConfig.creationPlacement == .restored(saved))
        #expect(spec.openAs == .normal.maximized(true))
        let centered = spec.logicalPosition((4, 5)).centered()
        #expect(centered.placementConfig.creationPlacement == .centered)
        #expect(centered.options(options).placementConfig.creationPlacement == .physical(30, 70))
        #expect(centered.logicalPosition((45, 70)).placementConfig.creationPlacement == .logical(45, 70))
        #expect(child().options(options).windowPlacement(.init()).options.physicalSize?.0 == 800)
    }

    @Test func buildersForwardFrameMonitoringPlacementAndLifecycle() throws {
        let stage = FrameGate(true), observation = FrameGate(false)
        var app = app().onFrameStageWhen(stage) { _ in }
            .onFrameObservationWhen(observation) { _ in }
            .onFrameLanded { state, result, _ in state += result.superseded ? 1 : 2 }
        let main = AppWindowSpec.fromApp(app)
        #expect(main.onFrameStageGate === stage)
        #expect(main.onFrameObservationGate === observation)
        #expect(main.onFrameObservation != nil)
        #expect(app.onFrameStage { _ in }.onFrameStageGate == nil)
        #expect(main.onFrameStage { _ in }.onFrameStageGate == nil)
        var state = 0, tx = Tx()
        main.onFrameLanded?(&state, FrameLanded(frame: [0, 5, 320, 140], superseded: false), &tx)
        #expect(state == 2)
        let spec = child().vsync(false).ambientFps(30).unfocusedFps(10).aspectRatio((16, 9))
            .onFrameStageWhen(stage) { _ in }
            .onFrameObservationWhen(observation) { _ in }
            .onFrameLanded { s, _, _ in s += 1 }
            .onPlacement { s, placement, _ in s = Int(placement.contentSize.0); return true }
            .onActiveTrim { _, _ in true }
            .onQuitCleanup(.seconds(1)) { _, _, _ in }
            .keepVisibleDuringQuitCleanup()
        #expect(spec.onFrameStage { _ in }.onFrameStageGate == nil)
        #expect(spec.clearOnActiveTrim().onActiveTrim == nil)
        app.sharedWindow(spec)
        let entry = try #require(app.childWindows.first?.nativeHostEntry as? TypedHostedWindowEntry<Int>)
        let window = entry.spec
        #expect(!window.vsync)
        #expect(window.ambientFpsValue == 30 && window.unfocusedFpsValue == 10)
        #expect(window.options.aspectRatio?.0 == 16 && window.options.aspectRatio?.1 == 9)
        #expect(window.onFrameStageGate === stage && window.onFrameObservationGate === observation)
        #expect(window.onFrameStage != nil && window.onFrameObservation != nil)
        #expect(window.onFrameLanded != nil && window.onActiveTrim != nil)
        #expect(window.keepVisibleDuringQuitCleanupEnabled)
        #expect(window.onQuitCleanupHook != nil)
        let result = window.onPlacement?(&state, WindowPlacement(contentSize: (80, 40)), &tx)
        #expect(result == true && state == 80)
    }

    @Test(arguments: [false, true])
    func lateWindowInheritsPanicCaptureIndependentlyOfRecovery(_ capture: Bool) throws {
        let base = app().capturePanicLocation(capture)
        let primary = base.makeRuntime()
        primary.linkPrimarySharedState(owner: base.handle().shared, waker: primary.waker)
        base.handle().openSharedWindow(child("tool"))
        let opened = try #require(primary.takeNativeSharedWindows().first)
        let entry = try #require(opened.nativeHostEntry as? TypedHostedWindowEntry<Int>)
        let tool = try #require(entry.createRuntime(pixelScale: 1, systemDark: true,
                                                    reducedMotion: false, waker: Waker()) as? Runtime<Int>)
        #expect(!tool.recoversPanics)
        tool.recoverPanics(true)
        tool.update { _, tx in
            tx.reportPanic("tool error", file: "Tool.swift", line: 22, column: 3)
        }
        #expect(tool.isPanicked)
        #expect(tool.panicReport?.location == (capture ? "Tool.swift:22:3" : nil))
        #expect(!primary.isPanicked)
    }

    @Test func lateOpeningUsesThePrimaryModelAndTheSameQueue() throws {
        let base = app(), owner = base.handle().shared
        let rt = base.makeRuntime()
        rt.linkPrimarySharedState(owner: owner, waker: rt.waker)
        #expect(rt.sharedState == nil)
        rt.update { state, _ in state = 42 }
        base.handle().openSharedWindow(child("a"))
        let opened = rt.takeNativeSharedWindows()
        #expect(opened.map(\.key) == ["a"])
        let first = try #require(opened.first?.nativeHostEntry as? TypedHostedWindowEntry<Int>)
        let childRT = try #require(first.createRuntime(pixelScale: 1, systemDark: true,
                                                      reducedMotion: false, waker: Waker()) as? Runtime<Int>)
        #expect(childRT.state == 42)
        childRT.update { s, _ in s += 1 }
        #expect(rt.state == 43)
        rt.update { _, tx in tx.openSharedWindow(child("b")) }
        #expect(childRT.takeNativeSharedWindows().map(\.key) == ["b"])
        #expect(rt.takeNativeSharedWindows().isEmpty)
    }

    @Test func appHandleHeldByTheModelDoesNotRetainSharedState() {
        final class Model {
            var handle: AppHandle<Model>?
        }
        weak var released: Model?
        do {
            var app = App(title: "Cycle", size: Vec2(40, 40), state: Model()) { _, _ in el() }
            app.sharedWindow(SharedWindowSpec("panel", title: "Panel", size: Vec2(40, 40)) { _, _ in el() })
            let rt = app.headlessRuntime()
            rt.state.handle = app.handle()
            released = rt.state
            #expect(released != nil)
        }
        #expect(released == nil)
    }
}
