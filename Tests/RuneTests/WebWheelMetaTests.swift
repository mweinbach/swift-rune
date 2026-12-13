import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Browser wheel tick detection")
struct WebWheelMetaTests {
    private func event(_ dx: Float, _ dy: Float, _ x: Float?, _ y: Float?,
                       mods: Mods = .none, mac: Bool = false, scale: Float = 1) -> WheelEvent {
        WebMath.browserWheel(dx: dx, dy: dy, mode: .pixel, mods: mods, isMac: mac,
                             viewport: Vec2(200, 200), time: 0, wheelDeltaX: x, wheelDeltaY: y, scale: scale)
    }

    @Test func chromeZoomSafariAndCoalescedMouseTicksKeepCSSDistance() {
        for delta: Float in [100, 66.67, 33.33, 200, 10, 53] {
            let wheel = event(0, delta, nil, -120, mac: delta == 10 || delta == 53)
            #expect(wheel.notch && !wheel.precise)
            #expect(wheel.ticks == -1 && wheel.dy == -delta)
        }
        let coalesced = event(0, -200, 0, 240)
        #expect(coalesced.notch && coalesced.ticks == nil)
        #expect(event(0, 80, nil, -96, scale: 1.25).ticks == -1)
        #expect(event(100, 0, -120, nil).ticks == 0)
        #expect(event(0, 100, nil, -120, mods: Mods(ctrl: true)).precise)
        #expect(event(0, 100, nil, -120, mods: Mods(ctrl: true, alt: true)).notch)
        let shifted = event(0, 100, 0, -120, mods: Mods(shift: true))
        #expect(shifted.dx == -100 && shifted.dy == 0 && shifted.unroutedDy == -100)
        #expect(shifted.ticks == -1)
    }

