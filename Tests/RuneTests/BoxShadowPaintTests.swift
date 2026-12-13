import Foundation
import RuneMotion
import Testing
@testable import Rune

/// Runtime paths from runtime/paint/shadow_tests.rs. StickyShadow mirroring
/// and dual-axis stuck factors are exercised separately in StickyCornerTests.
@Suite("Box shadow paint and retirement")
struct BoxShadowPaintTests {
    private static let outer = Shadow(x: 0, y: 8, blur: 40, spread: 4, color: .black)
    private static let inset = Shadow(x: 0, y: 8, blur: 40, spread: 4, color: .black, inset: true)

    private func pair(_ frame: RenderFrame) throws -> (RenderInstance, RenderInstance) {
        let outer = frame.instances.filter { $0.params.y == KIND_SHADOW }
        let inset = frame.instances.filter { $0.params.y == KIND_INSET }
        try #require(outer.count == 1 && inset.count == 1)
        return (outer[0], inset[0])
    }

    @Test func uniformScaleAndEnclosingAffine() throws {
        func draw(_ x: Float, _ y: Float?, _ ancestor: Float) -> RenderFrame {
            let rt = Runtime(state: 0, viewport: Vec2(400, 400), pixelScale: 2) { _, _ in
                let card: El<Int> = el().absolute(x: 100, y: 100).size(100, 100).origin(0, 0)
                    .bg(.white.alpha(0.5)).shadow(Self.outer).shadow(Self.inset)
                let child = y.map { card.scaleXY(x, $0) } ?? card.scale(x)
                return el().size(400, 400).origin(0, 0).scale(ancestor).child(child)
            }
            return rt.renderFrame(at: 0)
        }
        let scales: [(Float, Float?, Float)] = [(1, nil, 1), (0.25, nil, 1), (1, nil, 0.25),
                                                 (2, nil, 1), (0.5, 0.5, 1)]
        for (scale, uniformXY, ancestor) in scales {
            let (outer, inset) = try pair(draw(scale, uniformXY, ancestor))
            let k = scale * ancestor * 2
            #expect(outer.params.z == 20 * k && inset.params.z == 20 * k)
            #expect(outer.rect.z == 108 * k && outer.rect.w == 108 * k)
            #expect(inset.params.x == 4 * k && inset.uv.y == 8 * k)
        }
        let affine = draw(2, 0.5, 0.5)
        #expect(affine.instances.contains { $0.isAffineLayer })
        let (outer, inset) = try pair(affine)
        #expect(outer.params.z == 20 && inset.params.z == 20 && inset.params.x == 4)
    }

    @Test func crispTinyInvisibleAndCollapsed() {
        let rt = Runtime(state: 0, viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            el().size(200, 200).child(
                el().absolute(x: 20, y: 20).size(100, 100).scale(0.1).bg(.white.alpha(0.5))
                    .shadow(Shadow(x: 2, y: 2, blur: 0, spread: 2, color: .black, inset: true))
                    .shadow(Shadow(y: 0, blur: 0.5, color: .black))
                    .shadow(Shadow(y: 0, blur: 0.5, color: .black, inset: true))
                    .shadow(Shadow(y: 1, blur: 8, color: .black.alpha(0)))
                    .shadow(Shadow(y: 1, blur: 8, spread: -50, color: .black))
            )
        }
        let instances = rt.renderFrame(at: 0).instances
        #expect(instances.filter { $0.params.y == KIND_SHADOW }.map { $0.params.z } == [0.5])
        #expect(instances.filter { $0.params.y == KIND_INSET }.map { $0.params.z } == [0, 0.5])
    }

