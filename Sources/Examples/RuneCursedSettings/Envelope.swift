// examples/cursed-settings/src/gags/{envelope,geom}.rs
import Foundation
import RuneFX

let flushSeconds = Float(CursedGfx.flushSeconds)
let flushReveal: Float = 0.35
private let turn = 2 * Float.pi

func springStep(_ elapsed: Float, _ duration: Float, _ bounce: Float) -> Float {
    guard elapsed > 0 else { return 0 }
    let omega = turn / max(duration, 0.001)
    if bounce <= 0.001 {
        return 1 - (1 + omega * elapsed) * exp(-omega * elapsed)
    }
    let damping = 1 - min(bounce, 0.95)
    let wd = omega * sqrt(1 - damping * damping)
    return 1 - exp(-damping * omega * elapsed)
        * (cos(wd * elapsed) + damping * omega / wd * sin(wd * elapsed))
}

func smooth(_ low: Float, _ high: Float, _ x: Float) -> Float {
    let t = min(max((x - low) / (high - low), 0), 1)
    return t * t * (3 - 2 * t)
}

func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

/// Start at rest, then spring from the current value on each reversal.
struct Envelope {
    private var target: Bool?
    private(set) var t0: Float = -1000
    private(set) var from: Float = 0
    let up: Float
    let bounce: Float
    let down: Float
    let delay: Float
    private var reduced = false

    init(_ up: Float, _ bounce: Float, _ down: Float, delay: Float = 0) {
        self.up = up
        self.bounce = bounce
        self.down = down
        self.delay = delay
    }

    var isOn: Bool { target == true }

    @discardableResult
    mutating func set(_ on: Bool, _ t: Float, _ reduced: Bool) -> Bool {
        guard let current = target else {
            target = on
            from = on ? 1 : 0
            return false
        }
        guard current != on else { return false }
        from = at(t)
        target = on
        t0 = t
        self.reduced = reduced
        return true
    }

    private var shape: (Float, Float, Float) {
        if reduced { return (0.18, 0, 0) }
        return isOn ? (up, bounce, delay) : (down, 0, 0)
    }

    func since(_ t: Float) -> Float { t - t0 }

    func at(_ t: Float) -> Float {
        let (duration, bounce, delay) = shape
        return mix(from, isOn ? 1 : 0, springStep(since(t) - delay, duration, bounce))
    }

    func moving(_ t: Float) -> Bool {
        let (duration, bounce, delay) = shape
        return since(t) < delay + duration * (1.3 + 2.5 * bounce)
    }
}

func flushPose(_ u: Float, center: SIMD2<Float>, drain: SIMD2<Float>, reduced: Bool) -> Pose {
    guard u > 0 else { return Pose() }
    if u >= flushSeconds { return Pose(opacity: smooth(0, flushReveal, u - flushSeconds)) }
    if reduced { return Pose(opacity: 1 - smooth(0, flushSeconds * 0.6, u)) }
    let wind: Float = 0.2
    if u < wind {
        let w = sin(Float.pi * u / wind)
        return Pose(y: -3 * w, rotation: -0.035 * w, scale: 1 + 0.02 * w)
    }
    let v = min(max((u - wind) / (flushSeconds - wind), 0), 1)
    let k = pow(v, 2.2)
    let angle = -Float.pi * 0.5 + k * turn * 1.1
    let r = abs(center.y - drain.y) * (1 - k)
    return Pose(x: drain.x + r * cos(angle) - center.x,
                y: drain.y + r * sin(angle) - center.y,
                rotation: k * turn * 1.35, scale: mix(1, 0.03, pow(k, 0.75)),
                opacity: 1 - smooth(0.8, 1, v))
}

func glowOf(_ heat: Float) -> Rgb {
    let k = min(max(heat, 0), 1)
    let orange = rgb(0xff4a12)
    let (a, b, t) = k < 0.6 ? (rgb(0x7a1204), orange, k / 0.6)
        : (orange, rgb(0xffb347), (k - 0.6) / 0.4)
    return Rgb(mix(a.r, b.r, t), mix(a.g, b.g, t), mix(a.b, b.b, t))
}

/// Signed distance to a rounded rectangle and the nearest point on its border.
func borderPoint(_ r: FxRect, radius: Float, point: SIMD2<Float>) -> (Float, SIMD2<Float>) {
    let c = r.center
    let h = SIMD2(max(r.w * 0.5 - radius, 0), max(r.h * 0.5 - radius, 0))
    let q = point - c
    let cl = SIMD2(min(max(q.x, -h.x), h.x), min(max(q.y, -h.y), h.y))
    let d = q - cl
    let length = hypot(d.x, d.y)
    if length > 0.001 { return (length - radius, c + cl + (d / length) * radius) }
    let dx = h.x + radius - abs(q.x)
    let dy = h.y + radius - abs(q.y)
    if dx < dy { return (-dx, [c.x + copysign(h.x + radius, q.x), point.y]) }
    return (-dy, [point.x, c.y + copysign(h.y + radius, q.y)])
}

func arcShape(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> FxShape {
    .rounded(x: min(a.x, b.x), y: min(a.y, b.y),
             w: max(abs(a.x - b.x), 2), h: max(abs(a.y - b.y), 2), radius: 0)
}
