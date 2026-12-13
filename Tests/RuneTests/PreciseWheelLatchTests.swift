import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Browser wheel intent across a single precise run")
struct PreciseWheelLatchTests {
    private func wheel(_ session: WebBrowserSession, dy: Int, ticks: Int, at now: Double) {
        let payload = #"{"kind":"wheel","dx":0,"dy":\#(dy),"wheelDeltaX":0,"wheelDeltaY":\#(ticks),"x":50,"y":50,"deltaMode":0}"#
        #expect(session.send(Data(payload.utf8), at: now))
    }

    @Test func aStrayWholeNotchReachesObserversAsPreciseUntilIdle() throws {
        let host = WebAppHost(app: App(title: "Strip", size: Vec2(300, 100), state: [WheelEvent]()) { _, _ in
            col().key("strip").size(300, 100).scrollX().scrollXWheel(true)
                .onWheel { state, event, _ in state.append(event); return false }
                .child(el().size(900, 100).shrink(0))
        })
        let rt = host.runtime
        let session = WebBrowserSession(host)
        _ = rt.frame(at: 0)
        wheel(session, dy: 12, ticks: -36, at: 0.01)
        _ = rt.frame(at: 0.01)
        wheel(session, dy: 100, ticks: -120, at: 0.02)
        _ = rt.frame(at: 0.02)
        try #require(rt.state.count == 2)
        #expect(rt.state.map(\.dy) == [-12, -100])
        for event in rt.state {
            #expect(event.precise && !event.notch && event.ticks == nil)
        }
        _ = rt.frame(at: 1)
        #expect(rt.scrollOffset(forKey: "strip").x == 0)
        wheel(session, dy: 100, ticks: -120, at: 1.01)
        _ = rt.frame(at: 1.01)
        let late = try #require(rt.state.last)
        #expect(!late.precise && late.notch && late.ticks == -1)
        for step in 1...60 { _ = rt.frame(at: 1.01 + Double(step) / 60) }
        #expect(abs(rt.scrollOffset(forKey: "strip").x - 100) < 0.01)
    }

    @Test func verticalPageConsumesReverseDeltaWithoutLosingItToAStrip() {
        let host = WebAppHost(app: App(title: "Page", size: Vec2(300, 300), state: ()) { _, _ in
            let strip: El<Void> = col().key("strip").size(300, 100).scrollX().scrollXWheel(true)
                .child(el().size(900, 100).shrink(0))
            return col().key("page").size(300, 300).scrollY()
                .child(col().size(300, 1000).shrink(0).child(strip))
        })
        let rt = host.runtime
        let session = WebBrowserSession(host)
        _ = rt.frame(at: 0)
        wheel(session, dy: -12, ticks: 36, at: 0.01)
        _ = rt.frame(at: 0.01)
        #expect(rt.scrollOffset(forKey: "page").y == 0)
        wheel(session, dy: 100, ticks: -120, at: 0.02)
        _ = rt.frame(at: 0.02)
        #expect(rt.scrollOffset(forKey: "strip").x == 0)
        #expect(rt.scrollOffset(forKey: "page").y == 100)
        _ = rt.frame(at: 0.25)
        #expect(rt.scrollOffset(forKey: "page").y == 100)
    }
}
