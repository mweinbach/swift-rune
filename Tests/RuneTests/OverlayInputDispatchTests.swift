import Testing
@testable import Rune

@MainActor
@Suite("Overlay native and injected input")
struct OverlayInputDispatchTests {
    private struct Hits {
        var clicks = 0
        var followups = 0
        var wheels = [WheelEvent]()
        var magnifications = 0
    }

    private func make(zoom: Float = 1, input: OverlayInput = .none) -> OverlayHandle<Hits> {
        var options = OverlayOptions()
        options.input = input
        options.keyPolicy = .none
        let overlay = OverlaySpec(name: "dispatch", size: Vec2(200, 80), options: options,
                                  makeState: { Hits() }) { _, cx in
            cx.zoom(zoom)
            return el().key("target").size(80, 40).hit()
                .onClick { hits, tx in
                    hits.clicks += 1
                    tx.sendKey(KeyEvent(key: .text("followup")))
                }
                .onWheel { hits, event, _ in
                    hits.wheels.append(event)
                    return true
                }
                .onMagnify { hits, _, _ in hits.magnifications += 1; return true }
        }.pointerDispatch(.immediate).keyboardDispatch(.immediate).wheelLine(60)
            .onKey { hits, _, _ in hits.followups += 1; return true }
        let handle = OverlayHandle(configured: overlay, inCanvas: true)
        handle.runtime.sync2921.inputDispatch.configure(keyboard: .immediate, pointer: .immediate, environment: [:])
        handle.show()
        _ = handle.present(at: 0)
        return handle
    }

