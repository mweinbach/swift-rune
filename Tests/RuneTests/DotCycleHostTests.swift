import Foundation
import Testing
import RuneMotion
@testable import Rune
#if os(macOS)
import AppKit
import QuartzCore
#endif

@Suite("Native dot-cycle presentation")
@MainActor
struct DotCycleHostTests {
    @Test func phaseSharesAnEpochWithOnePeriodOfLeadIn() {
        let epoch: Double = 1000
        let period = 1.8
        for (clock, phase) in [(0.0, 0.0), (0, 0.25), (0, 0.999), (5, 0.25), (12.34, 0.75)] {
            let now = epoch + clock
            let begin = HostDotCycleDraw.phaseBeginTime(epoch: epoch, mediaNow: now, period: period, phase: phase)
            #expect(begin <= now - period + 1e-12)
            let value = (now - begin) / period - (clock / period - phase)
            #expect(abs(value.rounded() - value) < 1e-10)
        }
    }

    @Test func syncRequestsRespectMaterialsResizeAndWindowMotion() {
        var flags = PresentSyncFlag()
        let first = flags.setDotCycles(true)
        #expect(first == true && flags.isSynced)
        let second = flags.setMaterials(true)
        #expect(second == nil)
        let fallback = flags.setDotCycles(false)
        #expect(fallback == nil && flags.isSynced)
        _ = flags.setMoving(true)
        _ = flags.setMaterials(false)
        _ = flags.setLive(true)
        _ = flags.setMoving(false)
        _ = flags.setDotCycles(true)
        _ = flags.setLive(false)
        let released = flags.setDotCycles(false)
        #expect(released == false && !flags.isSynced)
    }

    #if os(macOS)
    @Test func layerIdentityAndAnimationSurviveMovementAndFailedSubmission() throws {
        let base = Cycle(period: 1.8, phase: 0.25, stops: [(0.2, 0.5), (0.8, 1)])
        let spec = DotCycle(view: 16, color: .white, dots: [
            DotCycleDot(x: 1, y: 1, size: 2, radius: 0.48, still: 0.5, cycle: base),
            DotCycleDot(x: 7, y: 7, size: 2, radius: 0.48, still: 0.64)
        ])
        for flipped in [false, true] {
            let metal = CAMetalLayer()
            metal.frame = CGRect(x: 0, y: 0, width: 300, height: 160)
            metal.contentsScale = 2
            metal.isGeometryFlipped = flipped
            let layers = DotCycleLayers()
            var draw = HostDotCycleDraw(
                id: NodeId(82), rect: SIMD4(24, 40, 32, 32), clip: SIMD4(24, 42, 32, 20),
                opacity: 1, continuous: true, mirrorX: false, spec: spec)
            let submitted = layers.present([draw], in: metal, at: 0, synchronized: false) { $0 }
            #expect(submitted == true && !metal.presentsWithTransaction)
            let host = try #require(metal.sublayers?.first)
            let clip = try #require(host.sublayers?.first)
            let body = try #require(clip.sublayers?.first)
            let dots = try #require(body.sublayers)
            try #require(dots.count == 2)
            #expect(host.contentsAreFlipped())
            #expect(clip.masksToBounds && clip.frame == CGRect(x: 12, y: 21, width: 16, height: 10))
            #expect(body.frame == CGRect(x: 0, y: -1, width: 16, height: 16))
            #expect(dots[0].frame == CGRect(x: 1, y: 1, width: 2, height: 2))
            let anim = try #require(dots[0].animation(forKey: "rune.dot_cycle") as? CAKeyframeAnimation)
            #expect(anim.keyTimes?.first == 0 && anim.keyTimes?.last == 1)
            #expect(anim.repeatCount.isInfinite)
            #expect(dots[1].opacity == 0.64 && dots[1].animationKeys()?.isEmpty != false)

            let unchanged = layers.present([draw], in: metal, at: 0.01, synchronized: false) { $0 }
            #expect(unchanged == false)
            draw.rect.x += 30
            draw.clip.x += 30
            let _ = layers.present([draw], in: metal, at: 0.02, synchronized: false) { $0 }
            #expect(body.sublayers?.first === dots[0])
            #expect(clip.frame.origin.x == 27)
            let failed: Bool? = layers.present([], in: metal, at: 0.03, synchronized: false) { _ in nil }
            #expect(failed == nil && host.superlayer === metal)
            let removed = layers.present([], in: metal, at: 0.04, synchronized: false) { $0 }
            #expect(removed == true && host.superlayer == nil)
        }
    }
    #endif
}
