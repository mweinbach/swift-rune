import Testing
import RuneMotion
@testable import Rune

struct OverlayInputShapeTests {
    @Test func x11RoundsAfterScalingAndClampsNativeFields() {
        func rect(_ x: Float, _ y: Float, _ right: Float, _ bottom: Float, _ scale: Float) -> SIMD4<Int32>? {
            X11OverlayInput.rect(.init(left: x, top: y, right: right, bottom: bottom), scale: scale)
        }
        #expect(rect(10.25, 4.5, 20.25, 14.5, 2) == [20, 9, 21, 20])
        #expect(rect(-50, -20, 100_000, 100_000, 1) == [0, 0, 65_535, 65_535])
        #expect(rect(40_000, 5, .infinity, 10, 1) == [32_767, 5, 65_535, 5])
        #expect(rect(10, 10, 10, 20, 1) == nil)
        #expect(rect(0, 0, 10, 10, .nan) == nil)
        #expect(rect(.nan, 0, 10, 10, 1) == nil)
        #expect(rect(0, 0, 10, 10, -.infinity) == nil)
    }

    @Test func projectedSteadyShapeSkipsSubmissionAndFailuresRemainRetryable() {
        var shape = OverlayInputShape()
        let pixel = MotionRect(left: 1, top: 2, right: 11, bottom: 22)
        let invalid = MotionRect(left: 8, top: 8, right: 8, bottom: 12)
        let equivalent = MotionRect(left: 1.2, top: 2.1, right: 10.8, bottom: 22)
        var seen = [[SIMD4<Int32>]]()
        func accept(_ rects: [SIMD4<Int32>]) -> Bool {
            seen.append(rects)
            return true
        }
        let first = shape.apply([pixel, invalid], all: false, x11Scale: 2, submit: accept)
        #expect(first)
        let equivalentUpdate = shape.apply([invalid, equivalent], all: false, x11Scale: 2, submit: accept)
        #expect(!equivalentUpdate)
        #expect(seen == [[[2, 4, 20, 40]]])
        let failed = shape.apply([pixel], all: false, x11Scale: 1) { _ in false }
        #expect(!failed)
        #expect(shape.requiresRetry)
        let retried = shape.apply([pixel], all: false, x11Scale: 1, submit: accept)
        #expect(retried)
        #expect(!shape.requiresRetry)
        let cleared = shape.apply([], all: false, x11Scale: 1, submit: accept)
        #expect(cleared)
        let full = shape.apply([], all: true, x11Scale: 1, submit: accept)
        #expect(full)
        let stillFull = shape.apply([pixel], all: true, x11Scale: 1, submit: accept)
        #expect(!stillFull)
        let empty = shape.apply([], all: false, x11Scale: 1, submit: accept)
        #expect(empty)
        #expect(seen.count == 5)
    }
}
