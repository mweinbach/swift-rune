import Foundation
import Testing
@testable import Rune

@Suite("Pointer drag sequence parity", .serialized)
struct PointerDragSequenceTests {
    private struct Model {
        var drags: [Drag] = []
        var presses = 0
        var plain = 0
        var events: [String] = []
        var offer = false
    }

    private let origin = Vec2(10, 10)

    private func runtime(_ native: Bool = false) -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 200)) { _, _ in
            let card: El<Model> = el().key("pill").size(100, 40)
                .onDrag { value, sample, _ in value.drags.append(sample) }
                .onClick { $0.presses += 1 }
            return col().sizeFull().child(card)
                .child(el().key("plain").size(100, 40).onClick { $0.plain += 1 })
        }
        paint(rt, native, 0)
        return rt
    }

    private func paint(_ rt: Runtime<Model>, _ native: Bool, _ time: Double) {
        if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
    }

    @Test(arguments: [false, true])
    func movingTheWindowPreservesScreenTravel(_ native: Bool) throws {
        let rt = runtime(native)
        rt.pointerMove(to: origin, at: 0.01)
        rt.pointerDown(at: origin, at: 0.02)
        rt.pointerMove(to: Vec2(40, 14), at: 0.03)
        rt.windowMoved(dx: 30, dy: 4)
        rt.pointerMove(to: Vec2(15, 10), at: 0.04)
        rt.pointerUp(at: Vec2(15, 10), at: 0.05)
        paint(rt, native, 0.06)
        let last = try #require(rt.state.drags.last)
        #expect(last.delta == Vec2(35, 4))
        #expect(rt.state.drags.contains { $0.delta == Vec2(30, 4) })
    }

    @Test(arguments: [false, true])
    func lostReleaseTakesItsOwnPointAndDoesNotConsumeTheNextPress(_ native: Bool) throws {
        let rt = runtime(native)
        rt.pointerDown(at: origin, at: 0.01)
        rt.pointerMove(to: Vec2(40, 10), at: 0.02)
        rt.pointerReleaseLost(at: Vec2(60, 10), at: 0.03)
        #expect(!rt.pointerCaptured)
        #expect(rt.pointer() == Vec2(60, 10))
        let end = try #require(rt.state.drags.last)
        #expect(end.phase == .up && end.cancelled() && end.local.x == 60)
        rt.pointerUp(at: Vec2(60, 10), at: 0.04)
        paint(rt, native, 0.05)
        #expect(rt.state.presses == 0)
        #expect(rt.state.drags.filter { $0.phase == .up }.count == 1)
        rt.pointerDown(at: origin, at: 0.06)
        rt.pointerReleaseLost(at: Vec2(20, 10), at: 0.07)
        rt.pointerDown(at: origin, at: 0.08)
        paint(rt, native, 0.09)
        #expect(rt.pointerCaptured)
        rt.pointerUp(at: origin, at: 0.1)
        paint(rt, native, 0.11)
        #expect(rt.state.drags.filter { $0.phase == .up }.map { $0.cancelled() } == [true, true, false])
    }

    @Test func lostReleaseOnAPlainPressStillClicks() {
        let rt = runtime()
        rt.pointerDown(at: Vec2(20, 50), at: 0)
        rt.pointerReleaseLost(at: Vec2(20, 50), at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(!rt.pointerCaptured)
        #expect(rt.state.plain == 1)
    }

    @Test func onlyMovingBeyondSlopEndsTheClickRunOnCaptureLoss() throws {
        let examples: [(Float?, Float, Int)] = [
            (40, 40, 1), (40, 10, 1), (nil, 40, 1), (nil, 12, 2), (nil, 10, 2),
        ]
        for (seen, release, count) in examples {
            let rt = runtime()
            rt.pointerDown(at: origin, at: 0)
            if let seen { rt.pointerMove(to: Vec2(seen, 10), at: 0.01) }
            rt.pointerReleaseLost(at: Vec2(release, 10), at: 0.02)
            rt.pointerDown(at: origin, at: 0.03)
            _ = rt.frame(at: 0.04)
            let press = try #require(rt.state.drags.last)
            #expect(press.phase == .down && press.clicks == count)
        }
    }

    @Test func nativeEscapeWithLogicalFallbackEndsDragOnceAndKeepsStationaryClicks() throws {
        let rt = runtime()
        rt.pointerDown(at: origin, at: 0)
        _ = rt.physicalKeyInput(physical: .escape, key: .escape, at: 0.01)
        rt.pointerUp(at: origin, at: 0.02)
        rt.pointerDown(at: origin, at: 0.03)
        _ = rt.frame(at: 0.04)
        let press = try #require(rt.state.drags.last)
        #expect(press.phase == .down && press.clicks == 2)
        let ups = rt.state.drags.filter { $0.phase == .up }
        #expect(ups.count == 1)
        #expect(ups.first?.cancelled() == true)
    }

    @Test func dragSlopCancelsClicksEvenAfterReturningButDoesNotAffectPlainButtons() {
        let rt = runtime()
        func press(_ y: Float, move: Float, end: Float, at t: Double) {
            rt.pointerDown(at: Vec2(10, y), at: t)
            rt.pointerMove(to: Vec2(move, y), at: t + 0.01)
            rt.pointerUp(at: Vec2(end, y), at: t + 0.02)
            _ = rt.frame(at: t + 0.03)
        }
        press(10, move: 40, end: 10, at: 0)
        #expect(rt.state.presses == 0)
        press(10, move: 15, end: 15, at: 0.1)
        #expect(rt.state.presses == 0)
        press(10, move: 12, end: 12, at: 0.2)
        #expect(rt.state.presses == 1)
        press(10, move: 14, end: 14, at: 0.3)
        #expect(rt.state.presses == 2)
        press(50, move: 90, end: 90, at: 0.4)
        #expect(rt.state.plain == 1)
    }
}
