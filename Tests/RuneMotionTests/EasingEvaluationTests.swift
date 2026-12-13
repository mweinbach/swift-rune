import Testing
import RuneMotion

@Suite("Easing samples and flat segments")
struct EasingEvaluationTests {
    @Test func progressAndRetargetingUseTheSameCurve() {
        for curve in [CubicBezier.ENTER, .OVERSHOOT, .EASE_IN_OUT, CubicBezier(0.25, 0.25, 0.75, 0.75)] {
            let easing = Easing.cubicBezier(curve)
            for i in 0...100 {
                let x = Float(i) / 100
                let (value, slope) = curve.evalWithSlope(x)
                #expect(curve.eval(x) == value && curve.sample(x) == value)
                #expect(easing.eval(x) == value && easing.evalWithSlope(x).0 == value)
                #expect(curve.derivative(x) == slope && easing.evalWithSlope(x).1 == slope)
                if curve.x1 == curve.y1 && curve.x2 == curve.y2 {
                    #expect(value == x && slope == 1)
                }
            }
        }
    }

    @Test func repeatedStopsAndVerticalJumpsSelectTheRightSegment() {
        let jump = Easing.piecewise([Vec2(0, 0), Vec2(0.2, 0), Vec2(0.2, 0.5),
                                     Vec2(0.4, 0.5), Vec2(0.6, 0.5), Vec2(1, 1)])
        #expect(jump.flatSegmentEnd(0.1) == Double(Float(0.2)))
        #expect(jump.eval(0.2) == 0.5 && jump.evalWithSlope(0.2).1 == 0)
        #expect(jump.flatSegmentEnd(Double(Float(0.2))) == Double(Float(0.6)))
        #expect(jump.flatSegmentEnd(0.55) == Double(Float(0.6)))
        #expect(jump.flatSegmentEnd(Double(Float(0.6))) == nil)
        let clamped = Easing.piecewise([Vec2(0.1, 0), Vec2(0.8, 1)])
        #expect(clamped.flatSegmentEnd(0) == Double(Float(0.1)))
        #expect(clamped.flatSegmentEnd(0.9) == 1)
        let overflow = Easing.piecewise([Vec2(0.1, -.greatestFiniteMagnitude), Vec2(0.2, .greatestFiniteMagnitude)])
        #expect(overflow.flatSegmentEnd(0) == nil)
        for x in [Double.nan, .infinity, -1, 1] {
            #expect(clamped.flatSegmentEnd(x) == nil)
        }
    }
}
