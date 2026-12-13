import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite struct AppStateSetupTests {
    private struct Draft {
        var page = 0
        var text = ""
    }

    @Test @MainActor func browserRestoresAfterInitializationBeforeSetupAndTheFirstView() throws {
        var log: [String] = []
        let app = App(title: "Reload", size: Vec2(180, 72), state: Draft()) { draft, _ in
            log.append("view \(draft.page) \(draft.text)")
            return el().sizeFull().key("draft-\(draft.page)")
        }.initState {
            log.append("init")
            return Draft()
        }.devState(save: { Array($0.text.utf8) }, restore: { draft, bytes in
            log.append("restore")
            draft.page = 3
            draft.text = String(decoding: bytes, as: UTF8.self)
        }).setup { draft, _ in
            log.append("setup \(draft.page) \(draft.text)")
            draft.text += "!"
        }
        let host = WebAppHost(app: app, devStatePayload: "aGVsbG8=")
        #if DEBUG
        #expect(log == ["init", "restore", "setup 3 hello"])
        #expect(host.saveDevState() == "aGVsbG8h")
        #expect(host.devStateKey(pathname: "/Tests/Browser/dev-state-wasi.html") ==
            "rune.dev_state.v1:2525791cd139292be3b0c1ea0eb6caa0")
        _ = host.runtime.frame(at: 0)
        #expect(log.first(where: { $0.hasPrefix("view ") }) == "view 3 hello!")
        #expect(host.runtime.find("draft-3") != nil)
        #else
        #expect(log == ["init", "setup 0 "])
        #expect(host.saveDevState() == nil)
        #endif
    }

    @Test @MainActor func storedBytesAreOwnedAndMissingOrCorruptPayloadsAreSkipped() {
        var deferred: [[UInt8]] = []
        var setups = 0
        let app = App(title: "Queue", state: Draft()) { _, _ in el() }
            .devState(save: { Array($0.text.utf8) }, restore: { _, bytes in deferred.append(bytes) })
            .setup { draft, _ in
                draft.page = 7
                setups += 1
            }
        for payload: String? in [nil, "!?", "Zg=a", "Zh==", "aXRlbS05OQ==", ""] {
            let host = WebAppHost(app: app, devStatePayload: payload)
            #expect(host.runtime.state.page == 7)
            #expect(host.runtime.state.text.isEmpty)
        }
        #expect(setups == 6)
        #if DEBUG
        #expect(deferred == [Array("item-99".utf8), []])
        #else
        #expect(deferred.isEmpty)
        #endif
    }

    @Test func setupSeesTheInitializedSceneAndLivesOnlyAsLongAsItsWindow() {
        var lent: [Bool] = []
        let app = App(title: "Setup", state: 0) { value, _ in
            el().key("value-\(value)").sizeFull()
        }.initState { 2 }.scene("start") { state, _ in state *= 10 }
            .setup { state, wake in
                lent.append(ThreadTextMeasurer.current.lent != nil)
                state += 1
                wake.wake()
            }
        weak var released: Runtime<Int>?
        do {
            let rt = app.makeRuntime(sceneName: "start")
            released = rt
            #expect(rt.state == 21)
            #expect(rt.hasHotSetup)
            _ = rt.frame(at: 0)
            #expect(rt.find("value-21") != nil)
            rt.hotSwap(at: 0.1)
            _ = rt.frame(at: 0.1)
            #expect(rt.find("value-22") != nil)
            #expect(lent == [true, true])
        }
        #expect(released == nil)
        #expect(app.headlessRuntime().state == 3)
    }

    @Test @MainActor func setupFollowsSpecPromotionAndEveryIndependentHost() {
        let app = App(title: "Setup", state: 11) { _, _ in el().sizeFull() }
            .setup { state, _ in state += 1 }
        let spec = app.intoSpec()
        #expect(spec.setupState != nil)
        #expect(WebAppHost(spec: spec).runtime.state == 12)
        let window = AppWindowSpec(key: "child", app: spec)
        #expect(window.windowApp().makeRuntime().state == 12)
        let hosted = HeadlessHostedWindow(spec: window, handle: nil, secondary: false,
            config: HeadlessPoolWindowConfig(args: ToolingArgs(), selected: true, applyScene: true,
                                              scale: 1, dark: false, wake: HeadlessWakeSignal()))
        #expect(hosted.runtime.state == 12)
        #if os(Linux) || os(Windows)
        let config = PopupConfiguration(rect: MotionRect.fromXYWH(0, 0, 160, 90), scale: 1, serial: 1)
        let popup = DesktopPopupContent(spec, configuration: config, waker: Waker())
        #expect(popup.runtime.state == 12)
        let embedded = LayerHost(spec: spec, scale: 1)
        #expect(embedded.runtime.state == 12)
        #endif

        let direct = AppSpec(state: 2, setupState: { value, _ in value *= 3 }) { _, _ in el() }
        #expect(WebAppHost(spec: direct).runtime.state == 6)
    }

    @Test func lastSetupBuilderWinsAndTheNativeWakeSignalsTheAppInbox() {
        var legacy = 0
        let app = App(title: "Hooks", state: 0) { _, _ in el() }
            .setup { _ in legacy += 1 }
            .setup { state, wake in state = 9; wake.wake() }
        var state = 0
        app.nativeStateSetup?(&state, Waker())
        #expect(state == 9 && app.handle().shared.take().woken)
        #expect(app.makeRuntime().state == 9 && legacy == 0)
        let replacing = app.setup { _ in legacy += 1 }
        #expect(replacing.makeRuntime().state == 0 && legacy == 1)
        #expect(replacing.intoSpec().setupState == nil)
    }
}
