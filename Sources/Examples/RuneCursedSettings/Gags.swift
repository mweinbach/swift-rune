// examples/cursed-settings/src/gags/mod.rs
import Foundation
import OpenCodeTheme
import Rune
import RuneFX
import RuneLight
import RuneMotion

struct CursedEffect {
    enum Anchor: Hashable {
        case under(CursedNode), over(CursedNode), top
    }

    let anchor: Anchor
    let layer: FxLayer
}

struct CursedEffects {
    var layers: [CursedEffect] = []
    var lights: [Light] = []
    var settings = LightSettings()
    var lit: Float = 0
    var animating = false
    var flushing = false
    var storm: Float = 0
    var flash: Float = 0
    var flashAt = SIMD2<Float>.zero

    let t: Float
    let reduced: Bool

    mutating func add(_ fx: Fx, _ shape: FxShape, _ anchor: CursedEffect.Anchor = .top,
                      seed: UInt32 = 1, opacity: Float = 1, over: Bool = false) {
        let layer = FxLayer(fx: fx, shape: shape, time: t, reducedMotion: reduced)
            .seed(seed).opacity(opacity)
        layers.append(CursedEffect(anchor: anchor, layer: over ? layer.over() : layer))
    }
}

/// Positions are logical bounds from the current presentation, including
/// spring motion and opacity. Effects follow their controls during page changes.
struct CursedCanvas {
    let state: CursedState
    let now: Double
    let time: Float
    let scale: Float
    let viewport: FxRect
    let pointer: SIMD2<Float>?
    let lightUI: Bool
    let glassTint: Rgb
    let targets: [String: (FxRect, Float)]

    init(_ frame: CompositorFrame<CursedState>) {
        state = frame.runtime.state
        now = frame.clock
        time = Float(now)
        scale = frame.scale
        viewport = FxRect(x: 0, y: 0, w: frame.viewport.x, h: frame.viewport.y)
        pointer = frame.pointer.map { SIMD2($0.x, $0.y) }
        let dark = isDarkTheme(state, systemDark: frame.runtime.systemDark)
        lightUI = !dark
        glassTint = Rgb(OpenCodeTheme.kit(dark: dark).c.layer03)
        var found: [String: (FxRect, Float)] = [:]
        for key in ["fast-switch", "search", "firewall-switch", "allowed-card", "ip-field",
                    "fence-switch", "perimeter-card", "reload-btn", "cache-card", "nav-sel"] {
            guard let (r, alpha) = frame.runtime.presented(key), r[2] > 0, r[3] > 0 else { continue }
            found[key] = (FxRect(x: r[0], y: r[1], w: r[2], h: r[3]), alpha)
        }
        targets = found
    }

    var full: FxShape { FxShape(rect: viewport, radius: 0) }
    var volt: Rgb { rgb(lightUI ? 0x1f5cff : 0x5a9bff) }
    var core: Rgb { rgb(lightUI ? 0x7fa6ff : 0xeaf3ff) }
    var occlusion: Float { lightUI ? 0.95 : 0.12 }
    var intensity: Float { lightUI ? 1.5 : 1 }
}

final class CursedGags {
    private var fire = Envelope(0.9, 0.12, 0.55, delay: 0.24)
    private var fireX: Float = 0
    private var charge = Envelope(0.35, 0, 0.5)
    private var fence = Envelope(0.45, 0, 0.4, delay: 0.2)
    private var frost = Envelope(0.5, 0, 0.45)
    private var hot = Envelope(1.6, 0, 2.4, delay: 0.1)
    private var fast: Bool?
    private var strike: Float?
    private var drop: Animated<Vec2>?
    private var taps: Int?
    private var shocks = OneShots<SIMD2<Float>>(cap: 4)
    private var lighting = CursedLighting()

    func frame(_ canvas: CursedCanvas) -> CursedEffects {
        var result = CursedEffects(t: canvas.time, reduced: canvas.state.p.reduceMotion)
        firewall(canvas, &result)
        staticIP(canvas, &result)
        perimeter(canvas, &result)
        lightning(canvas, &result)
        selection(canvas, &result)
        reload(canvas, &result)
        haptics(canvas, &result)
        flush(canvas, &result)
        lighting.apply(canvas, &result)
        return result
    }

