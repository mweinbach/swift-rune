// crates/rune/src/render/layers/drop_shadow_tests.rs
import Foundation
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Shadows cast by subtree alpha")
struct DropShadowRuntimeTests {
    private func layer(_ frame: borrowing RenderFrame, at source: SourceLocation = #_sourceLocation) throws -> LayerDropShadowDraw {
        try #require(frame.layerDropShadows.count == 1, sourceLocation: source)
        let draw = frame.layerDropShadows[0]
        try #require(frame.instances.indices.contains(Int(draw.layerInstance)), sourceLocation: source)
        let marker = frame.instances[Int(draw.layerInstance)]
        #expect(marker.params.y == KIND_LAYER && marker.params.w == layerDropShadowParam, sourceLocation: source)
        #expect(marker.uv == packU64ToFloat4(draw.stateHash), sourceLocation: source)
        #expect(marker.rect == draw.boxRect, sourceLocation: source)
        return draw
    }

    @Test func mixedSlotsStayDistinctAndOlderEncodedShadowsRemainBoxShadows() throws {
        let box = Shadow(x: 4, y: 6, blur: 12, color: .black.alpha(0.5))
        let card: El<Void> = el().boxShadow(box).dropShadow(x: 4, y: 6, blur: 12, color: .black.alpha(0.5))
        #expect(card.shadows.count == 2 && card.shadows[0] != card.shadows[1])
        let old = try JSONEncoder().encode(box)
        #expect(!String(decoding: old, as: UTF8.self).contains("alphaCast"))
        #expect(try JSONDecoder().decode(Shadow.self, from: old) == box)
        let encoded = try JSONEncoder().encode(card.shadows)
        #expect(try JSONDecoder().decode([Shadow].self, from: encoded) == card.shadows)
        var full = card
        for _ in 0..<20 { full = full.dropShadow(x: 0, y: 2, blur: 4, color: .black) }
        #expect(full.shadows.count == MAX_DROP_SHADOWS)
        #expect(full.shadows.filter(\.isAlphaCast).count == MAX_DROP_SHADOWS - 1)
    }