    @Test func windowModalRetainsTheOuterInputRegionWithoutBroadeningOrdinaryHits() {
        struct State {
            var open = false
            var panelClicks = 0
            var dialogClicks = 0
        }
        for zoom: Float in [1, 1.25] {
            let rt = Runtime(state: State(), viewport: Vec2(400, 300)) { state, cx in
                cx.zoom(zoom)
                var panel: El<State> = col().key("panel").sizeFull().hit().onPress { $0.panelClicks += 1 }
                if state.open {
                    panel = panel.child(el().key("dialog").size(100, 50).bg(.black)
                        .onPress { $0.dialogClicks += 1 }.modal(clickOutside: true) { $0.open = false })
                }
                return panel
            }
            rt.nativeOverlay = true
            _ = rt.frame(at: 0)
            #expect(rt.overlayInteractiveRegions() == [.fromXYWH(0, 0, 400, 300)])
            rt.update { state, tx in state.open = true; tx.instant() }
            _ = rt.frame(at: 0.1)
            #expect(rt.overlayInteractiveRegions() == [.fromXYWH(0, 0, 400, 300)])
            func click(_ point: Vec2, at now: Double) {
                rt.pointerMove(to: point, at: now)
                rt.pointerDown(at: point, at: now)
                rt.pointerUp(at: point, at: now)
                _ = rt.frame(at: now)
            }
            click(Vec2(50, 25), at: 0.2)
            #expect(rt.state.open && rt.state.dialogClicks == 1 && rt.state.panelClicks == 0)
            click(Vec2(250, 150), at: 0.3)
            #expect(!rt.state.open && rt.state.panelClicks == 0)
            #expect(rt.overlayInteractiveRegions() == [.fromXYWH(0, 0, 400, 300)])
            click(Vec2(250, 150), at: 0.4)
            #expect(rt.state.panelClicks == 1)
        }
        let rt = Runtime(state: 0, viewport: Vec2(400, 300)) { _, _ in
            col().sizeFull()
                .child(el().absolute(x: 0, y: 0).size(100, 20).hit())
                .child(el().absolute(x: 10, y: 4).size(20, 10).hit())
                .child(el().absolute(x: 220, y: 8).size(24, 16).hit())
        }
        _ = rt.frame(at: 0)
        #expect(rt.overlayInteractiveRegions() == [
            .fromXYWH(0, 0, 100, 20), .fromXYWH(10, 4, 20, 10), .fromXYWH(220, 8, 24, 16),
        ])
    }

    @Test func nativeRegionsStillExcludeAuthoredInertnessAndInvisibleGeometry() {
        let rt = Runtime(state: (), viewport: Vec2(200, 100)) { _, _ in
            row().sizeFull()
                .child(col().size(40, 40).inert().child(el().sizeFull().hit()))
                .child(el().size(40, 40).hit().opacity(0.001))
                .child(el().size(40, 40).hit().opacity(0.002))
        }
        rt.nativeOverlay = true
        _ = rt.frame(at: 0)
        #expect(rt.hitRegions() == [SIMD4<Float>(80, 0, 120, 40)])
    }

    @Test func injectedClickThroughIsAllowedAndDrainsBeforeTheNextDraw() {
        let overlay = make(zoom: 1.5)
        #expect(!overlay.acceptNativeKey())
        #expect(!overlay.dispatchOverlayInput(.keyboard, at: 0.01))
        #expect(!overlay.dispatchOverlayInput(.pointer, at: 0.01))
        #expect(overlay.sendPointer(.down(105, 54, .primary)))
        #expect(!overlay.sendPointer(.up(105, 54, .primary)))
        #expect(overlay.drainShownPointers(at: 0.02) == 2)
        #expect(overlay.runtime.pointerPosition == Vec2(70, 36))
        #expect(overlay.runtime.state.clicks == 1)
        #expect(overlay.runtime.state.followups == 1)
        #expect(!overlay.runtime.hasPendingInput)
        _ = overlay.present(at: 0.03)
        #expect(overlay.runtime.state.clicks == 1)
        #expect(overlay.runtime.state.followups == 1)
    }

    @Test func nativeAndInjectedGesturesCannotStealEachOthersCapture() {
        let overlay = make(input: .all)
        #expect(overlay.acceptNativePointer(.down(source: .native, button: .primary)))
        overlay.sendPointer(.down(10, 10, .primary))
        overlay.sendPointer(.up(10, 10, .primary))
        #expect(overlay.drainShownPointers(at: 0.01) == 0)
        #expect(overlay.acceptNativePointer(.up(source: .native, button: .primary)))
        overlay.sendPointer(.down(10, 10, .primary))
        #expect(overlay.drainShownPointers(at: 0.02) == 1)
        #expect(!overlay.acceptNativePointer(.cancel(.native)))
        #expect(!overlay.acceptNativePointer(.leave(.native)))
        #expect(!overlay.acceptNativePointer(.up(source: .native, button: .primary)))
        overlay.sendPointer(.cancel)
        #expect(overlay.drainShownPointers(at: 0.03) == 1)
        #expect(!overlay.runtime.pointerCaptured)
        #expect(overlay.acceptNativePointer(.move(.native)))
        #expect(overlay.runtime.state.clicks == 0)
    }

    @Test func drainedHiddenInputCannotReappearOnShow() {
        let overlay = make()
        overlay.sendPointer(.down(10, 10, .primary))
        _ = overlay.drainShownPointers(at: 0.01)
        overlay.hide()
        #expect(!overlay.runtime.pointerCaptured)
        overlay.sendPointer(.up(10, 10, .primary))
        #expect(overlay.drainShownPointers(at: 0.02) == 0)
        overlay.show()
        #expect(overlay.drainShownPointers(at: 0.03) == 0)
        #expect(overlay.runtime.state.clicks == 0)
    }

    @Test func hidingAKeyOverlayReleasesKeysEvenWithoutANativeFocusEdge() {
        var options = OverlayOptions()
        options.keyPolicy = .exclusive
        let spec = OverlaySpec(name: "exclusive", size: Vec2(160, 60), options: options,
                               makeState: { 0 }) { _, _ in
            el().key("focus").sizeFull().focusable(true).onFocusLost { count, _ in count += 1 }
        }
        let handle = OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true)
        defer { handle.close() }
        handle.show()
        _ = handle.present(at: 0)
        handle.runtime.update { _, tx in tx.focus("focus") }
        _ = handle.present(at: 0.1)
        handle.hide()
        _ = handle.runtime.frame(at: 0.2)
        #expect(handle.runtime.state == 1)
        #expect(!handle.runtime.keysQueued)
    }

    @Test func injectedControlWheelRetainsThePlatformsMagnificationPolicy() {
        let overlay = make()
        overlay.sendPointer(PointerInput.wheel(x: 30, y: 12, delta: .lines(dx: 0, dy: 1),
                                               mods: Mods(ctrl: true), phase: .changed))
        _ = overlay.drainShownPointers(at: 0.01)
        #if os(macOS)
        #expect(overlay.runtime.state.wheels.count == 1 && overlay.runtime.state.magnifications == 0)
        #else
        #expect(overlay.runtime.state.wheels.isEmpty && overlay.runtime.state.magnifications == 1)
        #endif
    }

    @Test func phasesZoomAndLineOverridesReachTheViewOnce() {
        let overlay = make(zoom: 1.5)
        overlay.sendPointer(.wheelLines(30, 12, 0, -1))
        overlay.sendPointer(.wheelPoints(30, 12, 0, 6))
        overlay.sendPointer(PointerInput.wheel(x: 30, y: 12, delta: .points(dx: 0, dy: 3),
                                                mods: .none, phase: .ended))
        #expect(overlay.drainShownPointers(at: 0.01) == 3)
        let wheels = overlay.runtime.state.wheels
        #expect(wheels.map(\.dy) == [-40, 4, 2])
        #expect(wheels.map(\.precise) == [false, true, true])
        #expect(wheels.map(\.phase) == [.changed, .changed, .ended])
    }

    @Test func wheelSamplesAreCheckedAndConsecutiveMovesCoalesce() {
        let overlay = make()
        #expect(!overlay.sendPointer(.wheelPoints(0, 0, .nan, 0)))
        #expect(!PointerInput.wheelLines(0, 0, 0, .infinity).isFinite)
        #expect(overlay.sendPointer(.moveTo(10, 12)))
        for n in 11...120 { #expect(!overlay.sendPointer(.moveTo(Float(n), 12))) }
        #expect(overlay.drainShownPointers(at: 0.01) == 1)
        #expect(overlay.runtime.pointerPosition == Vec2(120, 12))
        overlay.sendPointer(.moveTo(-1, 12))
        #expect(overlay.drainShownPointers(at: 0.02) == 1)
        #expect(overlay.runtime.pointerPosition.x < -9000)
    }

    @Test func windowRegionsTrackZoomAndRemainInLogicalPoints() throws {
        let overlay = make(zoom: 0.9, input: .regions)
        let rt = overlay.runtime
        for scale: Float in [1, 2] {
            rt.setViewport(Vec2(200, 80), pixelScale: scale)
            _ = overlay.present(at: Double(scale))
            let region = try #require(rt.overlayInteractiveRegions().first)
            #expect(abs(region.width - 72) < 0.01)
            #expect(abs(region.height - 36) < 0.01)
            #expect(rt.overlayObserveWindowPointer(at: Vec2(18, 9), mods: .none, at: Double(scale)))
            #expect(rt.pointerPosition == Vec2(20, 10))
            #expect(rt.overlayObserveWindowPointer(at: Vec2(202, 9), mods: .none, at: Double(scale)))
            #expect(rt.pointerPosition.x < -9000)
        }
    }
}