    @Test func trackpadAndAmbiguousLegacyAxesStayPrecise() {
        let events = [
            event(0, 40, 0, -120), event(0, 80, 0, -240), event(0, -40.1, 0, 120),
            event(0, 100, nil, nil), event(0, 100, nil, -119.9), event(0, 100, 0, -121),
            event(0, 100, 0, .infinity), event(0, 100, .nan, -120),
            event(0, 100, 120, -120), event(0, 100, -120, nil), event(0.001, 100, 0, -120),
            event(100, 100, -120, -120), event(100, 0, nil, -120), event(0, 0, 0, 120),
        ]
        for wheel in events { #expect(wheel.precise && !wheel.notch && wheel.ticks == nil) }
    }

    @Test func notchesGlideAndRetargetWhileTrackpadIsImmediate() throws {
        func fixture(_ glide: Bool = true, reduced: Bool = false) -> (Runtime<Int>, WebBrowserSession) {
            let app = App(title: "Wheel", size: Vec2(200, 200), state: 0) { _, _ in
                col().key("board").sizeFull().scrollY()
                    .child(el().size(200, 1800).shrink(0))
            }.wheelGlide(glide)
            let host = WebAppHost(app: app)
            host.runtime.reducedMotion = reduced
            let session = WebBrowserSession(host)
            _ = host.runtime.frame(at: 0)
            return (host.runtime, session)
        }
        func wheel(_ session: WebBrowserSession, _ dy: Int, legacy: Int = -120, scale: Double = 1, at time: Double) {
            let payload = #"{"kind":"wheel","dx":0,"dy":\#(dy),"wheelDeltaY":\#(legacy),"scale":\#(scale),"x":80,"y":80,"deltaMode":0}"#
            #expect(session.send(Data(payload.utf8), at: time))
        }
        let (runtime, session) = fixture()
        wheel(session, 100, at: 0.01)
        _ = runtime.frame(at: 0.01)
        #expect(runtime.scrollOffset(forKey: "board").y == 0)
        _ = runtime.frame(at: 0.026)
        let mid = runtime.scrollOffset(forKey: "board").y
        #expect(mid > 0 && mid < 100)
        wheel(session, 80, legacy: -96, scale: 1.25, at: 0.027)
        for i in 2...62 { _ = runtime.frame(at: 0.01 + Double(i) / 60) }
        #expect(abs(runtime.scrollOffset(forKey: "board").y - 180) < 0.01)
        // A zoomed discrete event can be identical to a trackpad sample.
        // The first precise sample cancels easing until the run is over.
        let (zoomed, browser) = fixture()
        wheel(browser, 50, legacy: -60, scale: 2, at: 0.01)
        _ = zoomed.frame(at: 0.01)
        #expect(zoomed.scrollOffset(forKey: "board").y == 0)
        _ = zoomed.frame(at: 0.026)
        let moving = zoomed.scrollOffset(forKey: "board").y
        #expect(moving > 0 && moving < 50)
        wheel(browser, 25, legacy: -30, scale: 2, at: 0.027)
        _ = zoomed.frame(at: 0.027)
        let after = zoomed.scrollOffset(forKey: "board").y
        wheel(browser, 50, legacy: -60, scale: 2, at: 0.028)
        _ = zoomed.frame(at: 0.028)
        #expect(abs(zoomed.scrollOffset(forKey: "board").y - after - 50) < 0.01)

        for (glide, reduced, dy) in [(false, false, 100), (true, true, 100), (true, false, 40)] {
            let (rt, s) = fixture(glide, reduced: reduced)
            wheel(s, dy, at: 0.01)
            _ = rt.frame(at: 0.01)
            #expect(abs(rt.scrollOffset(forKey: "board").y - Float(dy)) < 0.01)
        }
    }
}

extension WebWheelMetaTests {
    @Test func zoomAndScaleOnlyExposeUniqueNotchCounts() {
        let zooms: [Double] = [
            0.25, 0.30, 0.33, 1 / 3, 0.5, 0.67, 2 / 3, 0.75, 0.8, 0.9, 1, 1.1, 1.2,
            1.25, 1.33, 4 / 3, 1.4, 1.5, 1.6, 1.75, 2, 2.25, 2.5, 3, 4, 5,
        ]
        for zoom in zooms {
            for k in 1...6 {
                let dy = Float(100 * Double(k) / zoom)
                let legacy = -Float((120 * Double(k) / zoom).rounded(.towardZero))
                func verify(_ result: WheelEvent, _ scale: Float) {
                    #expect(result.notch && !result.precise, "zoom \(zoom), scale \(scale), k \(k)")
                    #expect(result.ticks == nil || result.ticks == -Float(k))
                }
                for quarter in 4...20 {
                    let scale = Float(Double(quarter) * 0.25 * zoom)
                    let wheel = event(0, dy, 0, legacy, scale: scale)
                    verify(wheel, scale)
                    if quarter == 4, k == 1 { #expect(wheel.ticks == -1) }
                }
                for factor in 1...3 {
                    let scale = Float(Double(factor) * zoom)
                    verify(event(0, dy, 0, legacy, mac: true, scale: scale), scale)
                    verify(event(0, 10 * Float(k), 0, -120 * Float(k), mac: true, scale: scale), scale)
                }
            }
        }
        #expect(event(0, 100 / 1.15, 0, -104, scale: 1.15).ticks == -1)
        #expect(event(0, 125, 0, -149, scale: 0.8).ticks == -1)
        #expect(event(0, 125, 0, -150, scale: 0.8).ticks == -1)
        #expect(event(100 / 1.4, 0, -85, 0, mods: Mods(shift: true), scale: 1.4).ticks == 0)
        #expect(event(0, -100 / 1.4, 0, 85, scale: 1.75).ticks == 1)
        for scale: Float in [2.8, 3.85] {
            let compound = event(0, 100 / 1.4, 0, -85, scale: scale)
            #expect(compound.notch && compound.ticks == nil)
        }
    }

    @Test func zoomedTrackpadAndInvalidEventsNeverStartEasing() {
        let cases: [(Float, Float, Float)] = [
            (0.5, -60, 1), (0.5, -60, 2), (0.5, -120, 1), (2.5, -120, 1),
            (33.33, -40, 1), (40, -48, 1), (66.67, -80, 1), (80, -96, 1),
            (33.33, -40, 2), (40, -48, 2), (66.67, -80, 2), (80, -96, 2),
            (50, -60, 1), (50, -60, 1.25), (50, -60, 1.4), (50, -60, 1.5), (50, -60, 1.75),
            (12.5, -15, 2), (25, -30, 2), (30, -60, 2), (15, -60, 2), (60, -120, 1), (80, -120, 1),
            (48, -120, 1), (40 / 1.4, -85, 1.4), (40.3, -120, 1), (100, 120, 1), (100 / 1.4, -85.4, 1.4),
            (100, -120, 0), (100, -120, .nan), (100, -120, .infinity), (100, -120, -1),
        ]
        for (dy, legacy, scale) in cases {
            let result = event(0, dy, 0, legacy, scale: scale)
            #expect(result.precise && !result.notch && result.ticks == nil && result.dy == -dy)
            guard scale.isFinite && scale > 0 else { continue }

            // Start each sample in a fresh run. A preceding precise event would
            // otherwise mask a false positive by latching the whole gesture.
            let host = WebAppHost(app: App(title: "Wheel", size: Vec2(200, 200), state: ()) { _, _ in
                col().key("board").sizeFull().scrollY().child(el().size(200, 1800).shrink(0))
            }.wheelGlide(true))
            let runtime = host.runtime
            _ = runtime.frame(at: 0)
            runtime.wheelFromWindow(result, at: Vec2(80, 80), now: 0.01)
            #expect(abs(runtime.scrollOffset(forKey: "board").y - dy) < 0.01)
            #expect(!runtime.hasActiveWheelGlides)
            _ = runtime.frame(at: 0.026)
            #expect(abs(runtime.scrollOffset(forKey: "board").y - dy) < 0.01)
        }
    }
}

extension WebWheelMetaTests {
    @Test func safariGesturesKeepIndependentPhasesAndEndBothOnCancellation() {
        struct Model {
            var zoom: [MagnifyEvent] = []
            var rotation: [RotateEvent] = []
        }
        let app = AppSpec(size: Vec2(200, 200), state: Model()) { _, _ in
            el().sizeFull()
                .onMagnify { model, event, _ in model.zoom.append(event); return true }
                .onRotate { model, event, _ in model.rotation.append(event); return true }
        }
        let host = WebAppHost(spec: app)
        let session = WebBrowserSession(host)
        _ = host.runtime.frame(at: 0)
        func send(_ json: String) -> Bool { session.send(Data(json.utf8), at: 0.1) }
        #expect(send(#"{"kind":"gestureStart","x":50,"y":70}"#))
        #expect(send(#"{"kind":"gesture","phase":"began","x":50,"y":70}"#))
        #expect(send(#"{"kind":"gesture","phase":"changed","scaleDelta":0.5}"#))
        #expect(send(#"{"kind":"gesture","phase":"changed","rotationDegrees":-10}"#))
        #expect(!send(#"{"kind":"gesture","phase":"changed"}"#))
        #expect(!send(#"{"kind":"gesture","phase":"invalid","scaleDelta":1}"#))
        #expect(send(#"{"kind":"gesture","phase":"ended","cancelled":true}"#))
        let model = host.runtime.state
        #expect(model.zoom.map(\.delta) == [0, 0.5, 0])
        #expect(model.rotation.map(\.degrees) == [0, -10, 0])
        #expect(model.zoom.map(\.phase) == [.began, .changed, .ended])
        #expect(model.rotation.map(\.phase) == [.began, .changed, .ended])
        #expect(model.zoom.last?.cancelled == true && model.rotation.last?.cancelled == true)
        #expect(model.zoom.allSatisfy { $0.x == 50 && $0.y == 70 })
    }
}
