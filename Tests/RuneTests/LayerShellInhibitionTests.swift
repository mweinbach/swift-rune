import Foundation
import Testing
@testable import Rune

@Suite("Wayland layer keyboard, inhibition and span geometry")
struct LayerShellInhibitionTests {
    @Test func asymmetricSpanSurvivesRejectedBuilderAndLiveValues() throws {
        let bar = OverlaySpec(name: "bar", size: Vec2(120, 42), edge: .top, inset: 12, makeState: { 0 }) {
            _, _ in el().sizeFull()
        }.configured(OverlayOptions()).spanEdge(true).spanInsets(-42, -0.0)
            .spanInsets(.nan, 10).spanInsets(10, .infinity).spanInsets(-.infinity, 0)
            .inhibitIdle().inhibitShortcuts().releaseKeysOnStall(false)
        let pair = try #require(bar.options.waylandLayer.spanInsets)
        #expect(pair.0 == -42 && pair.1 == 0 && pair.1.sign == .plus)
        #expect(!bar.options.releaseKeysOnStall)
        let at = OverlayGeometry.Placement(size: Vec2(120, 42), margin: 4, inset: 12)
        let area: (Float, Float) = (1920, 1080)
        let size = WaylandLayerSizing.stretchedBaseSize(stretched: .init(width: true, height: false),
            canvasSize: (120, 42), liveSize: nil, area: area, insets: pair)
        #expect(size.0 == 1920 && size.1 == 42)
        let narrower = WaylandLayerSizing.stretchedBaseSize(stretched: .init(width: true, height: false),
            canvasSize: (120, 42), liveSize: nil, area: area, insets: (38, 0))
        #expect(narrower.0 == 1882)
        let full = WaylandLayerSizing.spanInsetsForPlacement(at: at, placement: .fullDisplay, spanInsets: pair)
        #expect(full.0 == 0 && full.1 == 0)
        let fallback = WaylandLayerSizing.spanInsetsForPlacement(at: at, placement: nil, spanInsets: nil)
        #expect(fallback.0 == 12 && fallback.1 == 12)

        let handle = bar.makeHandle()
        defer { handle.close() }
        #expect(handle.inhibitsIdle() && handle.inhibitsShortcuts())
        handle.setInhibitIdle(false)
        handle.setInhibitShortcuts(false)
        #expect(!handle.inhibitsIdle() && !handle.inhibitsShortcuts())
        handle.setSpanInsets(38, -11)
        handle.setSpanInsets(.nan, 5)
        handle.setSpanInsets(5, .infinity)
        let layer = handle.waylandLayerConfig
        let top = LayerShellPlacement.computeWith(at: at, placement: nil, layer: layer,
            outputArea: area, pointerAnchor: nil)
        #expect(top.width == 0 && top.height == 42)
        #expect(top.margins == .init(4, -11, 0, 38))
        #expect(top.origin == Vec2(38, 4))
        let right = LayerShellPlacement.computeWith(at: at, placement: .edge(.right, margin: 8),
            layer: layer, outputArea: area, pointerAnchor: nil)
        #expect(right.width == 120 && right.height == 0)
        #expect(right.margins == .init(38, 8, -11, 0))
        #expect(right.origin == Vec2(1792, 38))
        handle.setSpanInsets(nil)
        #expect(handle.waylandLayerConfig.spanInsets == nil)
    }

