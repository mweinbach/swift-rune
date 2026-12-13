import RuneMotion
import Testing
@testable import Rune

@Suite("Streaming row pacing and fold landing")
struct StreamingGrowthPaceTests {
    private let spring = Spring(duration: 0.18, bounce: 0)
    private var fullLine: StreamEdge {
        var edge = StreamEdge.feather
        edge.shrink = 240
        edge.lineLag = false
        edge.trail = 18
        edge.accel = 1100
        return edge
    }

    private func advance(_ track: inout GrowTrack, _ edge: StreamEdge = .feather, superseded: Bool = false) {
        for step in GrowthSteps(duration: 1.0 / 120.0) {
            track.step(by: step, spring: Growth.spring, edge: edge, carryingTail: superseded, superseded: superseded)
        }
    }

    private func fold(_ h: Float, _ target: Float, _ limit: Float = 900) -> GrowTrack {
        var t = GrowTrack.settled(h)
        t.setKind(streaming: false, whole: false, glide: (FoldGlide(spring: spring), limit))
        t.retarget(target)
        return t
    }

    @Test func pinnedRideFillsSpareRoomBeforeLifting() {
        var short = fold(40, 460)
        short.rideUpWithin(600, sweep: 320, spare: 420)
        #expect(short.stopAt == 460)
        for h: Float in [40, 200, 459, 460] {
            short.h = h
            #expect(short.currentLift() == 0)
        }
        var tall = fold(40, 1040)
        tall.rideUpWithin(1200, sweep: 320, spare: 200)
        #expect(tall.stopAt == 560)
        for h: Float in [40, 140, 240] {
            tall.h = h
            #expect(tall.currentLift() == 0)
        }
        tall.h = 400
        #expect(abs(tall.currentLift() - 240) < 1e-3)
        tall.h = 560
        #expect(abs(tall.currentLift() - 480) < 1e-3)
        var a = fold(640, 120)
        _ = a.hideAbove(100)
        a.retarget(640)
        var b = a
        a.rideUp(300)
        b.rideUpWithin(300, sweep: .infinity, spare: 250)
        #expect(a.stopAt == b.stopAt)
        #expect(abs(a.currentLift() - b.currentLift()) < 1e-4)
    }

    @Test func tallFoldHandsOffWithoutAScreenVelocityJump() {
        var short = fold(54, 300, .infinity)
        short.rideUpWithin(300, sweep: 320, spare: 100)
        #expect(!short.hasLift)
        var t = fold(54, 7028, .infinity)
        t.rideUpWithin(7028, sweep: 110)
        #expect(t.currentLift() == 0)
        #expect(t.hasLift)
        var previous = t.h + t.currentLift()
        var previousStep: Float = 0
        var landed = false
        for _ in 0..<120 {
            if !t.moving { break }
            let staged = t.isStaged
            advance(&t)
            let shift = t.h + t.currentLift()
            let delta = shift - previous
            #expect(delta >= -1e-3)
            if staged && !t.isStaged {
                landed = true
                #expect(abs(delta - previousStep) < 1.5)
            }
            previousStep = delta
            previous = shift
        }
        #expect(landed)
        #expect(!t.isStaged && !t.moving && !t.hasLift)
        #expect(t.h == 7028)
        #expect(abs(t.restore - 6864) < 2)
    }

    @Test func onScreenRidesClearTheirStage() {
        for withFold in [false, true] {
            var track = withFold ? fold(54, 201, .infinity) : GrowTrack.settled(54)
            track.retarget(201)
            track.rideUpWithin(201, sweep: 320, spare: 100)
            #expect(track.isStaged)
            for _ in 0..<240 where track.moving { advance(&track) }
            #expect(!track.moving && !track.isStaged)
            #expect(abs(track.h - 201) <= 1e-4)
            #expect(track.v == 0 && track.currentLift() == 0)
        }
    }

    @Test func trailingCushionKeepsFeatherAndLandingContinuous() {
        var t = GrowTrack.settled(48)
        t.setKind(streaming: true, whole: false, glide: nil)
        var prev: Float = 0
        var maxChange: Float = 0
        var masks: [Float] = []
        for wrap in 1...8 {
            t.retarget(48 + Float(wrap) * 22.4)
            for frame in 0..<14 {
                let h = t.h
                advance(&t, fullLine)
                let speed = (t.h - h) * 120
                if wrap >= 2 { #expect(speed >= 1) }
                if t.h - 48 >= 24 { masks.append(t.mask) }
                if wrap > 1 || frame > 0 { maxChange = max(maxChange, abs(speed - prev)) }
                prev = speed
            }
        }
        #expect(maxChange < 10)
        #expect((masks.min() ?? 0) >= 14)
        t.setKind(streaming: false, whole: false, glide: nil)
        var followed = t
        let ending = prev
        var frames = 0
        for _ in 0..<120 {
            if !t.moving { break }
            let h = t.h
            advance(&t, fullLine)
            let speed = (t.h - h) * 120
            #expect(!t.superseded)
            #expect(speed <= ending + 12)
            #expect(abs(speed - prev) < 24)
            prev = speed
            frames += 1
        }
        #expect(!t.moving && abs(t.h - t.target) < 1e-3 && t.mask == 0)
        var fasterFrames = 0
        for _ in 0..<120 {
            if !followed.moving { break }
            advance(&followed, fullLine, superseded: true)
            if followed.moving { #expect(followed.superseded) }
            fasterFrames += 1
        }
        #expect(!followed.moving && !followed.superseded && abs(followed.h - followed.target) < 1e-3)
        #expect(fasterFrames < frames)
    }

    @Test func pausedSingleLineRevealsPromptly() {
        var automatic = fullLine
        automatic.accel = 0
        automatic.trail = 0
        for edge in [.feather, fullLine, automatic] {
            for target: Float in [18, 19, 20] {
                var t = GrowTrack.settled(0)
                t.setKind(streaming: true, whole: false, glide: nil)
                t.retarget(target)
                var settled: Int?
                for frame in 1...120 {
                    advance(&t, edge)
                    #expect(t.h <= target + 1e-4)
                    if frame == 36 { #expect(t.h >= target * 0.90) }
                    if !t.moving && settled == nil { settled = frame }
                }
                #expect((settled ?? 121) <= 66)
                #expect(t.h == target && t.mask == 0)
            }
        }
    }

    @Test func continuousSpeedAtTheCushionBoundary() {
        func speed(_ remaining: Float, rate: Float) -> Float {
            var t = GrowTrack.settled(0)
            t.setKind(streaming: true, whole: false, glide: nil)
            t.target = 1000
            for _ in 0..<240 {
                t.rate = rate
                t.rawRate = rate
                t.h = 1000 - remaining
                t.step(by: Growth.substep, spring: Growth.spring, edge: .feather, carryingTail: false)
            }
            return t.v
        }
        for rate: Float in [45, 60, 90, 100] {
            var remaining: Float = 0.1
            var prev = speed(remaining, rate: rate)
            while remaining < 40 {
                remaining += 0.1
                let next = speed(remaining, rate: rate)
                #expect(next >= prev - 0.3)
                #expect(next - prev < 3)
                prev = next
            }
            #expect(prev > rate)
        }
    }
}
