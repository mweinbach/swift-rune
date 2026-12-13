import Foundation
import Testing
@testable import Rune

@MainActor
@Suite
struct PointerMapHostTests {
    private struct Input {
        var primary = 0
        var secondary = 0
        var wheels: [WheelEvent] = []
        var modal = false
    }

    private func application() -> App<Input> {
        App(title: "Mapped", size: Vec2(600, 600), state: Input()) { state, cx in
            cx.zoom(1.5)
            let button: El<Input> = el().key("plain").size(100, 50)
                .onClick { $0.primary += 1 }
                .onSecondaryPress { s, _, _ in s.secondary += 1 }
            let scroller: El<Input> = col().key("scroller").size(100, 50)
                .scroll(ScrollSpec(stickBottom: false))
                .onWheel { s, event, _ in s.wheels.append(event); return true }
                .child(el().size(100, 200))
            var root = col().size(400, 400).child(button).child(scroller)
                .child(el().key("zoomable").size(100, 50).onMagnify { _, _, _ in true })
                .child(el().key("any_zoom").size(100, 50).onMagnifyAny { _, _ in true })
                .child(el().key("rotatable").size(100, 50).onRotate { _, _, _ in true })
                .child(el().key("inert_zoom").size(100, 50).inert().onMagnify { _, _, _ in true })
            if state.modal {
                root = root.child(el().key("modal").size(400, 400).modal(clickOutside: false) { _ in })
            }
            return root
        }.mapPointer { _, point in
            point.x >= 100 ? Vec2(point.x - 100, point.y) : nil
        }
    }

    @Test func desktopButtonCaptureScalesPixelsBeforeCallingProjection() {
        let rt = application().headlessRuntime()
        _ = rt.frame(at: 0)
        var dpi: UInt32 = 192
        func send(_ event: Win32Message, _ time: Double) -> Bool {
            Win32MessageTranslator.dispatch(event, to: rt, dpi: &dpi, at: time)
        }
        #expect(send(.size(width: 1200, height: 1200), 0))
        _ = rt.frame(at: 0)
        #expect(rt.inputScale() == 3)
        #expect(send(.mouseMove(x: 300, y: 50), 0.01))
        #expect(rt.pointer() == Vec2(50, 25))
        #expect(send(.mouseDown(button: .primary, x: 300, y: 50), 0.02))
        #expect(send(.mouseUp(button: .primary, x: 300, y: 50), 0.03))
        #expect(rt.state.primary == 1)
        #expect(send(.mouseDown(button: .secondary, x: 300, y: 50), 0.04))
        #expect(send(.mouseUp(button: .secondary, x: 20, y: 50), 0.05))
        #expect(!rt.pointerCaptured)
        #expect(rt.state.secondary == 0)
        #expect(!send(.mouseMove(x: 20, y: 50), 0.06))
        #expect(send(.touch(id: 9, phase: .started, x: 300, y: 50), 0.1))
        #expect(rt.touching())
        #expect(send(.touch(id: 9, phase: .ended, x: 20, y: 50), 0.15))
        #expect(!rt.touching())
        #expect(rt.state.primary == 1)
    }