    @Test func exclusiveOnlyWhileHeldAndOnDemandOnlyFromV4() {
        for v: UInt32 in [1, 2, 3, 4, 5] {
            #expect(OverlayKeys.layerShellSupportsKeys(policy: .exclusive, protocolVersion: v, hasKeyboard: true))
            #expect(!OverlayKeys.layerShellSupportsKeys(policy: .exclusive, protocolVersion: v, hasKeyboard: false))
            #expect(OverlayKeys.layerShellInteractivity(policy: .exclusive, protocolVersion: v, holdKeys: true) == .exclusive)
            #expect(OverlayKeys.layerShellInteractivity(policy: .exclusive, protocolVersion: v, holdKeys: false) == .none)
            for policy in [OverlayKeyPolicy.nonActivating, .activating] {
                #expect(OverlayKeys.layerShellInteractivity(policy: policy, protocolVersion: v, holdKeys: false)
                        == (v >= 4 ? .onDemand : .none))
            }
            #expect(OverlayKeys.layerShellInteractivity(policy: .none, protocolVersion: v, holdKeys: true) == .none)
        }
    }

    @Test func inhibitorLifecycleReleasesOnceAndCanBeRequestedAgain() {
        typealias I = LayerShellShortcutsInhibit
        var state = I.State.idle
        func step(_ event: I.Event) -> [I.Effect] { Array(I.step(state: &state, event: event)) }
        let enable = I.Event.set(inhibit: true, managerAvailable: true)
        let unavailable = I.Event.set(inhibit: true, managerAvailable: false)
        #expect(step(unavailable) == [])
        #expect(step(enable) == [.create])
        #expect(step(enable) == [])
        #expect(step(unavailable) == [] && state.isInhibiting)
        #expect(step(.watchdogRelease) == [.destroy])
        #expect(step(.watchdogRelease) == [])
        #expect(step(enable) == [.create])
        #expect(step(.set(inhibit: false, managerAvailable: false)) == [.destroy])
        #expect(step(enable) == [.create])
        #expect(step(.end) == [.destroy])
        #expect(step(.end) == [])
        #expect(step(enable) == [] && state.isEnded)
    }

    @Test func timerRequiresStalledUnreadInputAndNoSecureFocus() {
        typealias W = LayerShellKeyWatchdog
        var state = W.State.disarmed
        func step(_ event: W.Event) -> [W.Effect] { Array(W.step(state: &state, event: event)) }
        func timeout(_ turn: UInt64, readable: Bool = true, secure: Bool = false) -> [W.Effect] {
            step(.waitElapsed(turn: turn, timedOut: true, inputReadable: readable, secureFocus: secure))
        }
        #expect(step(.arm(turn: 10)) == [.notifyWatchdog])
        #expect(timeout(10) == [] && state == .monitoring(turn: 10))
        #expect(step(.inputReadable(turn: 11)) == [] && state == .monitoring(turn: 11))
        #expect(step(.inputReadable(turn: 11)) == [] && state == .timing(turn: 11))
        #expect(timeout(12) == [] && state == .monitoring(turn: 12))
        for (readable, secure) in [(false, false), (true, true), (false, true)] {
            #expect(step(.inputReadable(turn: 12)) == [])
            #expect(timeout(12, readable: readable, secure: secure) == [] && state == .monitoring(turn: 12))
        }
        #expect(step(.inputReadable(turn: 12)) == [])
        #expect(step(.waitElapsed(turn: 12, timedOut: false, inputReadable: true, secureFocus: false)) == [])
        #expect(state == .timing(turn: 12))
        #expect(timeout(12) == [.releaseExclusive] && state == .released)
        #expect(timeout(12) == [])
        #expect(step(.acknowledgeRelease) == [.syncFocusReleased] && state == .disarmed)
        #expect(step(.stop) == [.notifyWatchdog])
        #expect(step(.arm(turn: 14)) == [] && state == .stopped)
    }
}

#if os(Linux) && canImport(Glibc)
import Glibc
import Dispatch

