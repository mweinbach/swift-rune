import Foundation
import Testing
@testable import Rune
import RuneMotion

/// Ports `crates/rune/src/runtime/tests/motion_loops_brightness.rs` (upstream 84d1f5837): looping
/// scale keyframes, looping shadow keyframes (including damage bounds expansion), the brightness
/// filter (0.0 / 1.0 / 1.25 clamping, subtree inheritance, hover/press brightening and CPU painter
/// pixel output), pressed offset, and Reduce Motion disabling loops cleanly.
@Suite("Sync3355 graphics: looping scale/shadow + brightness filter (84d1f5837)")
struct Sync3355GraphicsBrightnessRuntimeTests {
    private static func approx(_ a: Float, _ b: Float, _ eps: Float) -> Bool { abs(a - b) <= eps }

    private static func approx4(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ eps: Float) -> Bool {
        (0..<4).allSatisfy { approx(a[$0], b[$0], eps) }
    }

    private static func srgbDecode(_ c: Float) -> Float {
        let x = min(max(c, 0), 1)
        return x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4)
    }

    @Test("motion_looping_scale_and_repeating_sequence_pulse_pace_and_respect_reduced_motion")
    func loopingScaleAndRepeatingSequence() {
        let pulse = [
            Beat(at: 0.0).opacity(0.4).scale(0.8),
            Beat(at: 0.5).opacity(1.0).scale(1.0).easing(.linear),
            Beat(at: 1.0).opacity(0.4).scale(0.8).easing(.linear),
        ]
        let rt = Runtime(state: 0, viewport: Vec2(200, 120), pixelScale: 1) { _, _ -> El<Int> in
            col().size(200, 120)
                .child(el().key("seq").size(40, 40).bg(.white).sequence(MotionSequence(frames: pulse).repeating()))
                .child(el().key("scale-loop").size(40, 40).bg(.white)
                    .looping(LoopSpec.scale(period: 1.0, delay: 0.0, low: 0.8, high: 1.2).fps(20)))
        }
        _ = rt.renderFrame(at: 0.0)
        #expect(rt.isAnimating, "a display-rate sequence loop requests frames")
        let seq0 = rt.presented("seq")!.rect
        let sc0 = rt.presented("scale-loop")!.rect
        #expect(Self.approx(seq0[2], 32, 0.5), "t=0 seq starts at 0.8x: \(seq0)")
        #expect(Self.approx(sc0[2], 32, 0.5), "t=0 scale-loop starts at 0.8x: \(sc0)")

        _ = rt.renderFrame(at: 0.5)
        let seqMid = rt.presented("seq")!.rect
        let scMid = rt.presented("scale-loop")!.rect
        #expect(Self.approx(seqMid[2], 40, 0.5), "t=0.5 seq peaks at 1.0x: \(seqMid)")
        #expect(Self.approx(scMid[2], 48, 0.5), "t=0.5 scale-loop peaks at 1.2x: \(scMid)")

        let paced = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ -> El<Int> in
            el().key("paced").size(40, 40).bg(.white)
                .looping(LoopSpec.scale(period: 1.0, delay: 0.0, low: 0.8, high: 1.2).fps(20))
        }
        _ = paced.renderFrame(at: 0.0)
        #expect(!paced.isAnimating, "paced scale loop sleeps on timer between ticks")
        #expect(paced.wakeDeadline() != nil, "paced scale loop schedules timer wake")

        rt.setSystemReducedMotion(true)
        _ = rt.renderFrame(at: 0.75)
        #expect(!rt.isAnimating, "reduced motion disables continuous loop frames")
        let seqRed = rt.presented("seq")!.rect
        let scRed = rt.presented("scale-loop")!.rect
        #expect(Self.approx(seqRed[2], 32, 0.5), "reduced motion holds seq frame 0: \(seqRed)")
        #expect(Self.approx(scRed[2], 32, 0.5), "reduced motion holds scale-loop low: \(scRed)")
    }

    @Test("motion_looping_shadow_keyframes_animate_expand_damage_bounds_and_respect_reduced_motion")
    func loopingShadowKeyframes() {
        let ring = [
            ShadowBeat(at: 0.0).blur(2.0).spread(0.0).alpha(0.8),
            ShadowBeat(at: 1.0).blur(12.0).spread(10.0).alpha(0.2).easing(.linear),
        ]
        struct S { var ringing: Bool }
        let rt = Runtime(state: S(ringing: true), viewport: Vec2(120, 120), pixelScale: 1) { s, _ -> El<S> in
            var avatar: El<S> = el().key("avatar").size(40, 40).rounded(20).bg(.white)
                .shadow(Shadow(x: 0, y: 0, blur: 2, spread: 0, color: Color(r: 0.1, g: 0.8, b: 0.3, a: 1), inset: false))
            if s.ringing {
                avatar = avatar.shadowSequence(ShadowSequence(frames: ring).repeating())
            }
            return col().p(30).size(120, 120).child(avatar)
        }
        func shadowInstance(_ frame: RenderFrame) -> RenderInstance? {
            frame.instances.first { $0.params.y == KIND_SHADOW }
        }
        func presented() -> Shadow? {
            guard let path = rt.elements().first(where: { $0.key == "avatar" })?.path else { return nil }
            return rt.presentedShadowsByPath()[path]?.first
        }

        let f0 = rt.renderFrame(at: 0.0)
        #expect(rt.isAnimating, "repeating shadow loop requests frames")
        guard let sh0 = shadowInstance(f0), let b0 = sh0.damageQuadBounds() else {
            Issue.record("shadow at t=0")
            return
        }
        let alpha0 = sh0.fill.w

        let fMid = rt.renderFrame(at: 0.5)
        #expect(rt.isAnimating)
        guard let shMid = shadowInstance(fMid), let bMid = shMid.damageQuadBounds() else {
            Issue.record("shadow at t=0.5")
            return
        }
        #expect(bMid.x < b0.x - 5 && bMid.z > b0.z + 5, "damage bounds expand horizontally: \(b0) -> \(bMid)")
        #expect(bMid.y < b0.y - 5 && bMid.w > b0.w + 5, "damage bounds expand vertically: \(b0) -> \(bMid)")
        #expect(shMid.fill.w < alpha0 - 0.1, "shadow alpha fades across pulse: \(alpha0) -> \(shMid.fill.w)")

        let p = presented()
        #expect(p.map { Self.approx($0.spread, 5.0, 0.25) } == true, "presented spread: \(String(describing: p))")
        #expect(p.map { Self.approx($0.blur, 7.0, 0.25) } == true, "presented blur: \(String(describing: p))")
        #expect(p.map { Self.approx($0.color.a, 0.5, 0.05) } == true, "presented alpha: \(String(describing: p))")

        rt.setSystemReducedMotion(true)
        _ = rt.renderFrame(at: 0.75)
        #expect(!rt.isAnimating, "reduced motion stops shadow loop frames")
        let red = presented()
        #expect(red.map { Self.approx($0.spread, 0.0, 1e-3) } == true, "\(String(describing: red))")
        #expect(red.map { Self.approx($0.blur, 2.0, 1e-3) } == true, "\(String(describing: red))")
        #expect(red.map { Self.approx($0.color.a, 0.8, 1e-3) } == true, "\(String(describing: red))")

        rt.setSystemReducedMotion(false)
        rt.update { s, _ in s.ringing = false }
        var t = 0.75
        for _ in 0..<40 {
            t += 1.0 / 60.0
            _ = rt.renderFrame(at: t)
        }
        let rest = presented()
        #expect(rest.map { Self.approx($0.spread, 0.0, 0.05) } == true, "\(String(describing: rest))")
        #expect(rest.map { Self.approx($0.blur, 2.0, 0.05) } == true, "\(String(describing: rest))")
        #expect(rest.map { Self.approx($0.color.a, 1.0, 0.05) } == true, "\(String(describing: rest))")
    }

    struct BState {
        var base: Color
        var childBase: Color
    }

    @Test("motion_brightness_filter_clamps_inherits_hovers_presses_and_renders_cpu_pixels")
    func brightnessFilter() throws {
        let base = Color(r: Self.srgbDecode(0.5), g: Self.srgbDecode(0.4), b: Self.srgbDecode(0.9), a: 0.8)
        let childBase = Color(r: Self.srgbDecode(0.4), g: Self.srgbDecode(0.4), b: Self.srgbDecode(0.4), a: 1.0)

        for srgb in [false, true] {
            let rt = Runtime(state: BState(base: base, childBase: childBase), viewport: Vec2(200, 200), pixelScale: 1) { s, _ -> El<BState> in
                col().size(200, 200)
                    .child(el().key("b0").size(30, 30).bg(s.base).brightness(0.0))
                    .child(el().key("b1").size(30, 30).bg(s.base).brightness(1.0))
                    .child(el().key("b125").size(30, 30).bg(s.base).brightness(1.25))
                    .child(
                        el().key("parent").size(30, 30).brightness(0.5)
                            .child(el().key("nested").size(20, 20).bg(s.childBase).brightness(0.5))
                    )
                    .child(
                        el().key("interactive").size(40, 30).bg(s.childBase)
                            .hoverBrightness(1.25)
                            .pressBrightness(0.5)
                            .hoverMotion(Anim<Float>.instant, Anim<Float>.instant)
                            .pressMotion(Anim<Float>.instant, Anim<Float>.instant)
                            .onClick { (_: inout BState) in }
                    )
            }
            rt.setSrgbBlend(srgb)
            var t = 0.0
            var frame = rt.renderFrame(at: t)

            func premul(_ c: Color) -> SIMD4<Float> { srgb ? c.premulSRGB(1) : c.premul(1) }
            func rectAt(_ y: Float) -> RenderInstance? {
                frame.instances.first { $0.params.y == KIND_RECT && abs($0.rect.y - y) < 1 }
            }

            let i0 = try #require(rectAt(0), "missing rect at y=0 (srgb=\(srgb))")
            #expect(Self.approx4(i0.fill, SIMD4(0, 0, 0, 0.8), 1e-4), "srgb=\(srgb) b=0: \(i0.fill)")

            let i1 = try #require(rectAt(30))
            #expect(Self.approx4(i1.fill, premul(base), 1e-4), "srgb=\(srgb) b=1: \(i1.fill)")

            let i125 = try #require(rectAt(60))
            #expect(Self.approx4(i125.fill, premul(base.brightness(1.25)), 1e-4), "srgb=\(srgb) b=1.25: \(i125.fill)")
            #expect(i125.fill.z <= i125.fill.w + 1e-5, "clamped channel never exceeds alpha")

            let nested = try #require(rectAt(90))
            #expect(Self.approx4(nested.fill, premul(childBase.brightness(0.25)), 1e-4), "srgb=\(srgb) nested 0.25: \(nested.fill)")

            let restInt = try #require(rectAt(120))
            #expect(Self.approx4(restInt.fill, premul(childBase), 1e-4))

            let hit = try #require(rt.find("interactive"))
            t += 1.0 / 60.0
            rt.pointerMove(to: hit, at: t)
            frame = rt.renderFrame(at: t)
            let hovInt = try #require(rectAt(120))
            #expect(Self.approx4(hovInt.fill, premul(childBase.brightness(1.25)), 1e-4), "srgb=\(srgb) hoverBrightness(1.25): \(hovInt.fill)")

            t += 1.0 / 60.0
            rt.pointerDown(at: hit, at: t)
            frame = rt.renderFrame(at: t)
            let prsInt = try #require(rectAt(120))
            #expect(Self.approx4(prsInt.fill, premul(childBase.brightness(0.5)), 1e-4), "srgb=\(srgb) pressBrightness(0.5): \(prsInt.fill)")

            t += 1.0 / 60.0
            rt.pointerUp(at: hit, at: t)
            frame = rt.renderFrame(at: t)
            let backHov = try #require(rectAt(120))
            #expect(Self.approx4(backHov.fill, premul(childBase.brightness(1.25)), 1e-4), "srgb=\(srgb) back to hover: \(backHov.fill)")
        }

        // Real CPU painter BGRA8 pixels for brightness 0.0 / 1.0 / 1.25.
        let solid = Color(r: Self.srgbDecode(0.5), g: Self.srgbDecode(0.4), b: Self.srgbDecode(0.9), a: 1.0)
        let rt = Runtime(state: solid, viewport: Vec2(64, 96), pixelScale: 1) { s, _ -> El<Color> in
            col().size(64, 96)
                .child(el().size(64, 32).bg(s).brightness(0.0))
                .child(el().size(64, 32).bg(s).brightness(1.0))
                .child(el().size(64, 32).bg(s).brightness(1.25))
        }
        rt.setSrgbBlend(true)
        let frame = rt.renderFrame(at: 0)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        let px = { (x: Int, y: Int) -> [Int] in
            let o = y * target.stride + x * 4
            return [Int(target.pixels[o + 2]), Int(target.pixels[o + 1]), Int(target.pixels[o]), Int(target.pixels[o + 3])]
        }
        #expect(px(32, 16) == [0, 0, 0, 255], "CPU pixel brightness(0.0) is black: \(px(32, 16))")
        let p1 = px(32, 48)
        #expect(abs(p1[0] - 128) <= 1 && abs(p1[1] - 102) <= 1 && abs(p1[2] - 230) <= 1, "\(p1)")
        let p125 = px(32, 80)
        #expect(abs(p125[0] - 159) <= 1, "R brightened: \(p125)")
        #expect(abs(p125[1] - 128) <= 1, "G brightened: \(p125)")
        #expect(p125[2] == 255, "B clamped at 255: \(p125)")
        #expect(p125[3] == 255, "alpha preserved")
    }

    @Test("brightness changes spring on the colour spring or El.brightnessMotion (commit_cold_paint)")
    func brightnessSprings() {
        let rt = Runtime(state: Float(1.0), viewport: Vec2(60, 60), pixelScale: 1) { b, _ -> El<Float> in
            col().size(60, 60).child(
                el().key("box").size(40, 40).bg(Color(r: 0.5, g: 0.5, b: 0.5, a: 1)).brightness(b)
                    .brightnessMotion(Anim<Float>(curve: .tween(duration: 0.2, easing: .linear)))
            )
        }
        rt.setSrgbBlend(true)
        _ = rt.renderFrame(at: 0)
        func fillR(_ frame: RenderFrame) -> Float? {
            frame.instances.first { $0.params.y == KIND_RECT && abs($0.rect.y) < 1 && $0.rect.z > 30 }?.fill.x
        }
        let rest = Color(r: 0.5, g: 0.5, b: 0.5, a: 1).premulSRGB(1).x
        rt.update { b, _ in b = 0.0 }
        let mid = fillR(rt.renderFrame(at: 0.1))
        #expect(mid.map { $0 > 0.05 && $0 < rest - 0.05 } == true, "brightness eases toward 0 on its motion: \(String(describing: mid)) (rest \(rest))")
        let end = fillR(rt.renderFrame(at: 0.5))
        #expect(end.map { Self.approx($0, 0, 1e-4) } == true, "lands at brightness(0): \(String(describing: end))")
    }

    @Test("motion_press_offset_shifts_subtree_keeps_rest_hit_and_disables_under_reduced_motion")
    func pressOffsetShiftsSubtree() {
        let rt = Runtime(state: 0, viewport: Vec2(160, 100), pixelScale: 1) { _, _ -> El<Int> in
            col().p(20).size(160, 100).child(
                el().key("btn").size(80, 32).bg(.white).pressOffset(0, 2).onClick { (_: inout Int) in }
                    .child(el().key("face").size(40, 16).bg(.black))
            )
        }
        func info(_ key: String) -> ElementInfo? { rt.elements().first { $0.key == key } }
        var t = 0.0
        _ = rt.renderFrame(at: t)
        guard let btnRest = info("btn"), let faceRest = info("face"), let c = rt.find("btn") else {
            Issue.record("missing btn")
            return
        }
        rt.pointerMove(to: c, at: t)
        rt.pointerDown(at: c, at: t)
        for _ in 0..<40 {
            t += 1.0 / 60.0
            _ = rt.renderFrame(at: t)
        }
        let btnDown = info("btn")!, faceDown = info("face")!
        #expect(btnDown.target == btnRest.target, "layout keeps resting rect while pressed")
        #expect(Self.approx(btnDown.rect[1] - btnRest.rect[1], 2, 0.05), "button shifts down 2pt while pressed: \(btnDown.rect)")
        #expect(Self.approx(faceDown.rect[1] - faceRest.rect[1], 2, 0.05), "child shifts with pressed button: \(faceDown.rect)")

        rt.pointerUp(at: c, at: t)
        for _ in 0..<40 {
            t += 1.0 / 60.0
            _ = rt.renderFrame(at: t)
        }
        #expect(Self.approx(info("btn")!.rect[1], btnRest.rect[1], 0.05), "springs back on release")

        rt.setSystemReducedMotion(true)
        t += 1.0 / 60.0
        _ = rt.renderFrame(at: t)
        rt.pointerMove(to: c, at: t)
        rt.pointerDown(at: c, at: t)
        t += 1.0 / 60.0
        _ = rt.renderFrame(at: t)
        #expect(Self.approx(info("btn")!.rect[1], btnRest.rect[1], 0.01), "reduced motion keeps button still")
    }
}
