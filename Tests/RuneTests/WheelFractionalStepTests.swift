import Testing
@testable import Rune

@Suite("Continuous wheel samples and final device-pixel landings")
struct WheelFractionalStepTests {
    @Test(arguments: [1.0, 1.25, 2.0])
    func preserveTheContinuousEaseUntilItLands(scale: Double) {
        var curve = WheelEase(from: 7, to: 120.31, scale: scale)
        var offset = 7.0
        var fractional = 0
        for _ in 0..<120 {
            offset = curve.sampledOffset(from: offset, limit: 180, scale: scale,
                                         dt: 1 / 240, catchUp: false)
            if curve.isDone { break }
            #expect(offset == curve.value)
            if (offset * scale).rounded() != offset * scale { fractional += 1 }
        }
        #expect(fractional > 12)
        #expect(curve.isDone)
        #expect(offset == WheelEase.onGridOrEnd(120.31, max: 180, scale: scale))
    }

    @Test func bottomLandingUsesTheLastSixtyFourthOfAPixel() {
        let end = 201.25
        let scale = 1.5
        var curve = WheelEase(from: 42, to: end, scale: scale)
        curve.aimedAtEnd(true)
        var offset = 42.0
        var inFinalPixel = false
        var arrived = false
        for _ in 0..<480 {
            offset = curve.sampledOffset(from: offset, limit: end, scale: scale,
                                         followsBottom: true, dt: 1 / 1200, catchUp: false)
            let remaining = (end - curve.value) * scale
            if remaining <= 1.0 / 64 {
                #expect(offset == end)
                arrived = true
                break
            }
            if remaining < 1 {
                #expect(offset == curve.value)
                #expect(offset != end)
                inFinalPixel = true
            }
        }
        #expect(inFinalPixel && arrived)
    }
}