    private func firewall(_ c: CursedCanvas, _ out: inout CursedEffects) {
        let t = c.time, reduced = out.reduced
        if fire.set(c.state.p.firewall, t, reduced), fire.isOn {
            fireX = c.targets["firewall-switch"]?.0.center.x ?? 0
        }
        if fire.moving(t) { out.animating = true }
        guard let (card, alpha) = c.targets["allowed-card"] else { return }
        let g = max(fire.at(t), 0)
        let since = fire.since(t)
        if fire.isOn, since < 0.8, !reduced, let (toggle, _) = c.targets["firewall-switch"] {
            let from = toggle.center
            let to = SIMD2(min(max(fireX, card.x + 12), card.x + card.w - 12), card.y)
            let d = to - from
            let length = max(hypot(d.x, d.y), 1)
            let ping = PulseParams(style: .ping(from: from, dir: d / length, travel: length),
                                   color: rgb(0xff7a1a), core: rgb(0xfff1d6), intensity: alpha,
                                   t0: fire.t0, duration: 0.26, headRadius: 2.4)
            out.add(.pulse(ping), .circle(cx: from.x, cy: from.y, r: 6))
            out.animating = true
        }
        if g > 0.003 {
            let ix = min(max(fireX, card.x), card.x + card.w)
            let span = fire.isOn && !reduced ? springStep(since - 0.24, 0.85, 0) : 1
            let x = mix(ix, card.x, span)
            let width = max(mix(ix, card.x + card.w, span) - x, 14)
            let flame = FireParams(height: 46 * g, scale: 17, speed: 1.5,
                                   intensity: min(g, 1) * alpha * (c.lightUI ? 1.5 : 1),
                                   embers: 18, emberRise: 62, baseGlow: 0.55, occlusion: c.lightUI ? 0.9 : 0.3)
            out.add(.fire(flame), .rounded(x: x, y: card.y, w: width, h: card.h, radius: 8),
                    .under(.allowed), seed: 5)
            let haze = DistortParams.heatHaze(height: 70 * g, scale: 10, speed: 2,
                                              amount: 1.3 * g * alpha, wholeShape: false)
            out.add(.distort(haze), .rounded(x: x, y: card.y - 30 * g, w: width, h: card.h, radius: 8),
                    .over(.allowed))
        }
        if !fire.isOn, since < 2.4, !reduced {
            let k = 1 - smooth(0.2, 2.4, since)
            let embers = FireParams(style: .embers, intensity: k * alpha, embers: 26,
                                    emberRise: 44, emberSize: 0.9, emberLife: 1.9)
            out.add(.fire(embers), FxShape(rect: card, radius: 8), .over(.allowed), seed: 6)
            out.animating = true
        }
    }

    private func staticIP(_ c: CursedCanvas, _ out: inout CursedEffects) {
        let t = c.time
        charge.set(c.state.p.staticIP, t, out.reduced)
        if charge.moving(t) { out.animating = true }
        let v = charge.at(t)
        guard v > 0.003, let (field, alpha) = c.targets["ip-field"] else { return }
        let burst = charge.isOn ? exp(-charge.since(t) / 0.4) : 0
        var electric = ElectricParams.charged()
        electric.color = c.volt
        electric.core = c.core
        electric.intensity = 0.85 * c.intensity * v * alpha
        electric.forks = 0.3 + 0.6 * burst
        electric.amplitude += 2.6 * burst
        electric.glow = max(electric.glow * 0.6 + 2 * burst, 1)
        electric.flicker = 0.25 * burst
        electric.occlusion = c.occlusion
        out.add(.electric(electric), FxShape(rect: field, radius: 6), .over(.ip), seed: 9)
    }