extension LayerShellInhibitionTests {
    @Test func fdMonitorParksOnIdleProtectsSecureFocusAndLeavesBytesForTheLoop() throws {
        var fds: [Int32] = [-1, -1]
        try #require(pipe(&fds) == 0)
        defer { _ = close(fds[0]); _ = close(fds[1]) }
        let source = try #require(LayerShellWatchdogFD(display: fds[0]))
        let release = DispatchSemaphore(value: 0)
        let wake = DispatchSemaphore(value: 0)
        let watchdog = LayerShellKeyWatchdogDriver(stall: 0.035, source: source,
            wake: { wake.signal() }, release: { release.signal() })
        defer { watchdog.stop() }
        watchdog.armWith {}
        #expect(wake.wait(timeout: .now() + 0.11) == .timedOut)
        watchdog.setSecureFocus(true)
        var byte: UInt8 = 42
        #expect(write(fds[1], &byte, 1) == 1)
        #expect(wake.wait(timeout: .now() + 0.11) == .timedOut)
        #expect(!watchdog.isReleasedPending && source.isReadableNow())
        watchdog.setSecureFocus(false)
        #expect(release.wait(timeout: .now() + 2) == .success)
        #expect(wake.wait(timeout: .now() + 2) == .success)
        #expect(watchdog.takeReleased())
        #expect(!watchdog.takeReleased())
        byte = 0
        #expect(read(fds[0], &byte, 1) == 1 && byte == 42)
        watchdog.armWith {}
        watchdog.disarmWith {}
        watchdog.stop()
        #expect(release.wait(timeout: .now()) == .timedOut)
    }
}
#endif

#if os(Linux)
/// Run under a private compositor advertising layer-shell, idle-inhibit and
/// keyboard-shortcuts-inhibit (for example headless Sway).
@Suite("Native Wayland layer shell", .serialized)
@MainActor
struct NativeLayerShellInhibitionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_LAYER_SHELL"] == "1"))
    func deferredLayerCanDropAndRetakeKeyboardWithoutRecreation() throws {
        var app = App(title: "Layer test", size: Vec2(200, 140), state: 0) { _, _ in el().sizeFull() }
        let owner = app.handle()
        let panel = owner.overlay {
            OverlaySpec(name: "Rune test layer", size: Vec2(180, 40), edge: .top, makeState: { 0 }) {
                _, _ in el().sizeFull().bg(.white)
            }.configured(OverlayOptions(keyPolicy: .exclusive, input: .all))
                .inhibitIdle().inhibitShortcuts().spanEdge(true).spanInsets(11, 19)
        }
        var step = 0
        var firstFrame: UInt64 = 0
        app = app.poll { _, _, tx in
            tx.wakeAfter(0.04)
            guard panel.failure == nil else { owner.quit(); return false }
            guard panel.availability == .available, panel.surfaceStats.frameCount > 0 else { return false }
            switch step {
            case 0:
                firstFrame = UInt64(panel.surfaceStats.frameCount)
                panel.requestKeys()
            case 1:
                #expect(panel.keyHold.isHeld)
                panel.releaseKeys()
                panel.setInhibitIdle(false)
                panel.setInhibitShortcuts(false)
                panel.setSpanInsets(23, 7)
            case 2:
                #expect(!panel.keyHold.isHeld)
                #expect(!panel.inhibitsIdle() && !panel.inhibitsShortcuts())
                panel.setInhibitIdle(true)
                panel.setInhibitShortcuts(true)
                panel.requestKeys()
                panel.update { $0 += 1 }
            case 3:
                guard UInt64(panel.surfaceStats.frameCount) > firstFrame else { return false }
                #expect(panel.keyHold.isHeld)
                #expect(panel.capabilities.idleInhibit == .supported)
                #expect(panel.capabilities.shortcutsInhibit == .supported)
                #expect(panel.capabilities.nonactivatingKeys == .supported)
                #expect(panel.waylandLayerConfig.spanInsets?.0 == 23)
                panel.hide()
            case 4:
                #expect(!panel.keyHold.isHeld)
                panel.show()
            default:
                panel.close()
                owner.quit()
            }
            step += 1
            return false
        }
        let window = AppWindowSpec.fromApp("test", app).onReady { _ in panel.show() }
        let timeout = DispatchWorkItem { owner.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 7, execute: timeout)
        defer { timeout.cancel() }
        try RuneMultiWindow.runWindows([window.boxed()], arguments: [])
        #expect(panel.failure == nil)
        #expect(step >= 6)
        #expect(panel.isClosed)
    }
}
#endif