    @Test func overlayAndMacControlClickClearOnProjectionLoss() {
        let rt = application().headlessRuntime()
        _ = rt.frame(at: 0)
        let point = Vec2(150, 25)
        #expect(rt.overlayObserveWindowPointer(at: point, mods: .none, at: 0.01))
        #expect(rt.pointer() == Vec2(50, 25))
        let ctrl = Mods(ctrl: true)
        #expect(rt.dispatchMappedHostButton(at: rt.mapWindowPoint(point), button: .primary, pressed: true,
                                            mods: ctrl, controlClickIsSecondary: true, at: 0.02))
        #expect(rt.dispatchMappedHostButton(at: nil, button: .primary, pressed: false,
                                            mods: .none, controlClickIsSecondary: true, at: 0.03))
        #expect(!rt.pointerCaptured)
        #expect(rt.state.secondary == 0 && rt.state.primary == 0)
        #expect(!rt.overlayObserveWindowPointer(at: .zero, mods: .none, at: 0.04))
        #expect(rt.dispatchMappedHostButton(at: rt.mapWindowPoint(point), button: .primary, pressed: true,
                                            mods: ctrl, controlClickIsSecondary: true, at: 0.05))
        #expect(rt.dispatchMappedHostButton(at: rt.mapWindowPoint(point), button: .primary, pressed: false,
                                            mods: .none, controlClickIsSecondary: true, at: 0.06))
        #expect(rt.state.secondary == 1 && rt.state.primary == 0)
    }

    @Test func nativeActivityContactUsesDisplayScaleWithoutLosingTelemetry() {
        let rt = application().headlessRuntime()
        rt.setViewport(Vec2(600, 600), pixelScale: 2)
        _ = rt.frame(at: 0)
        #expect(rt.inputScale() == 3)
        for (index, action) in [AndroidMotionAction.hoverMove, .down, .up].enumerated() {
            let event = AndroidMotionEvent(action: action, pointerId: 42, isMouse: true, xPx: 300, yPx: 50)
            AndroidMotionTranslator.dispatch(event, to: rt, density: rt.inputScale(), at: 0.1 * Double(index + 1))
        }
        #expect(rt.pointer() == Vec2(50, 25))
        #expect(rt.state.primary == 1)
        let down = AndroidMotionEvent(action: .down, pointerId: 22, xPx: 300, yPx: 50)
        let up = AndroidMotionEvent(action: .up, pointerId: 22, xPx: 10, yPx: 50)
        AndroidMotionTranslator.dispatch(down, to: rt, density: rt.inputScale(), at: 0.5)
        #expect(rt.touching())
        AndroidMotionTranslator.dispatch(up, to: rt, density: rt.inputScale(), at: 0.56)
        #expect(!rt.touching())
        #expect(rt.state.primary == 1)
    }

    @Test func browserEventsReachTheProjectedSurfaceOnly() throws {
        let host = WebAppHost(app: application())
        let browser = WebBrowserSession(host)
        _ = try browser.renderFrame(at: 0)
        func send(_ event: String, _ time: Double) -> Bool {
            browser.send(Data(event.utf8), at: time)
        }
        #expect(send(#"{"kind":"pointerdown","x":150,"y":25}"#, 0.01))
        #expect(send(#"{"kind":"pointerup","x":150,"y":25}"#, 0.02))
        #expect(host.runtime.state.primary == 1)
        #expect(send(#"{"kind":"pointerdown","x":150,"y":25}"#, 0.1))
        #expect(send(#"{"kind":"pointerup","x":50,"y":25}"#, 0.12))
        #expect(!send(#"{"kind":"pointermove","x":50,"y":25}"#, 0.13))
        #expect(!host.runtime.pointerCaptured)
        #expect(host.runtime.state.primary == 1)
        #expect(send(#"{"kind":"wheel","x":150,"y":75,"dx":0,"dy":60}"#, 0.2))
        #expect(!send(#"{"kind":"wheel","x":50,"y":75,"dx":0,"dy":60}"#, 0.22))
        #expect(host.runtime.state.wheels.count == 1)
        let wheel = try #require(host.runtime.state.wheels.first)
        #expect(wheel.x == 50 && wheel.y == 25)
        #expect(wheel.dy == -40)
        #expect(send(#"{"kind":"pointerdown","pointerType":"touch","pointerId":4,"x":150,"y":25}"#, 0.3))
        #expect(host.runtime.touching())
        #expect(send(#"{"kind":"pointerup","pointerType":"touch","pointerId":4,"x":50,"y":25}"#, 0.32))
        #expect(!host.runtime.touching())
        #expect(host.runtime.state.primary == 1)
    }

    @Test func safariOnlyReservesEligibleMagnifyOrRotateChains() throws {
        let app = application()
        let host = WebAppHost(app: app)
        let browser = WebBrowserSession(host)
        _ = try browser.renderFrame(at: 0)
        func claim(_ key: String?) throws -> Bool {
            if let key {
                let p = try #require(host.runtime.find(key))
                let event = #"{"kind":"gestureStart","x":\#(p.x + 100),"y":\#(p.y)}"#
                return browser.send(Data(event.utf8), at: 0.01)
            }
            return browser.send(Data(#"{"kind":"gestureStart"}"#.utf8), at: 0.01)
        }
        #expect(try !claim(nil))
        for key in ["plain", "scroller", "inert_zoom"] { #expect(try !claim(key)) }
        for key in ["zoomable", "any_zoom", "rotatable"] { #expect(try claim(key)) }
        let zoom = try #require(host.runtime.find("zoomable"))
        host.runtime.pointerMove(to: zoom, at: 0.02)
        #expect(try claim(nil))
        let plain = try #require(host.runtime.find("plain"))
        host.runtime.pointerMove(to: plain, at: 0.03)
        #expect(try !claim(nil))
        host.runtime.update(at: 0.04) { state, _ in state.modal = true }
        _ = try browser.renderFrame(at: 0.05)
        #expect(!host.runtime.hasMagnifyOrRotate(at: zoom))
        for configured in [app.webDocument(), app.fitContentHeight()] {
            let browser = WebBrowserSession(WebAppHost(app: configured))
            _ = try browser.renderFrame(at: 0)
            let event = #"{"kind":"gesture_start","x":\#(zoom.x + 100),"y":\#(zoom.y)}"#
            #expect(!browser.send(Data(event.utf8), at: 0.1))
        }
    }
}
