import Foundation
import Testing
@testable import Rune
import RuneMotion

@Suite("Two-finger canvas thresholds and anchors")
struct TwoFingerGestureTests {
    private let a = Vec2(100, 150)
    private let b = Vec2(200, 150)

    private func ratio(_ next: Float, _ previous: Float) -> TwoFingerGesture.Delta {
        .pinch(next / previous - 1)
    }

    private func gesture(_ a: Vec2, _ b: Vec2, pan: Bool = true, pinch: Bool = true,
                         rotate: Bool = true) -> TwoFingerGesture {
        let first = TouchPoint(id: 2, pos: a, startPos: a, time: 0)
        let second = TouchPoint(id: 1, pos: b, startPos: b, time: 0)
        return TwoFingerGesture(first, second, wheel: pan, magnify: pinch, twist: rotate)
    }

    @Test func thresholdsAreStrictAndPinchSubtractsSpanSlop() throws {
        var tf = gesture(a, b, pan: false)
        #expect(tf.move(a, Vec2(216, 150)).isEmpty)
        let samples = tf.move(a, Vec2(226, 150))
        try #require(samples.count == 2)
        #expect(samples[0].phase == .began && samples[0].point == Vec2(163, 150))
        #expect(samples[0].hit == Vec2(150, 150))
        #expect(samples[1].phase == .changed && samples[1].hit == Vec2(163, 150))
        #expect(samples.map(\.delta) == [.pinch(0), ratio(126, 116)])
        #expect(tf.move(Vec2(0, 150), Vec2(226, 150)).map(\.delta) == [ratio(226, 126)])
        let ended = tf.end(lifted: Vec2(226, 150), remaining: Vec2(0, 150), cancelled: false)
        #expect(ended.map(\.phase) == [.ended])
        #expect(ended.first?.point == Vec2(113, 150))
        var inward = gesture(a, b, pan: false)
        #expect(inward.move(a, Vec2(180, 150)).last?.delta == ratio(80, 84))
        #expect(inward.move(a, a).first?.delta == ratio(16, 80))
        #expect(inward.move(a, b).first?.delta == ratio(100, 16))
    }

    @Test func panRunsBeforeScaleAndStaysActiveWithSmallDeltas() {
        var tf = gesture(a, b)
        let sample = tf.move(a, Vec2(240, 150))
        #expect(sample.map(\.delta) == [.pan(.zero), .pan(Vec2(12, 0)), .pinch(0), ratio(140, 116)])
        #expect(sample.map(\.phase) == [.began, .changed, .began, .changed])
        let next = tf.move(Vec2(101, 150), Vec2(241, 150))
        #expect(next.map(\.delta) == [.pan(Vec2(1, 0)), .pinch(0)])
        let end = tf.end(cancelled: true)
        #expect(end.map(\.delta) == [.pan(.zero), .pinch(0)])
        #expect(end.allSatisfy { $0.cancelled && $0.phase == .ended && $0.point == Vec2(171, 150) })
    }

    @Test func pinchStartsPanBeforeSmallCentroidMovement() {
        var tf = gesture(a, b)
        let sample = tf.move(Vec2(90, 150), Vec2(211, 150))
        #expect(sample.map(\.delta) == [.pan(.zero), .pinch(0), ratio(121, 116)])
        #expect(tf.move(Vec2(91, 150), Vec2(212, 150)).first?.delta == .pan(Vec2(1, 0)))
    }

    @Test func twoFingerTwistWrapsAndDefersTheFirstEightDegrees() {
        func at(_ degrees: Float) -> Vec2 {
            let radians = degrees * (.pi / 180)
            return Vec2(100 * cosf(radians), -100 * sinf(radians))
        }
        var tf = gesture(.zero, at(175), pan: false, pinch: false)
        #expect(tf.move(.zero, at(-179)).isEmpty)
        let sample = tf.move(.zero, at(-172))
        #expect(sample.map(\.phase) == [.began, .changed])
        guard case .rotate(let degrees) = sample.last?.delta else {
            Issue.record("Missing rotation"); return
        }
        #expect(abs(degrees - 5) < 0.001)
        #expect(tf.move(.zero, .zero).isEmpty)
        guard case .rotate(let back) = tf.move(.zero, at(174)).last?.delta else {
            Issue.record("Missing reverse rotation"); return
        }
        #expect(abs(back + 14) < 0.001)
        var coincident = gesture(.zero, .zero, pan: false, pinch: false)
        #expect(coincident.move(.zero, at(-40)).isEmpty)
        #expect(coincident.move(.zero, at(-45)).isEmpty)
        #expect(coincident.end(cancelled: false).isEmpty)
    }

    @Test func disabledChannelsStaySilentAndNonfiniteCoordinatesNeverLeak() {
        var disabled = gesture(a, b, pan: false, pinch: false, rotate: false)
        #expect(disabled.move(.zero, Vec2(200, 200)).isEmpty)
        #expect(disabled.end(cancelled: true).isEmpty)
        var tf = gesture(a, b)
        #expect(tf.move(a, Vec2(.infinity, .nan)).isEmpty)
        let sample = tf.move(a, Vec2(230, 140))
        #expect(!sample.isEmpty)
        #expect(tf.end(lifted: Vec2(.nan, .nan), remaining: a, cancelled: false)
            .allSatisfy { $0.point == Vec2(165, 145) })
    }
}
