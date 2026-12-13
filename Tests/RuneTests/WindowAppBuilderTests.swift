import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Per-window App configuration")
@MainActor
struct WindowAppBuilderTests {
    @Test func chainedBuildersConfigureTheWindowAndItsRuntime() throws {
        var calls: [String] = []
        let base = AppSpec(title: "Tools", size: Vec2(300, 200), state: 0) { _, _ in el() }
            .onFileDrop { _, _, _ in calls.append("drop") }
        let original = AppWindowSpec(key: "tools", app: base)
            .onCreated { _ in calls.append("created") }
        original.appHandle.update { state, _ in state += 4 }
        let input = original.srgbBlend(false).fontSmoothing(.off)
            .wheelGlide(false).wheelCurve(.fastStart).wheelLine(60).trackpadMomentum(false)
            .maxNativeMaterials(8).fitContentHeight().floatOnOpen()
            .appId("io.example.Main.Secondary").inactive().maximized(true).fullScreen(true)
            .modifierKeys().mediaKeys().tabVisitsControls(true)
            .keyboardDispatch(.immediate).pointerDispatch(.immediate).releaseGpuWhenClosed()
        let actions = input.onFocus { _, _, _ in calls.append("focus") }
            .onVisibility { _, _, _ in calls.append("visibility") }
            .onFileDrag { _, _, _ in calls.append("drag") }
            .onModifiers { _, _, _ in }
            .onIme { _, _, _ in false }
            .onRest { _, _ in false }
            .onClose { _, _ in calls.append("close") }
            .onWindow { _ in calls.append("window") }
            .onOpenArgs { _, _, _ in }
            .onDisplayClose {}
            .devStats { "window stats" }
            .onDisplays { _, _, _ in }
            .onReady { _ in calls.append("ready") }
            .flashWait(.milliseconds(25)).canvasId("editor").args([]).state(7)
        let spec = actions.mapApp { app in
            #expect(!app.srgbBlendEnabled && app.fontSmoothingMode == .off)
            #expect(app.maxNativeMaterialsValue == 8)
            #expect(app.isFitContentHeight && app.isFloatOnOpen && app.isOpenInactive)
            #expect(app.sendsModifierKeys && app.mediaKeysEnabled && app.tabVisitsControlsEnabled)
            #expect(app.keyboardDispatchMode == .immediate && app.pointerDispatchMode == .immediate)
            #expect(app.releasesGpuWhenClosed && !app.keepsRunning)
            #expect(app.onDisplayCloseHook != nil && app.onOpenArgsHook != nil)
            #expect(app.onWindowHook != nil && app.onReadyHook != nil)
            #expect(app.onImeHook != nil && app.onRestHook != nil && app.onModifiersHook != nil)
            #expect(app.runOptions.arguments == [])
            #expect(app.webCanvasID == "editor")
            return app.wheelLine(72).keepRunning()
        }
        #expect(spec.keepRunning)
        #expect(spec.key == original.key)
        #expect(spec.pendingOpenIdentity === original.pendingOpenIdentity)
        #expect(spec.appShared === original.appShared)
        #expect(spec.flashWaitValue == .milliseconds(25))
        #expect(original.appSpec.makeState() == 0)
        #expect(original.keyboardDispatch == .batched && original.pointerDispatch == .batched)
        #expect(actions.windowApp().wheelLinePoints == 60)
        let rt = Runtime(state: spec.appSpec.makeState(), viewport: spec.appSpec.size, view: spec.appSpec.view)
        spec.configureRuntime?(rt)
        #expect(!rt.srgbBlend && rt.fontSmoothing == .off)
        #expect(rt.appStats?() == "window stats")
        #expect(rt.mediaKeysEnabled && rt.maxNativeMaterials == 8)
        #expect(!rt.wheelGlide && rt.wheelCurve == .fastStart && rt.wheelLine == 72)
        #expect(!rt.trackpadMomentum && rt.modifierKeysEnabled && rt.tabVisitsControls)
        _ = spec.appHandle.shared.applyStateUpdates(to: rt, at: 0)
        #expect(rt.state == 11)
        var tx = Tx()
        var state = 0
        rt.onFocus?(&state, true, &tx)
        rt.onVisibility?(&state, false, &tx)
        rt.onFileDrag?(&state, true, &tx)
        spec.appSpec.onFileDrop?(&state, [], &tx)
        let window = WindowHandle(key: spec.key)
        spec.onCreated?(window)
        spec.onWindow?(window)
        spec.onReady?(window)
        _ = rt.onClose?(&state, &tx)
        #expect(calls == ["focus", "visibility", "drag", "drop", "created", "window", "ready", "close"])
    }

    @Test func runtimeSettingsAreStoredUntilTheWindowIsConfigured() {
        let base = App(title: "Fonts", state: 0) { _, _ in el() }
        let bytes = Data([1, 2, 3])
        let app = base.testIdAttribute("DATA-ITEM")
            .scriptFallback("Hebr", "First, Second").scriptFallback("Hebr", "Second, Third")
            .lazyPUAFonts([]).lazyPuaFonts([bytes])
        #expect(base.scriptFallbackMap.isEmpty && base.lazyPUAFontBatches.isEmpty)
        let copied = AppWindowSpec.fromApp("a", app).wheelGlide(false).windowApp()
        #expect(copied.scriptFallbackMap["Hebr"] == ["First", "Second", "Third"])
        #expect(copied.lazyPUAFontBatches == [[bytes]])
        let spec = AppWindowSpec.fromApp("b", base.testIdAttribute("DATA-ITEM"))
        let rt = Runtime(state: 0, viewport: Vec2(100, 100), view: spec.appSpec.view)
        spec.configureRuntime?(rt)
        #expect(rt.testIdAttribute == "data-item")
    }

    @Test func mappingDoesNotRunTheFactoryOrDiscardOptions() {
        var made = 0
        func make() -> Int { made += 1; return made }
        let app = App(title: "Factory", state: make()) { _, _ in el() }
        let spec = AppWindowSpec.fromApp("factory", app).maxSize(330, 220)
            .logicalPosition((60, 100)).recoverPanics(true).wheelCurve(.fastStart)
            .mapApp { $0.fontSmoothing(.off) }
        #expect(made == 0)
        #expect(spec.options.maxSize == Vec2(330, 220))
        #expect(spec.logicalPositionValue?.0 == 60 && spec.logicalPositionValue?.1 == 100)
        #expect(spec.appSpec.makeState() == 1)
        #expect(spec.appSpec.makeState() == 2)
        #expect(spec.windowApp().panicRecoveryConfig.recoverPanics)
        #expect(app.fontSmoothingMode == .systemDefault)
        #expect(app.wheelCurveSetting == .chromium)
    }
}
