import Foundation
import Testing
@testable import Rune

@Suite("Browser pointer telemetry")
@MainActor
struct WebPointerTelemetryTests {
    @Test func telemetryLanes() throws {
        let raw: [Double?] = [2, 88.4, 2, 105, -110, -25, 10, 16, -2, 3]
        let sample = try #require(WebMath.decodeWebPointerTelemetry(raw, zoom: 2))
        #expect(sample.id == 88 && sample.kind == .pen)
        #expect(sample.metrics == PointerMetrics(pressure: 1, tiltX: 90, tiltY: -90, twist: 335,
                                                  contactSize: Vec2(5, 8), tangentialPressure: -1,
                                                  eraser: true, barrel: true))
        var touch = raw
        touch[0] = 1
        touch[1] = -3
        let finger = try #require(WebMath.decodeWebPointerTelemetry(touch, zoom: .nan))
        #expect(finger.id == 0 && finger.kind == .touch)
        #expect(finger.metrics == PointerMetrics(pressure: 1, contactSize: Vec2(10, 16), eraser: true))
        touch[0] = 0
        touch[1] = 1e100
        #expect(WebMath.decodeWebPointerTelemetry(touch, zoom: 1) == .init(id: UInt64.max))
        var missing: [Double?] = [1, 6, nil, nil, nil, nil, 0, 1, nil, 0]
        #expect(WebMath.decodeWebPointerTelemetry(missing, zoom: 1) == .touch(6))
        missing[0] = 2
        #expect(WebMath.decodeWebPointerTelemetry(missing, zoom: 1) == .pen(6, PointerMetrics()))
        missing[0] = .nan
        #expect(WebMath.decodeWebPointerTelemetry(missing, zoom: 1) == nil)
        #expect(WebMath.decodeWebPointerTelemetry([], zoom: 1) == nil)
    }

    @Test func dispatchAndLostCapture() throws {
        let app = AppSpec<[Drag]>(title: "Stylus", size: Vec2(150, 100), state: []) { _, _ in
            el().size(150, 100).onDrag { state, drag, _ in state.append(drag) }
        }
        let host = WebAppHost(spec: app)
        let session = WebBrowserSession(host)
        _ = try session.frame(at: 0)
        func send(_ kind: String, _ pressure: Double, at now: Double, lost: Bool = false) throws {
            let event: [String: Any] = [
                "kind": kind, "pointerType": "pen", "pointerId": 77, "x": 35, "y": 45,
                "lostCapture": lost, "telemetry": [2, 77, pressure, 45, -6, 345, 5, 4, NSNull(), 1] as [Any]
            ]
            let data = try JSONSerialization.data(withJSONObject: event)
            #expect(session.send(data, at: now))
        }
        try send("pointerdown", 0.1, at: 0.1)
        try send("pointermove", 0.7, at: 0.2)
        try send("pointercancel", 0, at: 0.3, lost: true)
        #expect(host.runtime.state.map(\.phase) == [.down, .move, .up])
        #expect(host.runtime.state.map { $0.metrics?.pressure } == [0.1, 0.7, 0.7])
        #expect(host.runtime.state.allSatisfy { $0.pointerId == 77 && $0.pointerKind == .pen && !$0.touch })
        #expect(host.runtime.state.last?.metrics?.eraser == true)
        #expect(host.runtime.state.last?.isCancelled == true)
        #expect(!host.runtime.pointerCaptured)
    }
}