    @Test func liveScaleWithoutViewRebuild() throws {
        let zoom = Live(Float(1))
        let rt = Runtime(state: 0, viewport: Vec2(400, 400), pixelScale: 2) { _, _ in
            el().size(400, 400).origin(0, 0).liveScale(zoom.binding)
                .child(el().absolute(x: 40, y: 40).size(80, 80).bg(.white.alpha(0.5))
                    .shadow(Self.outer).shadow(Self.inset))
        }
        _ = rt.renderFrame(at: 0)
        let commits = rt.viewCommitCount
        for (i, scale) in [Float(0.5), 0.25, 0.07, 2, 4].enumerated() {
            zoom.set(scale)
            let (outer, inset) = try pair(rt.renderFrame(at: Double(i + 1) / 60))
            #expect(rt.viewCommitCount == commits)
            #expect(abs(outer.params.z - 40 * scale) < 0.001)
            #expect(abs(inset.params.z - 40 * scale) < 0.001)
        }

        for scale in [Float(0.05), 0.07, 0.25, 0.58, 1, 2, 4] {
            let live = Live(scale)
            let fixed = Runtime(state: 0, viewport: Vec2(400, 400), pixelScale: 2) { _, _ in
                let box: El<Int> = el().absolute(x: 40, y: 40).size(80 / scale, 80 / scale)
                    .bg(.white.alpha(0.5))
                    .shadow(Shadow(y: 4 / scale, blur: 12 / scale, color: .black))
                    .shadow(Shadow(y: 4 / scale, blur: 12 / scale, color: .black, inset: true))
                return el().size(400, 400).origin(0, 0).liveScale(live.binding).child(box)
            }
            let (outer, inset) = try pair(fixed.renderFrame(at: 0))
            #expect(abs(outer.params.z - 12) < 0.001 && abs(inset.params.z - 12) < 0.001)
        }
    }

    @Test func cullOnlyWhenScaledBlurMissesViewport() {
        func draw(_ x: Float, _ scale: Float) -> [RenderInstance] {
            let rt = Runtime(state: 0, viewport: Vec2(200, 200), pixelScale: 2) { _, _ in
                el().size(200, 200).child(
                    el().absolute(x: x, y: 50).size(100, 100).origin(0, 0).scale(scale)
                        .bg(.white.alpha(0.5)).shadow(Shadow(y: 0, blur: 40, color: .black))
                )
            }
            return rt.renderFrame(at: 0).instances.filter { $0.params.y == KIND_SHADOW }
        }
        #expect(draw(300, 2).map { $0.params.z } == [80])
        #expect(draw(210, 0.25).map { $0.params.z } == [10])
        #expect(draw(225, 0.25).isEmpty)
    }

    @Test func displayScaleBitsAndIsolatedRepaint() throws {
        func make(_ scale: Float) -> Runtime<Int> {
            Runtime(state: 0, viewport: Vec2(200, 200), pixelScale: scale) { _, _ in
                el().size(200, 200).child(
                    el().absolute(x: 40, y: 40).size(80, 80).bg(.white.alpha(0.5))
                        .shadow(Shadow(x: 1, y: 2, blur: 18, spread: 1, color: .black))
                        .shadow(Shadow(x: 1, y: 2, blur: 12, spread: 1, color: .black, inset: true))
                )
            }
        }
        let scales: [Float] = [1, 1.25, 4 / 3, 1.5, 5 / 3, 2]
        for k in scales {
            let (outer, inset) = try pair(make(k).renderFrame(at: 0))
            #expect(outer.params.z.bitPattern == (18 * k * 0.5).bitPattern)
            #expect(inset.params.z.bitPattern == (12 * k * 0.5).bitPattern)
        }
        let rt = make(1)
        _ = rt.renderFrame(at: 0)
        let (outer, inset) = try pair(rt.paintAtScale(2).get().frame)
        let (nativeOuter, nativeInset) = try pair(make(2).renderFrame(at: 0))
        #expect(outer.params.z == nativeOuter.params.z && inset.params.z == nativeInset.params.z)
    }