    private func perimeter(_ c: CursedCanvas, _ out: inout CursedEffects) {
        let t = c.time
        fence.set(c.state.p.fence, t, out.reduced)
        if fence.moving(t) { out.animating = true }
        guard let (r, alpha) = c.targets["perimeter-card"] else { return }
        let v = fence.at(t), since = fence.since(t)
        if fence.isOn, since < 0.45, let (toggle, _) = c.targets["fence-switch"] {
            let a = toggle.center
            let b = SIMD2(r.x + r.w - 24, r.y + 2)
            let e = since < 0.2 ? 1 : exp(-(since - 0.2) / 0.08)
            let arc = ElectricParams(style: .arc(a: a, b: b), color: c.volt, core: c.core,
                                     amplitude: 7, frequency: 2, intensity: e * c.intensity * alpha,
                                     glow: 3.5, forks: 0.6, strands: 2, occlusion: c.occlusion)
            out.add(.electric(arc), arcShape(a, b), seed: 2 &+ UInt32(max(0, since * 20)))
            out.animating = true
        }
        guard v > 0.003 else { return }
        let border = ElectricParams(style: .border, color: c.volt, core: c.core,
                                    amplitude: 3.6, frequency: 2.6, speed: 3.4, intensity: v * c.intensity * alpha,
                                    glow: 2.8, forks: 0.5, strands: 2, occlusion: c.occlusion)
        out.add(.electric(border), FxShape(rect: r, radius: 8), .over(.perimeter), seed: 7)
        guard let q = c.pointer, v > 0.5 else { return }
        let (d, edge) = borderPoint(r, radius: 8, point: q)
        guard abs(d) < 60 else { return }
        let k = pow(1 - abs(d) / 60, 0.8) * v * alpha
        let arc = ElectricParams(style: .arc(a: edge, b: q), color: c.volt, core: c.core,
                                 amplitude: 3 + abs(d) * 0.08, frequency: 2.4, intensity: k * c.intensity,
                                 glow: 3, forks: 0.7, flicker: 0.6, strands: 2, forkLen: 14, occlusion: c.occlusion)
        out.add(.electric(arc), arcShape(edge, q), seed: 31 &+ UInt32(min(max(0, t * 11), Float(UInt32.max).nextDown)))
        let glow = GlowParams(color: c.volt, core: c.core, radius: 6, intensity: k,
                              occlusion: c.lightUI ? 0.6 : 0, hot: 0.8)
        out.add(.glow(glow), .circle(cx: q.x, cy: q.y, r: 2.5), over: true)
        out.animating = true
    }

    private func lightning(_ c: CursedCanvas, _ out: inout CursedEffects) {
        let t = c.time
        if fast == false, c.state.p.fastStartup, c.state.page == .general { strike = t }
        fast = c.state.p.fastStartup
        guard let start = strike, let (toggle, alpha) = c.targets["fast-switch"] else { return }
        let windup: Float = out.reduced ? 0 : 0.32
        let w = t - start
        if !out.reduced { out.storm = smooth(0, windup, w) * (1 - smooth(windup + 0.15, windup + 0.9, w)) }
        let u = w - windup
        guard u < 1.4 else { strike = nil; return }
        out.animating = true
        guard u >= 0 else { return }
        let e: Float
        if out.reduced { e = 1 - smooth(0, 0.3, u) }
        else if u < 0.05 { e = 1 }
        else if u < 0.1 { e = 0.12 }
        else if u < 0.17 { e = 1 }
        else { e = exp(-(u - 0.17) / 0.09) }
        let b = toggle.center
        let a = SIMD2(b.x + 46, c.viewport.y - 12)
        if e > 0.01 {
            let arc = ElectricParams(style: .arc(a: a, b: b),
                                     color: rgb(c.lightUI ? 0x2a5cff : 0x9cc4ff),
                                     core: rgb(c.lightUI ? 0x9bb8ff : 0xffffff),
                                     amplitude: 15, frequency: 1.5, speed: 6, coreWidth: 1.3,
                                     intensity: e * alpha * c.intensity, glow: 4.5, forks: 0.95,
                                     flicker: 0, strands: 3, forkLen: 30, occlusion: c.lightUI ? 0.95 : 0.15)
            out.add(.electric(arc), arcShape(a, b), seed: u < 0.1 ? 3 : 4)
        }
        if !out.reduced {
            out.add(.distort(.shockwave(at: b, reach: 420, width: 26, amount: 12, chroma: 0.2,
                                        t0: start + windup, duration: 1.1)), c.full)
        }
        let ember = exp(-u / 0.5) * alpha
        let glow = GlowParams(color: rgb(0x8fb8ff), core: rgb(0xffffff), radius: 4, intensity: 0.6 * ember,
                              occlusion: c.lightUI ? 0.6 : 0.15, hot: 0.7)
        out.add(.glow(glow), FxShape(rect: toggle, radius: 4))
        out.flash = e
        out.flashAt = b
    }

