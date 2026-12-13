// examples/cursed-settings/src/gags/lighting.rs
import Foundation
import Rune
import RuneFX
import RuneLight
import RuneMotion

struct CursedLighting {
    private var dark = Envelope(0.22, 0, 0.5)
    private var contrast = Envelope(0.6, 0, 0.5)
    private var spot = Envelope(0.5, 0, 0.55)
    private var spotPosition: Animated<Vec2>?
    private var torchPosition: SIMD2<Float> = [480, 330]

    mutating func apply(_ c: CursedCanvas, _ out: inout CursedEffects) {
        let p = c.state.p
        let t = c.time, s = c.scale
        var ambient = (0.1 + 0.9 * min(max(p.brightness, 0), 1)) * mix(1, 0.32, out.storm)
        dark.set(p.appearance == .dark, t, out.reduced)
        let darkness: Float
        let torch: Float
        if dark.isOn {
            let u = dark.since(t)
            let flicker: Float
            if out.reduced { flicker = smooth(0, 0.2, u) }
            else if u < 0.05 { flicker = 0.85 }
            else if u < 0.11 { flicker = 0.1 }
            else if u < 0.17 { flicker = 0.92 }
            else if u < 0.23 { flicker = 0.45 }
            else { flicker = 1 }
            darkness = mix(dark.from, 1, flicker)
            torch = smooth(0, 0.18, u - (out.reduced ? 0.2 : 0.6))
        } else {
            darkness = dark.at(t)
            torch = 0
        }
        if dark.moving(t) || (dark.isOn && dark.since(t) < 1) { out.animating = true }
        ambient *= mix(1, 0.006, darkness)
        if torch > 0 {
            if let q = c.pointer { torchPosition = q }
            let a = torchPosition * s
            let b = (torchPosition + SIMD2(80, 130)) * s
            out.lights.append(Light.point(b.x, b.y, 260 * s)
                .color([1, 0.95, 0.87]).intensity(7).radius(9 * s).range(1800 * s)
                .spot(axis: [a.x - b.x, a.y - b.y, -260 * s], halfAngle: 0.56)
                .specular(1.3).scaled(torch))
        }

        let switched = spot.set(p.spotlight, t, out.reduced)
        let sv = spot.at(t)
        if spot.moving(t) { out.animating = true }
        if let (r, _) = c.targets["search"] {
            let target = Vec2(r.center.x, r.center.y)
            var position = spotPosition ?? Animated(target)
            if switched && p.spotlight && !out.reduced {
                position.set(Vec2(c.viewport.x + c.viewport.w + 60, c.viewport.y + 40))
            }
            if out.reduced { position.set(target) }
            else { position.animateTo(target, anim: .spring(Spring(duration: 1.15, bounce: 0.16)), at: c.now) }
            if sv > 0 && !position.isSettled(at: c.now) { out.animating = true }
            if sv > 0.003 {
                let q = position.sample(at: c.now)
                let a = SIMD2(q.x, q.y) * s
                let b = SIMD2(q.x + 150, q.y - 90) * s
                out.lights.append(Light.point(b.x, b.y, 420 * s)
                    .color([1, 0.93, 0.8]).intensity(4.5).radius(5 * s).range(2400 * s)
                    .spot(axis: [a.x - b.x, a.y - b.y, -420 * s], halfAngle: 0.27)
                    .specular(1.5).scaled(sv))
            }
            spotPosition = position
        }
        ambient *= mix(1, 0.025, sv)

        contrast.set(p.contrast, t, out.reduced)
        let cv = contrast.at(t)
        if contrast.moving(t) { out.animating = true }
        if cv > 0.003 {
            out.lights.append(Light.point((c.viewport.x - 90) * s, (c.viewport.y + c.viewport.h * 0.32) * s, 26 * s)
                .color([1, 0.88, 0.72]).intensity(6).radius(12 * s).range(4000 * s)
                .specular(1.6).scaled(cv))
        }
        ambient *= mix(1, 0.28, cv)
        if out.flash > 0.003 {
            let q = (out.flashAt + SIMD2(30, -120)) * s
            out.lights.append(Light.point(q.x, q.y, 300 * s)
                .color([0.85, 0.9, 1]).intensity(6).radius(30 * s).range(5000 * s).scaled(out.flash))
        }

        let gloom = max(darkness, sv * 0.85, cv * 0.6)
        out.settings.time = t
        out.settings.ambient = [ambient, ambient, ambient * 1.05]
        out.settings.text = TextPolicy(floor: mix(0.82, 0.08, gloom), ceiling: 1.3, lit: 1, specular: 0.12)
        out.settings.rim = 0.8 + 0.8 * cv
        out.settings.contactAO = 0.35 + 0.2 * cv
        out.settings.albedoFloor = 0.05
        out.settings.backgroundGloss = 0.35
        out.lit = min(max((1 - ambient) * 8 + (out.flash + torch + sv + cv) * 8, 0), 1)
    }
}
