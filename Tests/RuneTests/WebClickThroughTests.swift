import Foundation
import Testing
@testable import Rune

@Suite("Web canvas input routing")
@MainActor
struct WebClickThroughTests {
    @Test func optInIsLocalToEachCanvas() {
        let app = App(title: "HUD", size: Vec2(100, 100), dark: false, state: ()) { _, _ in el() }
        #expect(!app.webAppConfig.clickThroughEmpty)
        #expect(!app.webAppConfig.preserveHostFocus)
        #expect(app.preserveHostFocus().webAppConfig.preserveHostFocus)
        #expect(!app.preserveHostFocus().webDocument().webAppConfig.preserveHostFocus)
        #expect(app.clickThroughEmpty().webAppConfig.clickThroughEmpty)
        #expect(!app.clickThroughEmpty().webDocument().webAppConfig.clickThroughEmpty)
        let island = WebIsland<Void>("buttons") { _, _ in el() }
        #expect(!island.webAppConfig.clickThroughEmpty)
        #expect(!island.webAppConfig.preserveHostFocus)
        #expect(island.clickThroughEmpty().preserveHostFocus().webAppConfig.preserveHostFocus)
        #expect(island.transparent(true).clickThroughEmpty().webAppConfig.clickThroughEmpty)
    }

    @Test func clipAndPruneNestedBoxes() {
        var snapshot = WebClickThrough()
        let size = Vec2(100, 50)
        snapshot.append(MotionRect(left: 5, top: 3, right: 10, bottom: 8), viewport: size)
        snapshot.append(MotionRect(left: -2, top: 2, right: 102, bottom: 53), viewport: size)
        snapshot.append(MotionRect(left: 40, top: 8, right: 42, bottom: 10), viewport: size)
        snapshot.append(MotionRect(left: 101, top: 0, right: 150, bottom: 20), viewport: size)
        snapshot.append(MotionRect(left: 0, top: .nan, right: 10, bottom: 5), viewport: size)
        #expect(snapshot.rects == [0, 2, 100, 50])
    }

    @Test func liveGeometryAndPointerCaptureOnlySendChanges() throws {
        let spec = AppSpec<Void>(title: "HUD", size: Vec2(200, 100), state: ()) { _, _ in
            el().sizeFull()
                .child(el().size(20, 15).absolute(x: 8, y: 7).onClick { _ in })
                .child(el().size(80, 20).absolute(x: 80, y: 50).bg(.white))
        }
        let host = WebAppHost(spec: spec, config: WebAppConfig(clickThroughEmpty: true), devicePixelRatio: 2)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0)
        let change = try #require(session.takeClickThrough())
        let snapshot = try #require(try JSONSerialization.jsonObject(with: change) as? [String: Any])
        #expect(snapshot["capture"] as? Bool == false)
        #expect(snapshot["rects"] as? [Int] == [8, 7, 28, 22])
        #expect(session.takeClickThrough() == nil)
        host.handlePointerDown(x: 12, y: 9, at: 1)
        let capture = try #require(session.takeClickThrough())
        let held = try #require(try JSONSerialization.jsonObject(with: capture) as? [String: Any])
        #expect(held["capture"] as? Bool == true)
        host.handlePointerUp(x: 190, y: 90, at: 2)
        #expect(session.takeClickThrough() != nil)
        #expect(WebBrowserSession(WebAppHost(spec: spec)).takeClickThrough() == nil)
    }

    @Test func shiftedPageWheelRetainsOriginalVerticalDistance() {
        let event = WebMath.browserWheel(dx: 0, dy: 1, mode: .page, mods: Mods(shift: true),
                                         isMac: false, viewport: Vec2(400, 200), time: 0.125)
        #expect(event.dx == -350 && event.dy == 0)
        #expect(event.unroutedDy == -175)
        #expect(event.page && event.notch && event.ticks == -1)
        #expect(event.time == 0.125)
        let mac = WebMath.browserWheel(dx: 0, dy: 1, mode: .pixel, mods: Mods(shift: true),
                                       isMac: true, viewport: Vec2(400, 200), time: 0.5)
        #expect(mac.dx == 0 && mac.dy == -1)
        #expect(mac.ticks == nil && mac.unroutedDy == nil)
    }

    @Test func ctrlOptionWheelScrollsEvenUnderMagnifyHandler() throws {
        struct State { var wheel = 0, pinch = 0 }
        let spec = AppSpec(title: "Events", size: Vec2(120, 80), state: State()) { _, _ in
            el().sizeFull()
                .onMagnify { state, _, _ in state.pinch += 1; return true }
                .onWheel { state, _, _ in state.wheel += 1; return true }
        }
        let host = WebAppHost(spec: spec)
        let session = WebBrowserSession(host)
        _ = try session.renderFrame(at: 0)
        let wheel = Data(#"{"kind":"wheel","x":12,"y":10,"dx":0,"dy":3,"ctrl":true,"alt":true,"isMac":true}"#.utf8)
        #expect(session.send(wheel, at: 0.1))
        #expect(host.runtime.state.wheel == 1)
        #expect(host.runtime.state.pinch == 0)
        let pinch = Data(#"{"kind":"wheel","x":12,"y":10,"dx":0,"dy":3,"ctrl":true}"#.utf8)
        #expect(session.send(pinch, at: 0.2))
        #expect(host.runtime.state.pinch == 1)
    }
}