    private func selection(_ c: CursedCanvas, _ out: inout CursedEffects) {
        frost.set(c.state.p.reduceTransparency, c.time, out.reduced)
        if frost.moving(c.time) { out.animating = true }
        guard let (r, alpha) = c.targets["nav-sel"] else { return }
        let target = Vec2(r.center.x, r.center.y)
        var position = drop ?? Animated(target)
        if out.reduced { position.set(target) }
        else { position.animateTo(target, anim: .spring(Spring(duration: 0.55, bounce: 0)), at: c.now) }
        if !position.isSettled(at: c.now) { out.animating = true }
        let dc = position.sample(at: c.now)
        drop = position
        let f = frost.at(c.time)
        let second = FxShape.rounded(x: dc.x - r.w * 0.5, y: dc.y - r.h * 0.5, w: r.w, h: r.h, radius: 6)
        let lens = LensParams(bevel: 7, depth: 6, dispersion: 0.12, magnification: 1.03,
                              presence: alpha, frost: f, shadow: 0.18, rim: 1.3,
                              tint: c.glassTint, tintAmount: 0.92 * f, second: second, unionK: 18)
        out.add(.lens(lens), FxShape(rect: r, radius: 6), .over(.nav))
    }

    private func reload(_ c: CursedCanvas, _ out: inout CursedEffects) {
        hot.set(c.state.p.hotReload, c.time, out.reduced)
        if hot.moving(c.time) { out.animating = true }
        let h = min(max(hot.at(c.time), 0), 1.2)
        guard h > 0.004, let (button, alpha) = c.targets["reload-btn"] else { return }
        out.animating = true
        let shape = FxShape(rect: button, radius: 6)
        let glow = GlowParams(color: glowOf(h), core: rgb(0xffe6c0), radius: 5 + 7 * h,
                              intensity: 0.9 * h * alpha, occlusion: c.lightUI ? 0.7 : 0.1,
                              breathe: 0.18, breathePeriod: 1.9, hot: 0.35 * h)
        out.add(.glow(glow), shape, .under(.reload))
        var heat = FireParams.heat()
        heat.intensity *= 1.5 * h * alpha
        heat.height = 13 * h
        heat.occlusion = c.lightUI ? 1 : 0.1
        out.add(.fire(heat), shape, .under(.reload), seed: 2)
        out.add(.distort(.heatHaze(height: 52, scale: 9, speed: 2.2, amount: 1.1 * h * alpha,
                                   wholeShape: false)), shape, .over(.reload))
    }

    private func haptics(_ c: CursedCanvas, _ out: inout CursedEffects) {
        if let taps, c.state.taps != taps, c.state.p.haptics == .strong, let pointer = c.pointer {
            shocks.trigger(at: c.time, data: pointer)
        }
        taps = c.state.taps
        shocks.prune(at: c.time, life: 1.4)
        for (shot, k) in shocks.live(at: c.time, life: 1.4) {
            out.animating = true
            out.add(.distort(.shockwave(at: shot.data, reach: 320, width: 22, amount: 13,
                                        chroma: 0.5, t0: shot.t0, duration: 1.15)), c.full, opacity: k)
            let pulse = PulseParams(style: .ripple(at: shot.data), color: rgb(c.lightUI ? 0x4a6cff : 0x8fb0ff),
                                    core: rgb(c.lightUI ? 0x8ea4ff : 0xffffff), reach: 300, width: 2,
                                    intensity: c.lightUI ? 0.6 : 0.35, t0: shot.t0, duration: 1,
                                    occlusion: c.lightUI ? 0.7 : 0)
            out.add(.pulse(pulse), c.full, opacity: k, over: true)
        }
    }

    private func flush(_ c: CursedCanvas, _ out: inout CursedEffects) {
        guard let t0 = c.state.flushT0, let (rest, _) = c.targets["cache-card"],
              c.time - Float(t0) <= flushSeconds + flushReveal else { return }
        out.animating = true
        out.flushing = true
        let center = rest.center, reduced = out.reduced
        let drain = SIMD2(center.x, rest.y + rest.h + 36)
        let params = MotionBlurParams(mode: .shutter, shutterAngle: reduced ? 0 : 200, maxSamples: 48)
        let samples = MotionSamples.fromTrack(params, rest: rest, at: c.time, scale: c.scale) { t in
            flushPose(t - Float(t0), center: center, drain: drain, reduced: reduced)
        }
        let layer = FxLayer(fx: .motionBlur(params, samples), shape: FxShape(rect: rest, radius: 8),
                            time: c.time, source: RuneFX.Source(slot: 0, rect: c.viewport))
        out.layers.append(CursedEffect(anchor: .over(.cache), layer: layer))
    }
}
