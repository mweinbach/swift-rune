// examples/lab/src/gfx/scenes.rs
import Foundation
import Rune
import RuneFX
import RuneLight
import RuneMotion

/// The first frame samples switches at rest. Subsequent state changes
/// warm up and cool down on Rune's animation clock.
struct LabSwitch {
    private var last: Bool?
    private var heat: Heat

    init(attack: Float, cool: Float) { heat = Heat(attack: attack, cool: cool) }

    mutating func sample(_ on: Bool, _ time: Float, moving: inout Bool) -> Float {
        if last != on {
            heat.set(at: last == nil ? -10 : time, on: on)
            last = on
        }
        if heat.isActive(at: time) { moving = true }
        return heat.at(time)
    }
}

struct LabFollow {
    private var position: Vec2
    private var intensity = Animated<Float>(1)
    private var inside: Bool?

    init(_ position: Vec2) { self.position = position }

    mutating func update(_ point: Vec2?, at now: Double, moving: inout Bool) -> (Vec2, Float) {
        if let point {
            position = point
            if inside != true {
                intensity.animateTo(1, anim: .spring(Spring(duration: 0.3, bounce: 0)), at: now)
                inside = true
            }
        } else if inside == true {
            intensity.animateTo(0, anim: .spring(Spring(duration: 0.45, bounce: 0)), at: now)
            inside = false
        }
        if !intensity.isSettled(at: now) { moving = true }
        return (position, min(max(intensity.sample(at: now), 0), 1))
    }
}

final class LabLive {
    var torch = LabFollow(Vec2(470, 250))
    var keyLight = LabFollow(Vec2(150, 230))
    var sun = LabFollow(Vec2(374, 304))
    var moving = false
    var droplet: Animated<Vec2>?
    var neon = LabSwitch(attack: 0.12, cool: 0.32)
    var charged = LabSwitch(attack: 0.15, cool: 0.5)
    var record = LabSwitch(attack: 0.12, cool: 0.6)
    var upload = LabSwitch(attack: 0.12, cool: 0.6)
}

struct LabCanvas {
    let state: LabState
    let origin: Vec2
    let pointer: Vec2?
    let viewport: FxRect
    let scale: Float
    let clip: SIMD4<Float>
    let time: Float
    let cardBounds: FxRect?

    func cardOffset(at t: Float, from rest: FxRect) -> Vec2 {
        let center = state.cardPosition(at: Double(t))
        return Vec2(origin.x + center.x - rest.x, origin.y + center.y - rest.y)
    }

    var cardOffsetPx: Vec2 {
        guard let cardBounds else { return .zero }
        let off = cardOffset(at: time, from: cardBounds)
        return Vec2(off.x * scale, off.y * scale)
    }

    init(_ frame: CompositorFrame<LabState>) {
        state = frame.runtime.state
        time = Float(frame.clock)
        scale = frame.scale
        viewport = FxRect(x: 0, y: 0, w: frame.viewport.x, h: frame.viewport.y)
        if state.scene == .motion, let r = frame.runtime.presented("card")?.rect {
            cardBounds = FxRect(x: r[0], y: r[1], w: r[2], h: r[3])
        } else {
            cardBounds = nil
        }
        let r = frame.runtime.presented("stage")?.rect
        let x = r?[0] ?? 0, y = r?[1] ?? 0
        let w = r?[2] ?? frame.viewport.x, h = r?[3] ?? frame.viewport.y
        clip = SIMD4(x, y, x + w, y + h) * frame.scale
        let p = frame.runtime.presented("canvas-\(state.scene.id)")?.rect
        origin = Vec2(p?[0] ?? x, p?[1] ?? y)
        if let mouse = frame.pointer, mouse.x >= x, mouse.y >= y, mouse.x < x + w, mouse.y < y + h {
            pointer = Vec2(mouse.x - origin.x, mouse.y - origin.y)
        } else { pointer = nil }
    }

    func k(_ name: String) -> Float { state.k(state.scene, name) }
    func on(_ name: String) -> Bool { state.on(state.scene, name) }

