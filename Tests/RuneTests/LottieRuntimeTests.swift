import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Lottie playback through Runtime", .serialized)
struct LottieRuntimeTests {
    @Test func playbackAndAccessibleName() throws {
        let animation = try LottieAnimation.fromJsonStr(LottieFixtures.movingBox)
        let control = LottieControl(animation)
        control.step(0)
        var builds = 0
        let rt = Runtime(state: control, viewport: Vec2(200, 100), pixelScale: 1, systemDark: true) { player, _ in
            builds += 1
            return lottie(player).key("spinner").size(200, 100)
        }
        let first = rt.frame(at: 0)
        let x = try #require(first.primitives.first).rect.x
        let info = try #require(rt.elements().first { $0.key == "spinner" })
        #expect(info.role == .image && info.label == "Moving Box")
        let count = builds
        #expect(control.step(0.5).changed)
        #expect(rt.livePending)
        let next = rt.frame(at: 0.5)
        #expect(try #require(next.primitives.first).rect.x > x + 30)
        #expect(builds == count)
        let step = control.step(0.75, reducedMotion: true)
        #expect(!step.advancing && step.nextWakeAt == nil)
        let reduced = rt.frame(at: 0.75)
        #expect(abs(try #require(reduced.primitives.first).rect.x - x) < 1)
        let decorative = Runtime(state: animation, viewport: Vec2(100, 100), pixelScale: 1, systemDark: true) { a, _ in
            lottieStatic(a, 0.25, .contain).key("deco").a11yHidden().size(100, 100)
        }
        #expect(!decorative.frame(at: 0).primitives.isEmpty)
        func hasDecoration(_ node: AccessibilityNode) -> Bool {
            node.id == "deco" || node.label == "Moving Box" || node.children.contains(where: hasDecoration)
        }
        #expect(!hasDecoration(decorative.accessibilitySnapshot()))
    }

    @Test func cachedControlMounts() throws {
        let cache = LottieCache()
        let first = cache.loadAsset("demo/spinner", bytes: Data(LottieFixtures.movingBox.utf8))
        let duplicate = cache.loadAsset("demo/spinner", bytes: Data("ignored".utf8))
        let animation = try first.wait()
        #expect(try duplicate.wait() === animation)
        let control = try #require(first.control())
        control.step(0)
        let rt = Runtime(state: control, viewport: Vec2(100, 100), pixelScale: 1, systemDark: true) { c, _ in
            lottieFit(c, .contain).label("Override").size(100, 100)
        }
        #expect(!rt.frame(at: 0).primitives.isEmpty)
        #expect(rt.elements().contains { $0.label == "Override" })
    }
}