    @Test func directionMirrorsOnlyHorizontalOffsets() throws {
        let original = [
            Shadow(x: 4, y: 3, blur: 8, spread: 2, color: .black),
            Shadow(x: -3, y: 1, blur: 6, color: .black),
            Shadow(x: 0, y: 2, blur: 4, color: .black),
            Shadow(x: 5, y: 2, blur: 6, spread: 1, color: .black, inset: true),
            Shadow(x: 0, y: 1, blur: 2, color: .black, inset: true)
        ]
        for mode in 0...3 {
            for cached in [false, true] {
                let rt = Runtime(state: 0, viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
                    let build = { () -> El<Int> in
                        var card: El<Int> = el().key("card").absolute(x: 40, y: 40)
                            .size(80, 40).bg(.white.alpha(0.5))
                        for shadow in original { card = card.shadow(shadow) }
                        if mode == 2 { card = card.unmirrored() }
                        if mode == 3 { card = card.dir(.rtl).unmirrored() }
                        return el().size(200, 120).child(card)
                    }
                    let band = cached ? memo("band", deps: 1) { build() } : build()
                    return el().size(200, 120).dir((mode == 0 || mode == 3) ? .ltr : .rtl).child(band)
                }
                let frame = rt.renderFrame(at: 0)
                let x = try #require(rt.presented("card")?.rect.first)
                let shadows = try #require(rt.presentedPose("card")?.shadows)
                let outer = frame.instances.filter { $0.params.y == KIND_SHADOW }
                let inset = frame.instances.filter { $0.params.y == KIND_INSET }
                let sign: Float = mode == 1 ? -1 : 1
                var expected = original
                for i in expected.indices where expected[i].x != 0 { expected[i].x *= sign }
                try #require(shadows == expected)
                #expect(shadows[2].x.bitPattern == 0 && shadows[4].x.bitPattern == 0)
                try #require(outer.count == 3 && inset.count == 2)
                #expect(outer[0].rect == SIMD4(x + sign * 4 - 2, 41, 84, 44))
                #expect(outer[1].rect.x == x - sign * 3 && outer[2].rect.x == x)
                #expect(inset[0].uv == SIMD4(sign * 5, 2, 0, 0))
                #expect(inset[1].uv.x.bitPattern == 0)
            }
        }
    }

    private struct Toggle {
        var rtl = false
        var visible = true
        var inset = false
    }

    private func movingCard() -> Runtime<Toggle> {
        Runtime(state: Toggle(), viewport: Vec2(200, 120), pixelScale: 1) { state, _ in
            var card: El<Toggle> = el().key("card").absolute(x: 40, y: 40)
                .size(80, 40).bg(.white.alpha(0.5)).motion(Spring(duration: 0.25, bounce: 0))
            if state.visible {
                let color = Color(r: 0.1, g: 0.2, b: 0.3, a: 0.5)
                card = card.shadow(Shadow(x: 6, y: 2, blur: 8, spread: 1, color: color, inset: state.inset))
            }
            return el().size(200, 120).dir(state.rtl ? .rtl : .ltr).child(card)
        }
    }

    @Test func reportedLoopPoseIncludesShadowAlphaExactlyOnce() throws {
        let ring = ShadowSequence(frames: [
            ShadowBeat(at: 0).blur(2).alpha(0.8),
            ShadowBeat(at: 1).blur(12).alpha(0.2).easing(.linear),
        ]).repeating()
        let rt = Runtime(state: (), viewport: Vec2(120, 120)) { _, _ in
            col().p(30).size(120, 120).child(el().key("pulse").size(40, 40).bg(.white)
                .shadow(Shadow(x: 0, y: 0, blur: 2, spread: 0, color: .black.alpha(0.5), inset: false))
                .shadowSequence(ring))
        }
        _ = rt.renderFrame(at: 0)
        let actual = try #require(rt.renderFrame(at: 0.5).instances.first { $0.params.y == KIND_SHADOW })
        let pose = try #require(rt.presentedPose("pulse")?.shadows.first)
        #expect(abs(actual.fill.w - 0.25) < 0.025)
        #expect(abs(pose.color.a - actual.fill.w) < 1e-6)
        _ = rt.frame(at: 0.5)
        let softwarePose = try #require(rt.presentedPose("pulse")?.shadows.first)
        #expect(abs(softwarePose.color.a - actual.fill.w) < 1e-6)
    }