    func lightScene(_ surfaces: [LabSurface], _ live: LabLive) -> LightScene {
        func srgb(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
            let color = Color.srgb(r, g, b)
            return [color.r, color.g, color.b]
        }
        var recording: Float = 0
        var uploading: Float = 0
        let s = scale
        func point(_ p: Vec2, _ z: Float) -> Light {
            Light.point((origin.x + p.x) * s, (origin.y + p.y) * s, z * s)
        }
        var lights: [Light] = []
        var settings = LightSettings(time: time)
        switch state.scene {
        case .lamp:
            let color = hx(lampColors[min(max(0, Int(k("color"))), lampColors.count - 1)])
            lights.append(point(state.lamp, k("height")).color([color.r, color.g, color.b])
                .intensity(k("intensity")).radius(k("radius") * s).range(1100 * s).bulb(0.75).specular(1.2))
            if on("fill") {
                lights.append(point(Vec2(-300, -200), 900).color(srgb(0.55, 0.65, 1))
                    .intensity(0.35).radius(220 * s).range(6000 * s).specular(0.4))
            }
            settings.ambient = [0.62, 0.63, 0.7]
            settings.albedoFloor = 0.07
            settings.rim = 0.9
            settings.contactAO = 0.45
            if on("bounce") { settings.gi = GIParams(air: 0, bounce: 0.6, absorption: 0.24) }
        case .flashlight:
            let (p, heat) = live.torch.update(pointer, at: state.now, moving: &live.moving)
            let height = k("height")
            lights.append(point(Vec2(p.x + 80, p.y + 130), height).color(srgb(1, 0.95, 0.88))
                .intensity(k("intensity")).radius(k("radius") * s).range(1800 * s)
                .spot(axis: [-80 * s, -130 * s, -height * s], halfAngle: k("beam")).specular(1.4).scaled(heat))
            settings.ambient = SIMD3(1, 1.07, 1.28) * k("ambient")
            settings.text = TextPolicy(floor: 0.32, ceiling: 1.3, lit: 1, specular: 0.1)
            settings.albedoFloor = 0.04
            settings.rim = 1
            settings.contactAO = 0.3
            settings.backgroundGloss = 0.5
        case .gi:
            recording = live.record.sample(state.recording, time, moving: &live.moving)
            uploading = live.upload.sample(state.uploading, time, moving: &live.moving)
            settings.ambient = SIMD3(1, 1.03, 1.17) * k("ambient")
            if on("gi") {
                settings.gi = GIParams(strength: k("strength"), air: k("air"), bounce: k("bounce"), absorption: 0.24)
            }
            settings.contactAO = 0.4
            settings.rim = 0.6
            // Keep the ambient resolve active when GI is toggled off.
            lights.append(point(.zero, 1).intensity(0))
        case .keys:
            let (p, heat) = live.keyLight.update(pointer, at: state.now, moving: &live.moving)
            if state.keys.contains(where: { !$0.isSettled(at: state.now) }) { live.moving = true }
            lights.append(point(p, k("height")).color(srgb(1, 0.93, 0.85))
                .intensity(3.4).radius(k("radius") * s).range(2200 * s).specular(2.4).scaled(heat))
            if on("fill") {
                lights.append(point(Vec2(1100, 760), 700).color(srgb(0.5, 0.62, 1))
                    .intensity(0.4).radius(200 * s).range(5000 * s).specular(0.6))
            }
            settings.ambient = [0.3, 0.31, 0.34]
            settings.rim = 1.1
            settings.contactAO = 0.5
        case .godRays:
            let (p, heat) = live.sun.update(pointer, at: state.now, moving: &live.moving)
            lights.append(point(p, k("height")).color(srgb(1, 0.8, 0.55))
                .intensity(k("intensity")).radius(12 * s).range(3000 * s)
                .shafts(k("shafts")).softness(k("softness")).scaled(heat))
            settings.ambient = [0.5, 0.5, 0.58]
            settings.shaftsOver = 0.12
            settings.rim = 0.8
            settings.contactAO = 0.35
        default: break
        }
        var prims: [Prim] = []
        for surface in surfaces {
            let q = surface.instance
            let rgb = SIMD3(q.fill.x, q.fill.y, q.fill.z) / q.fill.w
            let shape = Prim.fromRune(rect: q.rect, radii: q.radii).albedo(rgb)
            let prim: Prim
            switch surface.material {
            case .flat: prim = shape
            case .card: prim = shape.raised(6 * s).bevel(width: 6 * s, height: 2 * s).gloss(0.55, roughness: 0.42)
            case .chip: prim = shape.on(6 * s).raised(2.5 * s).bevel(width: 4 * s, height: s).gloss(0.4, roughness: 0.4)
            case .button: prim = shape.on(10 * s).raised(4 * s).bevel(width: 10 * s, height: 3 * s).gloss(0.8, roughness: 0.3)
            case .composer: prim = shape.raised(10 * s).bevel(width: 7 * s, height: 2.5 * s).gloss(0.6, roughness: 0.38)
            case .onCard: prim = shape.on(6 * s).gloss(0.4, roughness: 0.4)
            case .thumb: prim = shape.on(6 * s).raised(5 * s).bevel(width: 9 * s, height: 4 * s).gloss(0.7, roughness: 0.3)
            case .pill: prim = shape.on(6 * s).raised(3 * s).bevel(width: 4 * s, height: 1.2 * s).gloss(0.5, roughness: 0.4)
            case .bar: prim = shape.on(6 * s).raised(2 * s)
            case .dial: prim = shape.on(6 * s).bevel(width: 16 * s, height: 4 * s).gloss(0.6, roughness: 0.35)
            case .record, .status, .progress:
                let pulse = state.reduced ? 1 : 0.775 + 0.225 * sin(2 * Float.pi * time / 2.2)
                let strength: Float
                if surface.material == .record { strength = 7 * pulse * recording }
                else if surface.material == .progress { strength = 1.9 * (0.85 + 0.15 * pulse) * uploading }
                else { strength = surface.node == 0 ? 2.2 * (0.6 + 0.4 * pulse) : 0 }
                prim = shape.on(6 * s).emissive(rgb * (strength * k("emission")))
            case .knob:
                let bevel = k("bevel") * s
                prim = shape.floating(bottom: 10 * s, top: 22 * s)
                    .bevel(width: 30 * bevel, height: 10 * bevel).gloss(0.9, roughness: 0.26)
            case .key:
                let bevel = k("bevel") * s
                let index = surface.node
                let depth = state.keys.indices.contains(index) ? min(1.2, max(0, state.keys[index].sample(at: state.now))) : 0
                prim = shape.floating(bottom: (10 - 6 * depth) * s, top: (18 - 11 * depth) * s)
                    .bevel(width: 12 * bevel, height: 4.5 * bevel).gloss(k("gloss"), roughness: 0.28)
            case .body:
                let bevel = k("bevel") * s
                prim = shape.raised(10 * s).bevel(width: 22 * bevel, height: 7 * bevel).gloss(0.7, roughness: 0.32)
            case .screen: prim = shape.on(10 * s).gloss(1, roughness: 0.18)
            case .tile: prim = shape.raised(14 * s).bevel(width: 8 * s, height: 2.5 * s).gloss(0.5, roughness: 0.4)
            }
            prims.append(prim)
        }
        return LightScene(prims: prims, lights: lights, settings: settings)
    }