    @Test func scaleCaptureAndSilhouetteRespectTheSubtree() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 160), pixelScale: 1) { _, _ in
            el().size(200, 160).child(el().key("card").absolute(x: 30, y: 22).size(80, 60)
                .dropShadow(x: 4, y: 8, blur: 12, color: .white.alpha(0.5))
                .child(el().size(30, 30).bg(.black).radius(15)))
        }
        let first = rt.renderFrame(at: 0)
        let draw = try layer(first)
        #expect(draw.boxRect == SIMD4(30, 22, 80, 60))
        for lane in 0..<4 { #expect(abs(draw.shadows[0].color[lane] - 0.5) < 1e-6) }
        #expect(!first.instances.contains { $0.params.y == KIND_SHADOW })
        let scaled = try rt.paintAtScale(2).get()
        let scaledDraw = try layer(scaled.frame)
        #expect(scaledDraw.shadows[0].offsetPx == SIMD2(8, 16))
        #expect(scaledDraw.shadows[0].sigmaPx == 12)
        let part = try rt.paintSubtreeAtScale("card", scale: 1).get()
        let isolated = try layer(part.frame)
        #expect(isolated.boxRect == SIMD4(0, 0, 80, 60))
        #expect(rt.layerDropShadows.first == draw)
        #expect(rt.viewCommitCount == 1)
    }

    @Test func retainedFallbackMovesAndDiscardsEvenEqualHashes() throws {
        let rt = Runtime(state: Float(0.5), viewport: Vec2(320, 200), pixelScale: 1) { opacity, _ in
            let spec = RetainedLayerSpec(id: 77, translation: Vec2(10, 6), opacity: opacity)
            let card: El<Float> = el().key("card").absolute(x: 20, y: 20).size(80, 60)
                .bg(.black).dropShadow(x: 0, y: 6, blur: 12, color: .black.alpha(0.5))
            return el().size(320, 200).child(el().key("ret").absolute(x: 0, y: 0).size(160, 160)
                .retainedLayer(spec).child(card))
                .child(el().key("fixed").absolute(x: 180, y: 20).size(80, 60)
                    .bg(.black).dropShadow(x: 0, y: 6, blur: 12, color: .black.alpha(0.5)))
        }
        let both = rt.renderFrame(at: 0)
        try #require(both.layerDropShadows.count == 2)
        let draw = both.layerDropShadows[0]
        #expect(draw.stateHash == both.layerDropShadows[1].stateHash)
        #expect(draw.boxRect == SIMD4(30, 26, 80, 60))
        #expect(both.instances[Int(draw.layerInstance)].params.w == layerDropShadowParam)
        rt.update { value, _ in value = 0 }
        let survivor = try layer(rt.renderFrame(at: 1 / 60))
        #expect(survivor.boxRect == SIMD4(180, 20, 80, 60))
    }

    private struct Model {
        var y: Float = 8
        var show = true
        var swap = false
    }

    @Test func sharedSpringsFadeAndSnapWhenKindChanges() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(240, 200), pixelScale: 1) { value, _ in
            let shape = Shadow(y: value.y, blur: 16, color: .black.alpha(0.5))
            var card: El<Model> = el().key("card").absolute(x: 40, y: 40).size(100, 80).bg(.white).boxShadow(shape)
            if value.show {
                card = value.swap ? card.boxShadow(shape)
                    : card.dropShadow(x: 0, y: value.y, blur: 16, color: shape.color)
            }
            return el().size(240, 200).child(card)
        }
        let first = rt.renderFrame(at: 0)
        #expect(first.instances.contains { $0.params.y == KIND_SHADOW })
        #expect(try layer(first).count == 1)
        rt.update { model, tx in model.y = 16; tx.animated() }
        var t = 0.0
        for _ in 0..<8 {
            t += 1 / 60
            let draw = try layer(rt.renderFrame(at: t))
            let pose = try #require(rt.presentedPose("card"))
            try #require(pose.shadows.count == 2)
            #expect(abs(pose.shadows[0].y - pose.shadows[1].y) < 1e-5)
            #expect(abs(draw.shadows[0].offsetPx.y - pose.shadows[1].y) < 1e-5)
        }
        rt.update(at: t) { model, _ in model.show = false }
        _ = rt.renderFrame(at: t)
        t += 1 / 60
        let retreat = try layer(rt.renderFrame(at: t)).shadows[0]
        #expect(retreat.color.w > 0 && retreat.color.w < 0.5)
        for _ in 0..<360 where rt.isAnimating {
            t += 1 / 120
            _ = rt.renderFrame(at: t)
        }
        #expect(rt.layerDropShadows.isEmpty && rt.retreatingShadows.isEmpty)
        rt.update(at: t) { model, _ in model.show = true }
        _ = rt.renderFrame(at: t)
        t += 1 / 60
        let added = try layer(rt.renderFrame(at: t)).shadows[0]
        #expect(added.color.w > 0 && added.color.w < 0.5)
        rt.update(at: t) { model, _ in model.swap = true; model.y = 7 }
        let swapped = rt.renderFrame(at: t)
        #expect(swapped.layerDropShadows.isEmpty)
        let pose = try #require(rt.presentedPose("card"))
        #expect(pose.shadows[1].y == 7 && pose.shadows[1].color.a == 0.5)
    }

    @Test func shadowSequenceModulatesAlphaOnce() throws {
        let ring = ShadowSequence(frames: [
            ShadowBeat(at: 0).blur(2).alpha(0.8),
            ShadowBeat(at: 1).blur(12).alpha(0.2).easing(.linear),
        ]).repeating()
        let rt = Runtime(state: (), viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            col().p(30).size(120, 120).child(el().key("pulse").size(40, 40).bg(.white)
                .dropShadow(x: 0, y: 0, blur: 2, color: .black.alpha(0.5)).shadowSequence(ring))
        }
        _ = rt.renderFrame(at: 0)
        let shadow = try layer(rt.renderFrame(at: 0.5)).shadows[0]
        let pose = try #require(rt.presentedPose("pulse")?.shadows.first)
        #expect(abs(shadow.color.w - 0.25) < 0.025)
        #expect(abs(shadow.color.w - pose.color.a) < 1e-6)
        #expect(abs(shadow.sigmaPx - pose.blur * 0.5) < 1e-5)
    }
}