    @Test func mirroredMotionRetiresAndDropsBleed() throws {
        let rt = movingCard()
        _ = rt.renderFrame(at: 0)
        let id = try #require(rt.flatNodes.first { $0.key == "card" }?.nodeId)
        let shadow = try #require(rt.presentedPose("card")?.shadows.first)
        #expect(shadow.x == 6 && rt.paintShadowMargin(id, [shadow]) == 21)
        rt.update(at: 0.01) { state, tx in state.rtl = true; tx.instant() }
        _ = rt.renderFrame(at: 0.01)
        #expect(rt.presentedPose("card")?.shadows.first?.x == -6)
        rt.update(at: 0.02) { state, tx in state.rtl = false; tx.instant() }
        _ = rt.renderFrame(at: 0.02)
        #expect(rt.presentedPose("card")?.shadows.first?.x == 6)
        rt.update(at: 0.03) { state, _ in state.rtl = true }
        _ = rt.renderFrame(at: 0.03)
        _ = rt.renderFrame(at: 0.06)
        let mid = try #require(rt.presentedPose("card")?.shadows.first)
        #expect(mid.x > -6 && mid.x < 6)
        var t = 0.06
        for _ in 0..<360 where rt.isAnimating {
            t += 1 / 120.0
            _ = rt.renderFrame(at: t)
        }
        #expect(!rt.isAnimating && rt.presentedPose("card")?.shadows.first?.x == -6)
        t += 1 / 120.0
        rt.update(at: t) { state, _ in state.visible = false }
        _ = rt.renderFrame(at: t)
        t += 1 / 120.0
        let fading = rt.renderFrame(at: t)
        let pose = try #require(rt.presentedPose("card")?.shadows.first)
        #expect(pose.color.a > 0 && pose.color.a < 0.5 && pose.x == -6)
        #expect(rt.paintShadowMargin(id, []) == 21)
        let shadowItem = try #require(fading.instances.first { $0.params.y == KIND_SHADOW })
        #expect(shadowItem.rect.x == 73)
        #expect(abs(shadowItem.fill.w - pose.color.a) < 1e-6)
        let scaled = try rt.paintAtScale(2).get()
        let isolated = try #require(scaled.instances.first { $0.params.y == KIND_SHADOW })
        #expect(isolated.rect.x == 146)
        #expect(abs(isolated.fill.w - pose.color.a) < 1e-6)
        for _ in 0..<360 where rt.isAnimating {
            t += 1 / 120.0
            _ = rt.renderFrame(at: t)
        }
        #expect(!rt.isAnimating && rt.retreatingShadows.isEmpty)
        #expect(rt.presentedPose("card")?.shadows.isEmpty == true)
        #expect(rt.paintShadowMargin(id, []) == 0)
    }

    @Test func partialFadeReversesAtSamePoseAndInstantRemovalLands() throws {
        let rt = movingCard()
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0.01) { state, _ in state.visible = false }
        _ = rt.renderFrame(at: 0.01)
        _ = rt.renderFrame(at: 0.05)
        let fading = try #require(rt.presentedPose("card")?.shadows.first)
        #expect(fading.color.a > 0 && fading.color.a < 0.5)
        rt.update(at: 0.05) { state, _ in state.visible = true }
        _ = rt.renderFrame(at: 0.05)
        let reversing = try #require(rt.presentedPose("card")?.shadows.first)
        #expect(abs(fading.color.a - reversing.color.a) < 0.001)
        #expect(rt.retreatingShadows.isEmpty)
        rt.update(at: 0.07) { state, _ in state.inset = true }
        let inset = rt.renderFrame(at: 0.07)
        #expect(!inset.instances.contains { $0.params.y == KIND_SHADOW })
        #expect(inset.instances.first { $0.params.y == KIND_INSET }?.fill.w == 0.5)
        rt.update(at: 0.08) { state, tx in state.visible = false; tx.instant() }
        let gone = rt.renderFrame(at: 0.08)
        #expect(gone.instances.allSatisfy { $0.params.y != KIND_INSET })
        #expect(rt.retreatingShadows.isEmpty)
        rt.update(at: 0.09) { state, _ in state.visible = true }
        _ = rt.renderFrame(at: 0.09)
        _ = rt.renderFrame(at: 0.12)
        let added = try #require(rt.presentedPose("card")?.shadows.first)
        #expect(added.color.a > 0 && added.color.a < 0.5)
    }
}