    func effects(_ live: LabLive) -> [LabEffect] {
        live.moving = false
        func window(_ point: Vec2) -> SIMD2<Float> {
            [origin.x + point.x, origin.y + point.y]
        }
        func shape(_ r: FxRect, _ radius: Float) -> FxShape {
            .rounded(x: origin.x + r.x, y: origin.y + r.y, w: r.w, h: r.h, radius: radius)
        }
        func color() -> Rgb {
            Rgb(hx(fxColors[min(max(Int(k("color")), 0), fxColors.count - 1)]))
        }
        func circle(_ c: (x: Float, y: Float, r: Float)) -> FxShape {
            .circle(cx: origin.x + c.x, cy: origin.y + c.y, r: c.r)
        }
        let everywhere = FxShape.rounded(x: viewport.x, y: viewport.y, w: viewport.w, h: viewport.h, radius: 0)
        var layers: [LabEffect] = []
        func add(_ fx: Fx, _ area: FxShape, _ anchor: LabEffect.Anchor = .top, seed: UInt32 = 1,
                 source: RuneFX.Source? = nil, opacity: Float = 1, over: Bool = false) {
            let layer = FxLayer(fx: fx, shape: area, time: time,
                                reducedMotion: state.reduced, source: source).seed(seed).opacity(opacity)
            layers.append(LabEffect(layer: over ? layer.over() : layer, anchor: anchor))
        }
        switch state.scene {
        case .glow:
            let r = k("radius") / 14
            let intensity = k("intensity"), breathe = k("breathe"), rim = k("rim_width"), hot = k("hot")
            let soft = GlowParams(radius: 16 * r, intensity: 0.85 * intensity,
                                  breathe: max(breathe, 0.4), breathePeriod: 2.6, hot: 0.4 * hot / 0.6)
            add(.glow(soft), shape(glowBtnRect, glowBtnRect.h / 2), .under(.glowButton))
            let heat = live.neon.sample(state.neonOn, time, moving: &live.moving)
            let neon = GlowParams(style: .neon, color: color(), core: rgb(0xeafcff), radius: 10 * r,
                                  intensity: intensity, inner: 0.35, breathe: breathe, heat: heat,
                                  hot: min(0.9 * hot / 0.6, 1), rimWidth: rim * 0.55 / 0.6)
            add(.glow(neon), shape(neonRect, 16), .over(.neon), over: true)
            let aura = GlowParams(style: .aura, color: rgb(0xff5fa2), core: rgb(0x8b5cf6), third: rgb(0x38bdf8),
                                  radius: 12 * r, intensity: 0.9 * intensity, inner: 0.55, occlusion: 0.1,
                                  hot: 0.55, auraSpeed: 0.15, rimWidth: rim)
            add(.glow(aura), shape(auraRect, auraRect.h / 2), .over(.aura), over: true)
            let mask = GlowParams(style: .mask, color: rgb(0xff8a2a), core: rgb(0xfff1d6),
                                  radius: 10 * r, intensity: 1.1 * intensity, breathe: max(breathe, 0.25),
                                  breathePeriod: 3.2, hot: 0)
            add(.glow(mask), shape(glowTextRect, 0), .under(.glowText),
                source: RuneFX.Source(slot: 0, rect: viewport))
            let dot = GlowParams(color: rgb(0xffa630), core: rgb(0xfff6e0), radius: 9 * r,
                                 intensity: 1.3 * intensity, breathe: breathe, hot: min(hot / 0.6, 1))
            add(.glow(dot), circle(hotDotCenter), .under(.hotDot))
        case .pulses:
            let reach = k("reach"), width = k("width"), period = k("period"), intensity = k("intensity")
            let swatch = color()
            let radar = PulseParams(color: swatch, core: rgb(0xffffff), count: UInt32(k("count").rounded()),
                                    period: period * 2.2 / 2.4, reach: reach * 46 / 36,
                                    width: width * 1.3 / 1.6, intensity: intensity)
            add(.pulse(radar), circle(radarCenter), .under(.radar))
            let avatar = PulseParams(style: .breathe, color: rgb(0x34d399), core: rgb(0xd1fae5),
                                     period: 2.8, reach: 12, intensity: 0.8 * intensity)
            add(.pulse(avatar), circle(avatarCenter), .under(.avatar))
            let heartbeat = PulseParams(style: .heartbeat, color: rgb(0xff3b6b), core: rgb(0xffe4ec),
                                        period: 1.1, reach: 26, width: 1.1, intensity: intensity)
            add(.pulse(heartbeat), shape(liveRect, liveRect.h / 2), .under(.live))
            for (shot, opacity) in state.shots.live(at: time, life: 3) {
                func ripple(_ at: SIMD2<Float>, card: Bool, start: Float) {
                    let p = PulseParams(style: .ripple(at: at), color: swatch, core: rgb(0xffffff),
                                        reach: card ? 0 : reach * 6, width: card ? 2.2 : 2.2 * width / 1.6,
                                        intensity: 0.7 * intensity, t0: start, duration: 0.9)
                    add(.pulse(p), card ? shape(inboxRect, 16) : everywhere,
                        card ? .over(.inbox) : .top, opacity: opacity, over: true)
                }
                switch shot.data.kind {
                case .ripple, .rippleCard:
                    ripple(window(shot.data.at), card: shot.data.kind == .rippleCard, start: shot.t0)
                case .ping:
                    let from = window(Vec2(sendCenter.x + sendCenter.r, sendCenter.y))
                    let to = window(Vec2(inboxRect.x + 6, inboxRect.y + inboxRect.h / 2))
                    let d = to - from
                    let length = hypot(d.x, d.y)
                    let ping = PulseParams(style: .ping(from: from, dir: d / length, travel: length),
                                           color: swatch, core: rgb(0xf0f7ff), intensity: intensity,
                                           t0: shot.t0, duration: 0.62, lag: 0.16, headRadius: 2.6)
                    add(.pulse(ping), circle(sendCenter), opacity: opacity)
                    ripple(to, card: true, start: shot.t0 + ping.duration)
                default: break
                }
            }
        case .electric:
            let swatch = color()
            let amplitude = k("amplitude")
            let frequency = k("frequency")
            let glow = k("glow")
            let forks = k("forks")
            let a = window(Vec2(arcA.x + 6, arcA.y))
            let b = window(Vec2(arcB.x - 6, arcB.y))
            func arc(_ from: SIMD2<Float>, _ to: SIMD2<Float>) -> ElectricParams {
                var p = ElectricParams()
                p.style = .arc(a: from, b: to)
                p.color = swatch
                p.amplitude = amplitude * 9 / 5
                p.frequency = frequency
                p.glow = glow * 6 / 5
                p.forks = min(forks * 0.6 / 0.55, 1)
                p.intensity = 1
                return p
            }
            var line = arc(a, b)
            line.speed = k("speed")
            line.strands = 3
            add(.electric(line), .rounded(x: a.x, y: a.y - 1, w: b.x - a.x, h: 2, radius: 0),
                .under(.terminals))
            for (shot, opacity) in state.shots.live(at: time, life: ElectricParams.zapLife) where shot.data.kind == .zap {
                let target = window(shot.data.at)
                func distance2(_ point: SIMD2<Float>) -> Float {
                    let delta = target - point
                    return delta.x * delta.x + delta.y * delta.y
                }
                let from = distance2(a) < distance2(b) ? a : b
                var zap = arc(from, target)
                zap.zap = shot.t0
                add(.electric(zap), .rounded(x: min(from.x, target.x), y: min(from.y, target.y),
                    w: max(abs(target.x - from.x), 1), h: max(abs(target.y - from.y), 1), radius: 0),
                    seed: shot.seed, opacity: opacity)
            }
            var p = ElectricParams()
            p.color = swatch
            p.frequency = frequency
            p.amplitude = amplitude * 0.8
            p.speed = k("speed")
            p.forks = forks
            p.glow = glow
            p.gap = 3
            p.forkLen = 22
            p.intensity = 1
            add(.electric(p), shape(overloadRect, 18), .over(.overload), seed: 7)
            let hovered = pointer.map { inside(chargedRect, $0) } ?? false
            let heat = live.charged.sample(hovered, time, moving: &live.moving)
            if heat > 0.002 {
                var q = ElectricParams.charged()
                q.color = swatch
                q.intensity *= heat
                q.glow *= 0.6 + 0.4 * heat
                add(.electric(q), shape(chargedRect, chargedRect.h / 2), .over(.charged), seed: 3)
            }
        case .fire:
            var p = FireParams()
            p.height = k("height")
            p.scale = k("scale")
            p.speed = k("speed")
            p.intensity = k("intensity")
            p.swirl = k("swirl")
            p.embers = UInt32(max(0, k("embers").rounded()))
            add(.fire(p), shape(flamesRect, 18), .under(.flames), seed: 5)
            var plasma = FireParams.plasma()
            plasma.intensity *= p.intensity
            plasma.speed = plasma.speed * p.speed / 1.5
            add(.fire(plasma), shape(plasmaRect, plasmaRect.h / 2), .under(.plasma), seed: 11)
            var heat = FireParams.heat()
            heat.intensity *= p.intensity
            let button = shape(deployRect, deployRect.h / 2)
            add(.fire(heat), button, .under(.deploy), seed: 2)
            add(.distort(.heatHaze(height: 26, scale: 9, speed: 2, amount: 1.1, wholeShape: false)),
                button, .over(.deploy))
        case .motion:
            live.moving = state.draggingCard || !state.card.isSettled(at: state.now)
            guard let rest = cardBounds else { break }
            let p = MotionBlurParams(mode: on("directional") ? .directional : .shutter,
                shutterAngle: state.reduced ? 0 : k("shutter_angle"), smoothShutter: on("smooth"))
            let samples = MotionSamples.fromTrack(p, rest: rest, at: time, scale: scale) { t in
                let offset = cardOffset(at: t, from: rest)
                return RuneFX.Pose(x: offset.x, y: offset.y)
            }
            if samples.isMoving && !state.reduced {
                add(.motionBlur(p, samples), .rounded(x: rest.x, y: rest.y, w: rest.w, h: rest.h, radius: 14),
                    .over(.card), source: RuneFX.Source(slot: 0, rect: viewport))
            }
        case .lens:
            let target = Vec2(state.lens.x + 128, state.lens.y + 8)
            var drop = live.droplet ?? Animated(target)
            drop.animateTo(target, anim: .spring(Spring(duration: 0.5, bounce: 0)), at: state.now)
            live.droplet = drop
            live.moving = !drop.isSettled(at: state.now)
            for (shot, opacity) in state.shots.live(at: time, life: 3) where shot.data.kind == .shockwave {
                add(.distort(.shockwave(at: window(shot.data.at), t0: shot.t0)), everywhere, opacity: opacity)
            }
            if on("crt") {
                add(.distort(.crt()), shape(crtRect, 14), .over(.crt))
            }
            add(.distort(.chromaSplit(offset: [1.6, 0], glitch: 0.3, feather: 2)),
                shape(chromaRect, 6), .over(.chroma))
            let r = lensRect(state.lens)
            let q = window(drop.sample(at: state.now))
            var lens = labLensParams(state)
            lens.second = .circle(cx: q.x, cy: q.y, r: 26)
            add(.lens(lens), shape(r, r.h / 2))
        case .extras:
            if on("shimmer") {
                let mask = RuneFX.Source(slot: 0, rect: viewport)
                let bars = ShimmerParams(band: 42, intensity: 0.11, useMask: true)
                add(.shimmer(bars), shape(skeletonRect, 16), .over(.skeleton), source: mask)
                let thinking = ShimmerParams(period: 1.6, band: 18, angle: 0.25, intensity: 0.85, useMask: true)
                add(.shimmer(thinking), shape(thinkingRect, 0), .over(.thinking), source: mask)
            }
            if on("aurora") {
                let p = AuroraParams(scale: 110, speed: k("speed"), intensity: 0.75, feather: 18)
                add(.aurora(p), shape(auroraRect, 18), .over(.aurora), over: true)
            }
            if on("grain") {
                add(.grain(GrainParams(amount: 0.016)), shape(auroraRect, 18), .over(.aurora))
            }
            let pro = shape(proRect, proRect.h / 2)
            if on("sparkles") {
                add(.sparkles(SparkleParams(count: 6, size: 8, margin: 20)), pro, .over(.pro), seed: 4)
            }
            var burst = SparkleParams(count: 8, size: 9, margin: 34)
            for (shot, opacity) in state.shots.live(at: time, life: burst.burstLife) where shot.data.kind == .sparkles {
                burst.burst = shot.t0
                add(.sparkles(burst), pro, .over(.pro), seed: shot.seed, opacity: opacity)
            }
        default: break
        }
        return layers
    }
}
